import Foundation

/// Central Phase 1 coordinator orchestrating:
/// - Launch-time crash recovery + crash-loop circuit breaker (`1.3`)
/// - Journal-before-mutate visibility enforcement across apps & system controls (`1.4`)
/// - Midpoint cursor-free slot reordering (`A2`)
/// - Virtual-clock 1.5s `MenuBarAgent` stall verification + rate-limited re-sync (`Decision 5`)
/// - Clean quit & panic "Restore All" (`P1-12`)
@MainActor
public final class VisibilityCoordinator {
    public let core: CoreBridge
    private let backend: any VisibilityBackend
    private let accessibility: any AccessibilityClient
    private let clock: any BarwiseClock
    private let wallClockUnixMs: @Sendable () -> UInt64
    private let clockStart: ContinuousClock.Instant

    public let configPath: String
    public let journalPath: String

    public private(set) var config: LayoutConfig
    public private(set) var engineState: EngineState
    public private(set) var discoveredApps: [TrackedAppEntry] = []
    public private(set) var preferredPositions: [PositionEntry] = []
    public private(set) var lastDecisions: [TargetVisibilityDecision] = []
    public private(set) var journalSnapshot: JournalSnapshot?
    public private(set) var stallDetectedTargets: [String] = []
    public private(set) var lastErrorMessage: String?
    public private(set) var recoveryNotice: String?
    public private(set) var transientRevealTarget: VisibilityTarget?
    public private(set) var startupCaptureRevealTargets: Set<VisibilityTarget> = []
    public private(set) var isInitialReconcileDeferred: Bool = false
    public var activeDisplayID: String = "main"
    /// Disabled by default on macOS 27.2.1 (`L-017` / `M-018`): hidden apps retain stale on-screen
    /// `AXExtrasMenuBar` frames even after `MenuBarAgent` hides them visually.
    public var enableAXStallVerification: Bool = false

    public var onStateDidChange: (() -> Void)?
    public var onExternalLayoutChanged: (() -> Void)?
    public var onVisibilityMutated: (() -> Void)?

    private var stallVerificationTask: Task<Void, Never>?
    private var layoutDebounceTask: Task<Void, Never>?
    private var isStarted = false
    private var transientPositionBackup: (target: VisibilityTarget, originalEntries: [PositionEntry])?

    public init(
        core: CoreBridge = CoreBridge(),
        backend: any VisibilityBackend,
        accessibility: any AccessibilityClient,
        clock: any BarwiseClock = SystemClock(),
        configPath: String,
        journalPath: String,
        wallClockUnixMs: @escaping @Sendable () -> UInt64 = {
            UInt64(max(0, Date().timeIntervalSince1970 * 1000.0))
        }
    ) {
        self.core = core
        self.backend = backend
        self.accessibility = accessibility
        self.clock = clock
        self.wallClockUnixMs = wallClockUnixMs
        self.clockStart = clock.now
        self.configPath = configPath
        self.journalPath = journalPath
        self.config = core.defaultLayoutConfig()
        self.engineState = core.defaultEngineState()
    }

    /// Monotonic milliseconds elapsed since coordinator creation (driven by injected `BarwiseClock`).
    public func monotonicNowMs() -> UInt64 {
        let elapsed = clockStart.duration(to: clock.now)
        let components = elapsed.components
        let secondsMs = Int64(components.seconds) * 1_000
        let attoMs = components.attoseconds / 1_000_000_000_000_000
        return UInt64(max(0, secondsMs + attoMs))
    }

    // MARK: - Lifecycle & Crash Recovery

    public func start(deferInitialReconcile: Bool = false) {
        guard !isStarted else { return }
        isStarted = true

        // 1. Load persisted Phase 1 LayoutConfig
        do {
            config = try core.loadLayoutConfig(path: configPath)
        } catch {
            lastErrorMessage = error.localizedDescription
            config = core.defaultLayoutConfig()
        }

        // 2. Inspect atomic crash-recovery WAL journal BEFORE applying any hiding state (P1-12)
        performLaunchCrashRecoveryIfNeeded()

        // 3. Observe MenuBarAgent AXLayoutChanged & PID restart (L-004)
        // Coalesce rapid MenuBarAgent AXLayoutChanged bursts (M-017) so main thread never freezes.
        accessibility.startObservingMenuBarLayout(
            onLayoutChanged: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleCoalescedLayoutRefresh()
                }
            },
            onMenuBarAgentRestarted: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleCoalescedLayoutRefresh()
                }
            }
        )

        // 4. Populate initial tracked apps & positions; defer mutating isAllowed when the app
        //    is running a fast pre-hide menu bar visual capture pass on launch.
        if deferInitialReconcile {
            isInitialReconcileDeferred = true
            if let tracked = try? backend.readTrackedApplications() {
                discoveredApps = tracked
            }
            if let positions = try? backend.readPreferredPositions() {
                preferredPositions = positions
            }
            notifyChanged()
        } else {
            isInitialReconcileDeferred = false
            refreshAndReconcile()
        }
    }

    /// Completes a deferred initial launch reconcile (after startup pre-hide widget capture finishes).
    public func completeDeferredInitialReconcile() {
        guard isInitialReconcileDeferred else { return }
        isInitialReconcileDeferred = false
        refreshAndReconcile()
    }

    /// Temporarily reveals a small batch of hidden targets at startup solely to capture their
    /// native menu bar graphics (when they overflowed behind the notch during initial launch).
    /// Passing an empty set immediately restores normal reconciled hiding.
    public func setStartupCaptureRevealTargets(_ targets: Set<VisibilityTarget>) {
        guard startupCaptureRevealTargets != targets else { return }
        startupCaptureRevealTargets = targets
        refreshAndReconcile()
    }

    public func handleCleanQuit() {
        isInitialReconcileDeferred = false
        startupCaptureRevealTargets.removeAll()
        stallVerificationTask?.cancel()
        stallVerificationTask = nil
        layoutDebounceTask?.cancel()
        layoutDebounceTask = nil
        accessibility.stopObservingMenuBarLayout()
        _ = restoreAllAndCloseJournal(pauseAfter: false)
    }

    private func scheduleCoalescedLayoutRefresh() {
        guard !isInitialReconcileDeferred else { return }
        layoutDebounceTask?.cancel()
        layoutDebounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.clock.sleep(for: .milliseconds(250))
            } catch {
                return
            }
            guard !Task.isCancelled, !self.isInitialReconcileDeferred else { return }
            self.onExternalLayoutChanged?()
            self.refreshAndReconcile()
        }
    }

    private func performLaunchCrashRecoveryIfNeeded() {
        let nowUnix = wallClockUnixMs()
        do {
            let inspection = try core.journalInspectOnLaunch(
                journalPath: journalPath,
                nowUnixMs: nowUnix
            )
            guard inspection.needsRecovery else {
                journalSnapshot = try? core.journalSnapshot(
                    journalPath: journalPath,
                    nowUnixMs: nowUnix
                )
                return
            }

            try applyRestorePlan(inspection.restorePlan)
            journalSnapshot = try core.journalCompleteCrashRecovery(
                journalPath: journalPath,
                nowUnixMs: nowUnix
            )

            if inspection.shouldStartPaused {
                engineState = core.reduceEngineState(
                    state: engineState,
                    event: .setPaused(paused: true),
                    config: config
                )
                recoveryNotice =
                    "Recovered \(inspection.openEntryCount) menu bar item(s) after repeated crashes (\(inspection.recentCrashCount) in 60s). Barwise started Paused for safety."
            } else {
                recoveryNotice =
                    "Recovered \(inspection.openEntryCount) menu bar item(s) from an interrupted session."
            }
        } catch {
            // Fail safe: if recovery fails (e.g. corrupt journal or missing bookmark),
            // start paused so we never pile new mutations on top of an unknown baseline.
            engineState = core.reduceEngineState(
                state: engineState,
                event: .setPaused(paused: true),
                config: config
            )
            lastErrorMessage = "Crash recovery error (Barwise paused for safety): \(error.localizedDescription)"
        }
    }

    // MARK: - State Machine Dispatch & Rule Updates

    public func dispatch(_ event: EngineEvent) {
        let wasPaused = engineState.isPaused
        let previousState = engineState
        engineState = core.reduceEngineState(state: engineState, event: event, config: config)

        if !wasPaused && engineState.isPaused {
            // Entering Pause restores all Barwise-mutated switches cleanly.
            _ = restoreAllAndCloseJournal(pauseAfter: true)
            return
        }

        // Fast path (M-017): When revealing/concealing the floating Barwise Bar (not Inline Expand),
        // no macOS menu bar system switch changes — skip synchronous CFPreferences/plist I/O so
        // clicking the anchor icon opens the floating bar instantaneously (< 5ms).
        if activeDisplayRevealMode() == .barwiseBar && isRevealOnlyEvent(event) {
            if engineState != previousState {
                notifyChanged()
            }
            return
        }

        refreshAndReconcile()
    }

    private func isRevealOnlyEvent(_ event: EngineEvent) -> Bool {
        switch event {
        case .clickReveal, .hotkeyReveal, .hoverReveal, .hoverLeave, .conceal:
            return true
        default:
            return false
        }
    }

    public func updateSection(target: VisibilityTarget, section: Section) throws {
        let updated = try core.setSection(config: config, target: target, section: section)
        try persistConfig(updated)
        refreshAndReconcile()
    }

    public func updateShowWhileFrontmost(target: VisibilityTarget, enabled: Bool) throws {
        let updated = try core.setShowWhileFrontmost(
            config: config,
            target: target,
            enabled: enabled
        )
        try persistConfig(updated)
        refreshAndReconcile()
    }

    public func updateNewAppDefault(_ rule: NewAppDefault) throws {
        var updated = config
        updated.newAppDefault = rule
        try persistConfig(updated)
        refreshAndReconcile()
    }

    public func updateDisplayRevealMode(displayID: String, mode: RevealMode) throws {
        let updated = try core.setDisplayRevealMode(
            config: config,
            displayID: displayID,
            mode: mode
        )
        try persistConfig(updated)
        refreshAndReconcile()
    }

    public func updateDefaultRevealMode(_ mode: RevealMode) throws {
        var updated = config
        updated.defaultRevealMode = mode
        try persistConfig(updated)
        refreshAndReconcile()
    }

    public func clearDisplayRevealMode(displayID: String) throws {
        let updated = core.clearDisplayRevealMode(config: config, displayID: displayID)
        try persistConfig(updated)
        refreshAndReconcile()
    }

    /// Safely restores all Barwise-hidden items via the WAL journal and resets layout rules to defaults.
    public func resetLayoutRulesToDefault() throws {
        _ = restoreAllAndCloseJournal(pauseAfter: false)
        let updated = core.resetLayoutRulesToDefault(config: config)
        try persistConfig(updated)
        refreshAndReconcile()
    }

    public func updateAutoPresentationEnabled(_ enabled: Bool) throws {
        var updated = config
        updated.autoPresentationEnabled = enabled
        try persistConfig(updated)
        if core.isPresentationActive(state: engineState, config: config) {
            engineState = core.reduceEngineState(
                state: engineState,
                event: .conceal,
                config: config
            )
        }
        refreshAndReconcile()
    }

    public func updateAutoResyncOnStall(_ enabled: Bool) throws {
        var updated = config
        updated.autoResyncOnStall = enabled
        try persistConfig(updated)
        notifyChanged()
    }

    public func updateBarwiseBarConfig(_ barConfig: BarwiseBarConfig) throws {
        let updated = try core.updateBarwiseBar(config: config, barwiseBar: barConfig)
        try persistConfig(updated)
        notifyChanged()
    }

    public func updateMenuBarSpacing(_ spacing: MenuBarSpacingConfig) throws {
        let updated = try core.updateMenuBarSpacing(config: config, menuBarSpacing: spacing)
        try persistConfig(updated)
        notifyChanged()
    }

    public func updateEmptySpaceTriggers(_ triggers: EmptySpaceTriggerConfig) throws {
        let updated = try core.updateEmptySpaceTriggers(config: config, triggers: triggers)
        try persistConfig(updated)
        notifyChanged()
    }

    public func updateCommandDragToDrawerEnabled(_ enabled: Bool) throws {
        var updated = config
        updated.commandDragToDrawerEnabled = enabled
        try persistConfig(updated)
        notifyChanged()
    }

    public func updateHideMenuBarIcon(_ hidden: Bool) throws {
        var updated = config
        updated.hideMenuBarIcon = hidden
        try persistConfig(updated)
        notifyChanged()
    }

    public func updateHotkey(_ binding: HotkeyBinding) throws {
        let updated = try core.setHotkey(config: config, binding: binding)
        try persistConfig(updated)
        notifyChanged()
    }

    public func resetDefaultHotkeys() throws {
        var updated = config
        updated.hotkeys = core.defaultHotkeyBindings()
        try persistConfig(updated)
        notifyChanged()
    }

    public func updateBarwiseBarOrder(_ order: [String]) throws {
        let updated = try core.setBarwiseBarOrder(config: config, order: order)
        try persistConfig(updated)
        notifyChanged()
    }

    // MARK: - Passive Visual Separators

    public func addSeparator(_ separator: MenuBarSeparator) throws {
        let updated = try core.addSeparator(config: config, separator: separator)
        try persistConfig(updated)
        notifyChanged()
    }

    public func updateSeparator(_ separator: MenuBarSeparator) throws {
        let updated = try core.updateSeparator(config: config, separator: separator)
        try persistConfig(updated)
        notifyChanged()
    }

    public func removeSeparator(id separatorID: String) throws {
        let updated = try core.removeSeparator(config: config, separatorID: separatorID)
        try persistConfig(updated)
        notifyChanged()
    }

    /// Replaces the entire persisted `LayoutConfig` (used by `.barwise.json` `FullConfig` import, `D5`).
    public func replaceConfig(_ newConfig: LayoutConfig) throws {
        try persistConfig(newConfig)
        refreshAndReconcile()
    }

    /// Returns the effective section for `target`, honoring protected anchors and `newAppDefault`.
    public func effectiveSection(for target: VisibilityTarget) -> MenuBarSection {
        if case .app(let id) = target, core.isProtectedAppID(id) {
            return .visible
        }
        if let rule = config.rules.first(where: { $0.target == target }) {
            return rule.section
        }
        switch target {
        case .app:
            return config.newAppDefault == .hidden ? .hidden : .visible
        case .systemControl:
            return .visible
        }
    }

    /// Temporarily reveals `target` on the top menu bar without changing its saved section rule (`B5`).
    /// When `placeAtLeftEdge` is `true`, temporarily moves the hidden item's `TrailingItemPreferredPositions`
    /// slot(s) to the far left of all other menu bar items before enabling `isAllowed = true`, and restores
    /// the original saved position(s) once `endTransientReveal(for:)` re-hides it.
    public func beginTransientReveal(
        for target: VisibilityTarget,
        preferredPositionKey: String? = nil,
        placeAtLeftEdge: Bool = false
    ) {
        restoreTransientPositionBackupIfNeeded()
        startupCaptureRevealTargets.removeAll()
        if placeAtLeftEdge {
            applyTemporaryLeftEdgePosition(for: target, preferredPositionKey: preferredPositionKey)
        }
        transientRevealTarget = target
        refreshAndReconcile()
    }

    /// Ends an active transient reveal, immediately reconciles visibility back to its saved section,
    /// and restores any temporarily shifted `TrailingItemPreferredPositions` slot(s).
    public func endTransientReveal(for target: VisibilityTarget) {
        guard transientRevealTarget == target else {
            if transientPositionBackup?.target == target {
                restoreTransientPositionBackupIfNeeded()
            }
            return
        }
        isInitialReconcileDeferred = false
        startupCaptureRevealTargets.removeAll()
        transientRevealTarget = nil
        refreshAndReconcile()
        restoreTransientPositionBackupIfNeeded()
    }

    /// Returns whether a temporary left-edge position override is currently active for `target`.
    public var hasActiveTransientPositionOverride: Bool {
        transientPositionBackup != nil
    }

    public func activeDisplayRevealMode() -> RevealMode {
        config.perDisplayRevealModes
            .first(where: { $0.displayId == activeDisplayID })?.mode
            ?? config.defaultRevealMode
    }

    // MARK: - Core Reconcile Loop (Journal Before Mutate)

    public func refreshAndReconcile() {
        defer { notifyChanged() }

        // Always attempt to refresh positions & tracked apps for UI visibility even when paused.
        let trackedApps: [TrackedAppEntry]
        do {
            trackedApps = try backend.readTrackedApplications()
            discoveredApps = trackedApps
            preferredPositions = (try? backend.readPreferredPositions()) ?? preferredPositions
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
            return
        }

        let nowUnix = wallClockUnixMs()
        let currentJournal: JournalSnapshot
        do {
            currentJournal = try core.journalSnapshot(journalPath: journalPath, nowUnixMs: nowUnix)
            journalSnapshot = currentJournal
        } catch {
            lastErrorMessage = error.localizedDescription
            return
        }

        // Build target set: all tracked apps + all manageable system controls
        var targets: [VisibilityTarget] = []
        var appEntryByID: [String: TrackedAppEntry] = [:]
        for entry in trackedApps {
            if let canonicalID = entry.key.canonicalID {
                appEntryByID[canonicalID] = entry
                targets.append(.app(id: canonicalID))
            }
        }
        let allControls = core.allSystemControls().map(\.id)
        for control in allControls {
            targets.append(.systemControl(control: control))
        }

        let rawDecisions = core.computeDesiredVisibility(
            config: config,
            state: engineState,
            targets: targets,
            activeDisplayMode: activeDisplayRevealMode()
        )
        let decisions = rawDecisions.map { decision -> TargetVisibilityDecision in
            if !engineState.isPaused,
               (decision.target == transientRevealTarget || startupCaptureRevealTargets.contains(decision.target))
            {
                return TargetVisibilityDecision(
                    target: decision.target,
                    desiredVisible: true,
                    reason: .inlineExpand
                )
            }
            return decision
        }
        lastDecisions = decisions

        if engineState.isPaused {
            stallDetectedTargets = []
            return
        }

        // Index journaled baselines so we know which system controls Barwise previously touched.
        var journaledSystemBaselines: [SystemControlId: SystemControlBaseline] = [:]
        for entry in currentJournal.entries {
            if case .systemControl(let control, let baseline) = entry {
                journaledSystemBaselines[control] = baseline
            }
        }

        var journalEntriesToRecord: [JournalEntry] = []
        var appPatchesToApply: [TrackedAppPatch] = []
        var systemHideActions: [SystemControlId] = []
        var systemRestoreActions: [SystemControlRestoreAction] = []
        var newlyHiddenAppIDs: [String] = []

        for decision in decisions {
            switch decision.target {
            case .app(let id):
                guard !core.isProtectedAppID(id), let entry = appEntryByID[id] else {
                    continue
                }
                if entry.isAllowed != decision.desiredVisible {
                    journalEntriesToRecord.append(
                        .app(targetId: id, originalIsAllowed: entry.isAllowed)
                    )
                    appPatchesToApply.append(
                        TrackedAppPatch(targetId: id, isAllowed: decision.desiredVisible)
                    )
                    if !decision.desiredVisible {
                        newlyHiddenAppIDs.append(id)
                    }
                }

            case .systemControl(let control):
                if !decision.desiredVisible {
                    do {
                        let baseline = try backend.readSystemControlBaseline(control)
                        if !isBaselineAlreadyHidden(baseline) {
                            journalEntriesToRecord.append(
                                .systemControl(control: control, baseline: baseline)
                            )
                            systemHideActions.append(control)
                        }
                    } catch {
                        lastErrorMessage = error.localizedDescription
                        return
                    }
                } else if let originalBaseline = journaledSystemBaselines[control] {
                    // Restore to exact pre-Barwise value (e.g., 2 vs 18 vs missing)
                    systemRestoreActions.append(
                        SystemControlRestoreAction(control: control, baseline: originalBaseline)
                    )
                }
            }
        }

        // P1-9: Durably journal BEFORE mutating any macOS preference.
        if !journalEntriesToRecord.isEmpty {
            do {
                journalSnapshot = try core.journalRecordBeforeMutate(
                    journalPath: journalPath,
                    entries: journalEntriesToRecord,
                    nowUnixMs: nowUnix
                )
            } catch {
                lastErrorMessage =
                    "Aborted mutation because crash-recovery journal write failed: \(error.localizedDescription)"
                return
            }
        }

        // Apply surgical plist & system-control patches.
        do {
            if !appPatchesToApply.isEmpty {
                _ = try backend.applyTrackedAppPatches(appPatchesToApply)
                discoveredApps = try backend.readTrackedApplications()
            }
            for control in systemHideActions {
                try backend.setSystemControl(control, visible: false)
            }
            for restore in systemRestoreActions {
                try backend.restoreSystemControl(restore)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
            return
        }

        if !appPatchesToApply.isEmpty || !systemHideActions.isEmpty || !systemRestoreActions.isEmpty {
            onVisibilityMutated?()
        }

        if enableAXStallVerification && !newlyHiddenAppIDs.isEmpty {
            scheduleStallVerification(hiddenAppIDs: newlyHiddenAppIDs)
        } else if !stallDetectedTargets.isEmpty {
            // Re-verify immediately if we revealed items.
            let hiddenNow = Set(
                decisions.compactMap { decision -> String? in
                    guard !decision.desiredVisible, case .app(let id) = decision.target else {
                        return nil
                    }
                    return id
                }
            )
            stallDetectedTargets = stallDetectedTargets.filter { hiddenNow.contains($0) }
        }
    }

    // MARK: - Midpoint Reordering (A2)

    /// Reorders `movedKey` between optional `rightNeighbor` and `leftNeighbor` without moving the mouse.
    @discardableResult
    public func reorderSlot(
        movedKey: String,
        rightNeighbor: String?,
        leftNeighbor: String?
    ) throws -> SolveOrderResult {
        let positions = try backend.readPreferredPositions()
        let solved = try core.solveMidpointReorder(
            currentPositions: positions,
            movedKey: movedKey,
            rightNeighbor: rightNeighbor,
            leftNeighbor: leftNeighbor,
            moveBudget: CoreBridge.defaultMoveBudget
        )

        // If the moved key belongs to a visible third-party app, flip it off briefly around
        // writing TrailingItemPreferredPositions so MenuBarAgent adopts the new position cleanly.
        let owningAppID = Self.extractBundleID(fromPositionKey: movedKey)
        var temporarilyHiddenAppID: String?

        if let appID = owningAppID,
           !core.isProtectedAppID(appID),
           let entry = discoveredApps.first(where: { $0.key.canonicalID == appID }),
           entry.isAllowed
        {
            journalSnapshot = try core.journalRecordBeforeMutate(
                journalPath: journalPath,
                entries: [.app(targetId: appID, originalIsAllowed: true)],
                nowUnixMs: wallClockUnixMs()
            )
            _ = try backend.applyTrackedAppPatches([
                TrackedAppPatch(targetId: appID, isAllowed: false)
            ])
            temporarilyHiddenAppID = appID
        }

        do {
            try backend.applyPreferredPositionPatches(solved.patches)
        } catch {
            // Best-effort restore if position write failed
            if let appID = temporarilyHiddenAppID {
                _ = try? backend.applyTrackedAppPatches([
                    TrackedAppPatch(targetId: appID, isAllowed: true)
                ])
            }
            throw error
        }

        if let appID = temporarilyHiddenAppID {
            _ = try backend.applyTrackedAppPatches([
                TrackedAppPatch(targetId: appID, isAllowed: true)
            ])
        }

        preferredPositions = (try? backend.readPreferredPositions()) ?? preferredPositions
        notifyChanged()
        return solved
    }

    // MARK: - Restore All & MenuBarAgent Stall Recovery

    /// Restores every journaled app and system control to its exact pre-Barwise state.
    @discardableResult
    public func restoreAllAndCloseJournal(pauseAfter: Bool) -> Bool {
        stallVerificationTask?.cancel()
        stallVerificationTask = nil
        stallDetectedTargets = []
        isInitialReconcileDeferred = false
        startupCaptureRevealTargets.removeAll()
        transientRevealTarget = nil
        restoreTransientPositionBackupIfNeeded()

        do {
            let plan = try core.journalRestorePlan(journalPath: journalPath)
            try applyRestorePlan(plan)
            journalSnapshot = try core.journalMarkCleanlyClosed(
                journalPath: journalPath,
                nowUnixMs: wallClockUnixMs()
            )
            if pauseAfter {
                engineState = core.reduceEngineState(
                    state: engineState,
                    event: .setPaused(paused: true),
                    config: config
                )
            }
            discoveredApps = (try? backend.readTrackedApplications()) ?? discoveredApps
            lastErrorMessage = nil
            notifyChanged()
            return true
        } catch {
            lastErrorMessage = "Restore All failed: \(error.localizedDescription)"
            notifyChanged()
            return false
        }
    }

    /// Manually or automatically triggers a rate-limited `MenuBarAgent` re-sync (max 1 per 30s).
    @discardableResult
    public func triggerMenuBarResync(forceManual: Bool) -> Bool {
        let nowMs = monotonicNowMs()
        if !forceManual && !core.canResync(state: engineState, nowMs: nowMs) {
            return false
        }
        do {
            try backend.resyncMenuBarAgent()
            engineState = core.reduceEngineState(
                state: engineState,
                event: .recordResync(nowMs: nowMs),
                config: config
            )
            stallDetectedTargets = []
            lastErrorMessage = nil
            notifyChanged()
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            notifyChanged()
            return false
        }
    }

    // MARK: - Helpers

    private func scheduleStallVerification(hiddenAppIDs: [String]) {
        stallVerificationTask?.cancel()
        let expectedHidden = Set(hiddenAppIDs)
        stallVerificationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.clock.sleep(
                    for: .milliseconds(Int64(CoreBridge.stallCheckDelayMilliseconds))
                )
            } catch {
                return
            }
            guard !Task.isCancelled, !self.engineState.isPaused else { return }

            // Re-check that targets are STILL supposed to be hidden at verification time.
            let stillDesiredHidden = Set(
                self.lastDecisions.compactMap { decision -> String? in
                    guard !decision.desiredVisible, case .app(let id) = decision.target else {
                        return nil
                    }
                    return id
                }
            )
            let checkSet = expectedHidden.intersection(stillDesiredHidden)
            guard !checkSet.isEmpty else {
                self.stallDetectedTargets = []
                self.notifyChanged()
                return
            }

            let visibleAXBundleIDs = Set(self.accessibility.visibleExtraMenuBarItems().map(\.bundleID))
            let stalled = checkSet.intersection(visibleAXBundleIDs).sorted()
            self.stallDetectedTargets = stalled

            if !stalled.isEmpty && self.config.autoResyncOnStall {
                _ = self.triggerMenuBarResync(forceManual: false)
            } else {
                self.notifyChanged()
            }
        }
    }

    private func applyRestorePlan(_ plan: RestorePlan) throws {
        if !plan.appPatches.isEmpty {
            _ = try backend.applyTrackedAppPatches(plan.appPatches)
        }
        for action in plan.systemControlActions {
            try backend.restoreSystemControl(action)
        }
    }

    private func persistConfig(_ updated: LayoutConfig) throws {
        try core.saveLayoutConfig(path: configPath, config: updated)
        config = updated
    }

    private func isBaselineAlreadyHidden(_ baseline: SystemControlBaseline) -> Bool {
        switch baseline {
        case .controlCenterInt(let value):
            return value == 8
        case .spotlightHidden(let value):
            return value == true
        case .textInputVisible(let value):
            return value == false
        }
    }

    nonisolated public static func extractBundleID(fromPositionKey key: String) -> String? {
        guard key.hasPrefix("status:") else { return nil }
        let remainder = key.dropFirst("status:".count)
        guard let separatorRange = remainder.range(of: "::") else { return nil }
        let bundleID = String(remainder[..<separatorRange.lowerBound])
        return bundleID.isEmpty ? nil : bundleID
    }

    // MARK: - Temporary Left-Edge Transient Positioning

    private func applyTemporaryLeftEdgePosition(
        for target: VisibilityTarget,
        preferredPositionKey: String?
    ) {
        guard let currentPositions = try? backend.readPreferredPositions(), !currentPositions.isEmpty else {
            return
        }

        let targetEntries = matchingPositionEntries(
            for: target,
            preferredPositionKey: preferredPositionKey,
            in: currentPositions
        )
        guard !targetEntries.isEmpty else { return }

        let targetKeys = Set(targetEntries.map(\.key))
        let otherMaxPosition = currentPositions
            .filter { !targetKeys.contains($0.key) && $0.position.isFinite && $0.position >= 0.0 && $0.position <= 5_000.0 }
            .map(\.position)
            .max() ?? 100.0

        // Preserve relative order among a multi-item app's icons while placing all of them cleanly
        // to the left of every other visible item on the menu bar (larger distance from right edge = further left).
        let sortedOriginals = targetEntries.sorted { lhs, rhs in
            if lhs.position != rhs.position {
                return lhs.position < rhs.position
            }
            return lhs.key < rhs.key
        }

        let baseLeftPosition = otherMaxPosition + 40.0
        let temporaryPatches: [PositionEntry] = sortedOriginals.enumerated().map { idx, entry in
            PositionEntry(
                key: entry.key,
                position: baseLeftPosition + Double(idx) * 24.0
            )
        }

        do {
            try backend.applyPreferredPositionPatches(temporaryPatches)
            transientPositionBackup = (target: target, originalEntries: sortedOriginals)
            preferredPositions = (try? backend.readPreferredPositions()) ?? preferredPositions
        } catch {
            // Non-fatal: if position patching fails, fall back cleanly to the app's existing saved slot.
            transientPositionBackup = nil
        }
    }

    private func restoreTransientPositionBackupIfNeeded() {
        guard let backup = transientPositionBackup else { return }
        transientPositionBackup = nil
        guard !backup.originalEntries.isEmpty else { return }
        do {
            try backend.applyPreferredPositionPatches(backup.originalEntries)
            preferredPositions = (try? backend.readPreferredPositions()) ?? preferredPositions
        } catch {
            // Best-effort restore; leave lastErrorMessage untouched if normal hide succeeded.
        }
    }

    private func matchingPositionEntries(
        for target: VisibilityTarget,
        preferredPositionKey: String?,
        in positions: [PositionEntry]
    ) -> [PositionEntry] {
        var matched: [PositionEntry] = []
        var seenKeys = Set<String>()

        func isProtectedPositionKey(_ key: String) -> Bool {
            if key == "module:Clock" || key == "module:BentoBox-0" {
                return true
            }
            if let bundle = Self.extractBundleID(fromPositionKey: key),
               core.isProtectedAppID(bundle)
            {
                return true
            }
            return false
        }

        func appendIfValid(_ entry: PositionEntry) {
            guard !isProtectedPositionKey(entry.key), seenKeys.insert(entry.key).inserted else {
                return
            }
            matched.append(entry)
        }

        if let preferredPositionKey,
           let direct = positions.first(where: { $0.key == preferredPositionKey })
        {
            appendIfValid(direct)
        }

        switch target {
        case .app(let appID):
            var candidatePrefixes = Set<String>([appID])
            if let entry = discoveredApps.first(where: { $0.key.canonicalID == appID }) {
                for loc in entry.menuItemLocations {
                    if let canonical = loc.canonicalID {
                        candidatePrefixes.insert(canonical)
                        if canonical.hasPrefix("file://"),
                           let url = URL(string: canonical)
                        {
                            let binaryName = url.lastPathComponent
                            if !binaryName.isEmpty {
                                candidatePrefixes.insert(binaryName)
                            }
                        }
                    }
                }
            }
            for pos in positions {
                if let bundle = Self.extractBundleID(fromPositionKey: pos.key),
                   candidatePrefixes.contains(bundle)
                {
                    appendIfValid(pos)
                }
            }

        case .systemControl(let control):
            let expectedKeys: Set<String>
            switch control {
            case .spotlight:
                expectedKeys = ["status:com.apple.campo::Item-0", "status:com.apple.Spotlight::Item-0"]
            case .textInput:
                expectedKeys = ["status:com.apple.TextInputMenuAgent::Item-0"]
            default:
                expectedKeys = ["module:\(control.stableKey)"]
            }
            for pos in positions where expectedKeys.contains(pos.key) {
                appendIfValid(pos)
            }
        }

        return matched
    }

    private func notifyChanged() {
        onStateDidChange?()
    }
}
