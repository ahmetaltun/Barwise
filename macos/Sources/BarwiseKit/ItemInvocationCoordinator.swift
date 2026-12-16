import Foundation

/// Outcome of invoking a menu bar item (`2.2` / `B5`).
public enum ItemInvocationResult: Equatable, Sendable {
    case mirroredMenuPresented(entryCount: Int)
    case transientRevealStarted(target: VisibilityTarget)
    case hidClickedVisibleItem
    case failed(reason: String)
}

/// Orchestrates seamless item invocation (`B5`):
/// 1. **Primary (Zero-Flicker):** Reads `AXMenu` from the hidden item's `AXExtrasMenuBar`,
///    triggers `menuNeedsUpdate`, and hands mirrored entries to AppKit to pop up a native `NSMenu`
///    directly beneath the clicked tile/row, sending `AXPress` on selection.
/// 2. **Fallback (Popovers / `MenuBarExtra(.window)` / System Controls):** Auto-conceals Barwise Bar,
///    transiently reveals the target without altering its saved section, waits for `MenuBarAgent` to
///    draw the live target and verifies pixel ownership via `AXUIElementCopyElementAtPosition` (never
///    blindly clicking stale `L-017` pre-hide coordinates occupied by a neighbor app), dispatches a
///    tagged HID click, monitors open popover/menu windows via Rust `barwise-core::geometry`,
///    and automatically re-hides once the popover closes (or after a 2s no-window safety timeout).
@MainActor
public final class ItemInvocationCoordinator {
    public static let initialRevealSettleMs: Int64 = 50
    public static let revealPollIntervalMs: Int64 = 40
    public static let revealFrameTimeoutMs: Int64 = 1_000
    public static let ambiguousSettleFloorMs: Int64 = 250
    public static let popoverPollIntervalMs: Int64 = 100
    public static let noWindowSafetyTimeoutMs: Int64 = 2_000
    public static let maxPopoverWatchDurationMs: Int64 = 120_000

    private let visibility: VisibilityCoordinator
    private let accessibility: any AccessibilityClient
    private let windowList: any WindowListProviding
    private let screens: any ScreenProviding
    private let clock: any BarwiseClock

    public private(set) var activeTransientTarget: VisibilityTarget?
    public private(set) var lastInvocationError: String?

    /// AppKit hook presenting a mirrored native `NSMenu` beneath the clicked tile or search row.
    public var onPresentMirroredMenu: ((BarwiseBarItem, [MirroredMenuEntry], BarwisePoint) -> Void)?

    /// Optional structured diagnostic log callback wired to AppKit `os.Logger`.
    public var onDiagnosticLog: ((String) -> Void)?

    /// Optional async hook invoked right after a transiently revealed item's frame is verified
    /// and strictly BEFORE the HID click is dispatched (so an unselected widget graphic can be captured).
    public var onBeforeTransientClick: ((BarwiseBarItem, AXMenuBarItemInfo) async -> Void)?

    /// Optional async hook invoked right AFTER a transiently revealed popover/menu closes (and after
    /// the selection highlight clears) strictly BEFORE re-hiding, so updated icons/metrics are captured.
    public var onBeforeTransientRehide: ((BarwiseBarItem, AXMenuBarItemInfo) async -> Void)?

    /// Optional callback invoked after a zero-flicker mirrored menu action succeeds, so the app can
    /// refresh that hidden item's live icon/widget after toggles (e.g., Amphetamine, Balance Lock).
    public var onAfterMirroredMenuAction: ((BarwiseBarItem) -> Void)?

    private var transientTask: Task<Void, Never>?

    public init(
        visibility: VisibilityCoordinator,
        accessibility: any AccessibilityClient,
        windowList: any WindowListProviding,
        screens: any ScreenProviding,
        clock: any BarwiseClock = SystemClock()
    ) {
        self.visibility = visibility
        self.accessibility = accessibility
        self.windowList = windowList
        self.screens = screens
        self.clock = clock
    }

    /// Invokes `item` using AX Menu Mirroring first (unless `forceTransientReveal == true`),
    /// falling back automatically to verified transient reveal + HID click for popovers & window extras.
    @discardableResult
    public func invoke(
        item: BarwiseBarItem,
        at anchorPoint: BarwisePoint,
        forceTransientReveal: Bool = false
    ) -> ItemInvocationResult {
        lastInvocationError = nil

        // 1. Primary zero-flicker AX Menu Mirroring path (third-party apps; system controls have
        //    shared ControlCenter PIDs / custom popovers and must use verified transient reveal).
        if !forceTransientReveal, case .app = item.target {
            let candidates = candidateBundleIDs(for: item)
            let preferredPID = item.pid ?? 0
            for bundleID in candidates {
                if let entries = accessibility.readMirroredMenu(
                    bundleID: bundleID,
                    pid: preferredPID,
                    itemIndex: item.axItemIndex
                ), !entries.isEmpty {
                    onDiagnosticLog?(
                        "Invoked \(item.fullDisplayName) via zero-flicker AX menu mirror (bundle=\(bundleID), entries=\(entries.count))"
                    )
                    onPresentMirroredMenu?(item, entries, anchorPoint)
                    return .mirroredMenuPresented(entryCount: entries.count)
                }
            }
            onDiagnosticLog?(
                "AX menu mirror unavailable for \(item.fullDisplayName) (bundles=\(candidates.joined(separator: ",")), pid=\(preferredPID), idx=\(item.axItemIndex)); falling back to transient reveal"
            )
        }

        // 2. Fallback: Transient Reveal (if hidden) + verified HID click + popover close watch
        cancelActiveTransientReveal()

        // Decision 3: Auto-conceal Barwise Bar so newly opened popovers are never obscured.
        if visibility.engineState.isRevealed {
            visibility.dispatch(.conceal)
        }

        let needsTransientReveal = item.section != .visible
        if !needsTransientReveal {
            // Item is already visible on the top bar: query live AX frame and verify no different app owns that pixel.
            let candidates = candidateBundleIDs(for: item)
            let liveItems = accessibility.liveExtraMenuBarItems(
                forBundleIDs: candidates,
                preferredPID: item.pid
            )
            if let matched = matchAXItem(for: item, in: liveItems, candidateBundleIDs: Set(candidates)),
               let frame = matched.frame
            {
                let center = BarwisePoint(
                    x: frame.x + frame.width * 0.5,
                    y: frame.y + frame.height * 0.5
                )
                let hit = accessibility.extraMenuBarItem(at: center)
                let verification = verifyHitOwner(
                    hit: hit,
                    targetItem: item,
                    matched: matched,
                    candidateBundleIDs: Set(candidates)
                )
                if case .differentApp(let ownerBundle, let ownerPID) = verification {
                    let message = "Aborted click for visible \(item.fullDisplayName): live hit-test at (\(Int(center.x)),\(Int(center.y))) hit \(ownerBundle) (PID \(ownerPID))."
                    lastInvocationError = message
                    onDiagnosticLog?(message)
                    return .failed(reason: message)
                }
                if accessibility.sendHIDClick(at: center) {
                    onDiagnosticLog?(
                        "Direct HID click dispatched for visible \(item.fullDisplayName) at (\(Int(center.x)),\(Int(center.y)))"
                    )
                    return .hidClickedVisibleItem
                }
            }
            let message = "Could not locate visible menu bar frame for \(item.fullDisplayName)."
            lastInvocationError = message
            onDiagnosticLog?(message)
            return .failed(reason: message)
        }

        // Capture pre-reveal layout generation & stale L-017 frame BEFORE mutating trackedApplications.
        let preRevealGeneration = accessibility.menuBarLayoutGeneration()
        let candidates = candidateBundleIDs(for: item)
        let preRevealFrame = matchAXItem(
            for: item,
            in: accessibility.visibleExtraMenuBarItems(),
            candidateBundleIDs: Set(candidates)
        )?.frame

        let placeAtLeftEdge = canPlaceTransientItemAtLeftEdge(for: item)
        activeTransientTarget = item.target
        visibility.beginTransientReveal(
            for: item.target,
            preferredPositionKey: item.positionKey,
            placeAtLeftEdge: placeAtLeftEdge
        )
        onDiagnosticLog?(
            "Started transient reveal for \(item.fullDisplayName) (placeAtLeftEdge=\(placeAtLeftEdge), posKey=\(item.positionKey ?? "none"))"
        )

        transientTask = Task { @MainActor [weak self] in
            await self?.runTransientRevealLifecycle(
                for: item,
                candidateBundleIDs: candidates,
                preRevealGeneration: preRevealGeneration,
                preRevealFrame: preRevealFrame
            )
        }

        return .transientRevealStarted(target: item.target)
    }

    /// Executes `AXPress` on a selected entry inside a mirrored `NSMenu` and auto-conceals Barwise Bar.
    @discardableResult
    public func selectMirroredMenuItem(item: BarwiseBarItem, axPath: [Int]) -> Bool {
        let candidates = candidateBundleIDs(for: item)
        let preferredPID = item.pid ?? 0
        var ok = false
        for bundleID in candidates {
            if accessibility.pressMirroredMenuItem(
                bundleID: bundleID,
                pid: preferredPID,
                itemIndex: item.axItemIndex,
                axPath: axPath
            ) {
                ok = true
                break
            }
        }
        onDiagnosticLog?(
            "Mirrored menu selection for \(item.fullDisplayName) path=\(axPath) -> \(ok ? "ok" : "failed")"
        )
        // Decision 3: Auto-conceal Barwise Bar after executing a mirrored menu action.
        if visibility.engineState.isRevealed {
            visibility.dispatch(.conceal)
        }
        if ok {
            onAfterMirroredMenuAction?(item)
        }
        return ok
    }

    /// Cancels any active transient reveal and immediately restores the item to its hidden section.
    public func cancelActiveTransientReveal() {
        transientTask?.cancel()
        transientTask = nil
        if let target = activeTransientTarget {
            activeTransientTarget = nil
            visibility.endTransientReveal(for: target)
        }
    }

    // MARK: - Transient Reveal Lifecycle

    private enum HitVerification: Equatable {
        case verifiedTarget
        case differentApp(bundleID: String, pid: Int32)
        case ambiguous
    }

    private func runTransientRevealLifecycle(
        for item: BarwiseBarItem,
        candidateBundleIDs: [String],
        preRevealGeneration: UInt64,
        preRevealFrame: BarwiseRect?
    ) async {
        defer {
            if activeTransientTarget == item.target {
                activeTransientTarget = nil
                visibility.endTransientReveal(for: item.target)
            }
        }

        let candidateSet = Set(candidateBundleIDs)

        // 1. Always allow an initial settle beat so MenuBarAgent receives the cfprefsd patch
        //    instead of reading stale L-017 pre-hide coordinates at t=0ms.
        var elapsedRevealMs: Int64 = 0
        do {
            try await clock.sleep(for: .milliseconds(Self.initialRevealSettleMs))
        } catch {
            return
        }
        elapsedRevealMs += Self.initialRevealSettleMs

        // 2. Poll targeted single-app live AX coordinates and verify live pixel ownership via
        //    AXUIElementCopyElementAtPosition before posting any HID click.
        var verifiedFrame: BarwiseRect?
        var verifiedAXItem: AXMenuBarItemInfo?
        var resolvedPID: Int32 = item.pid ?? 0
        var resolvedBundleID: String = item.bundleID ?? candidateBundleIDs.first ?? ""
        var resolvedItemIndex: Int = item.axItemIndex
        var lastMismatchDescription: String?

        while !Task.isCancelled && elapsedRevealMs <= Self.revealFrameTimeoutMs {
            let liveItems = accessibility.liveExtraMenuBarItems(
                forBundleIDs: candidateBundleIDs,
                preferredPID: resolvedPID > 0 ? resolvedPID : item.pid
            )

            if let matched = matchAXItem(for: item, in: liveItems, candidateBundleIDs: candidateSet),
               let frame = matched.frame
            {
                let clickPoint = BarwisePoint(
                    x: frame.x + frame.width * 0.5,
                    y: frame.y + frame.height * 0.5
                )
                let hit = accessibility.extraMenuBarItem(at: clickPoint)
                let verification = verifyHitOwner(
                    hit: hit,
                    targetItem: item,
                    matched: matched,
                    candidateBundleIDs: candidateSet
                )

                switch verification {
                case .verifiedTarget:
                    verifiedFrame = frame
                    verifiedAXItem = matched
                    resolvedPID = matched.pid
                    resolvedBundleID = matched.bundleID
                    resolvedItemIndex = matched.itemIndex
                    onDiagnosticLog?(
                        "Transient reveal verified via hit-test for \(item.fullDisplayName) at (\(Int(clickPoint.x)),\(Int(clickPoint.y))) after \(elapsedRevealMs)ms (pid=\(matched.pid))"
                    )

                case .differentApp(let ownerBundle, let ownerPID):
                    // Hard refusal: never click a coordinate currently owned by another app (e.g. Stats).
                    lastMismatchDescription = "\(ownerBundle) (PID \(ownerPID)) at (\(Int(clickPoint.x)),\(Int(clickPoint.y)))"

                case .ambiguous:
                    let currentGen = accessibility.menuBarLayoutGeneration()
                    let layoutAdvanced = currentGen != preRevealGeneration
                    let frameChanged = (preRevealFrame == nil) || !framesNearlyEqual(frame, preRevealFrame)
                    let settledEnough = layoutAdvanced || frameChanged || elapsedRevealMs >= Self.ambiguousSettleFloorMs

                    if settledEnough && !pointCollidesWithNotchOrOtherVisibleItem(
                        clickPoint,
                        excludingBundleIDs: candidateSet,
                        excludingPID: matched.pid
                    ) {
                        verifiedFrame = frame
                        verifiedAXItem = matched
                        resolvedPID = matched.pid
                        resolvedBundleID = matched.bundleID
                        resolvedItemIndex = matched.itemIndex
                        onDiagnosticLog?(
                            "Transient reveal accepted (ambiguous hit-test) for \(item.fullDisplayName) at (\(Int(clickPoint.x)),\(Int(clickPoint.y))) after \(elapsedRevealMs)ms (layoutAdvanced=\(layoutAdvanced), frameChanged=\(frameChanged))"
                        )
                    }
                }

                if verifiedFrame != nil {
                    break
                }
            }

            if elapsedRevealMs >= Self.revealFrameTimeoutMs {
                break
            }
            do {
                try await clock.sleep(for: .milliseconds(Self.revealPollIntervalMs))
            } catch {
                return
            }
            elapsedRevealMs += Self.revealPollIntervalMs
        }

        guard !Task.isCancelled, let frame = verifiedFrame else {
            let reason: String
            if let mismatch = lastMismatchDescription {
                reason = "Aborted transient click for \(item.fullDisplayName): MenuBarAgent never placed it cleanly (occupied by \(mismatch))."
            } else {
                reason = "Timed out waiting for \(item.fullDisplayName) to appear on the menu bar."
            }
            lastInvocationError = reason
            onDiagnosticLog?(reason)
            return
        }

        // Capture the crisp, unselected status item graphic right before clicking it
        // (covers items that overflowed behind the notch during startup capture).
        if let verifiedAXItem {
            await onBeforeTransientClick?(item, verifiedAXItem)
        }

        // 3. Snapshot any pre-existing windows owned by the target BEFORE dispatching the click
        //    so permanent background windows (e.g. Qt/Electron tray apps with a hidden/normal window
        //    at layer=0 near y=34 like Windscribe) never falsely look like an open menu bar popover.
        let clickPoint = BarwisePoint(
            x: frame.x + frame.width * 0.5,
            y: frame.y + frame.height * 0.5
        )
        let display = screens.displayGeometry(containing: clickPoint)
        let menuBarBottomY = display.screenBounds.y + display.menuBarHeight

        var preClickWindowFrames: [UInt32: BarwiseRect] = [:]
        if resolvedPID > 0 {
            let baseline = visibility.core.detectOpenPopoverWindows(
                ownerPID: resolvedPID,
                windows: windowList.listWindows(),
                menuBarBottomY: menuBarBottomY,
                screenBounds: display.screenBounds
            )
            for win in baseline {
                preClickWindowFrames[win.windowId] = win.effectiveBounds
            }
        }

        // Dispatch tagged HID-sourced click at the verified revealed item's center.
        guard accessibility.sendHIDClick(at: clickPoint) else {
            let msg = "Failed to dispatch HID click for \(item.fullDisplayName)."
            lastInvocationError = msg
            onDiagnosticLog?(msg)
            return
        }
        accessibility.scheduleSnapshotRefresh()

        // 4. Watch for the app's popover / MenuBarExtra(.window) / NSMenu to appear and then close.
        var elapsedWaitMs: Int64 = 0
        var sawPopoverOpen = false

        while !Task.isCancelled && elapsedWaitMs < Self.maxPopoverWatchDurationMs {
            do {
                try await clock.sleep(for: .milliseconds(Self.popoverPollIntervalMs))
            } catch {
                return
            }
            elapsedWaitMs += Self.popoverPollIntervalMs

            let activePopoverWindows: [ClassifiedPopoverWindow]
            if resolvedPID > 0 {
                let rawOpen = visibility.core.detectOpenPopoverWindows(
                    ownerPID: resolvedPID,
                    windows: windowList.listWindows(),
                    menuBarBottomY: menuBarBottomY,
                    screenBounds: display.screenBounds
                )
                activePopoverWindows = rawOpen.filter { win in
                    // Ignore windows that already existed at the exact same bounds before the click.
                    if let baselineBounds = preClickWindowFrames[win.windowId],
                       framesNearlyEqual(win.effectiveBounds, baselineBounds)
                    {
                        return false
                    }
                    // Elevated floating popovers/menus (layer >= 3: NSPopover, NSMenu, MenuBarExtra)
                    // always count as active menu bar UI.
                    if win.layer >= 3 {
                        return true
                    }
                    // Standard desktop windows (layer <= 0) only count as a menu-bar popover when
                    // anchored horizontally near the clicked status item; normal app windows opened
                    // elsewhere on screen (e.g. x=0) must not hold the menu bar icon hostage.
                    let horizontalSlack = 240.0
                    return clickPoint.x >= (win.effectiveBounds.x - horizontalSlack)
                        && clickPoint.x <= (win.effectiveBounds.x + win.effectiveBounds.width + horizontalSlack)
                }
            } else {
                activePopoverWindows = []
            }

            let isAXMenuSelected = resolvedPID > 0 && accessibility.isMenuBarItemSelected(
                bundleID: resolvedBundleID,
                pid: resolvedPID,
                itemIndex: resolvedItemIndex
            )

            if !activePopoverWindows.isEmpty || isAXMenuSelected {
                sawPopoverOpen = true
            } else if sawPopoverOpen {
                // Popover/menu opened and has now closed — capture updated unselected graphic before re-hiding!
                if let rehideHook = onBeforeTransientRehide, let verifiedAXItem {
                    try? await clock.sleep(for: .milliseconds(120))
                    if !Task.isCancelled {
                        await rehideHook(item, verifiedAXItem)
                    }
                }
                onDiagnosticLog?(
                    "Transient reveal finished for \(item.fullDisplayName) after \(elapsedWaitMs)ms (menu/popover closed)"
                )
                return
            } else if elapsedWaitMs >= Self.noWindowSafetyTimeoutMs {
                // Decision 3: 2s safety timeout when no popover/menu window ever opened (e.g. one-click toggle).
                if let rehideHook = onBeforeTransientRehide, let verifiedAXItem {
                    await rehideHook(item, verifiedAXItem)
                }
                onDiagnosticLog?(
                    "Transient reveal safety timeout (\(Self.noWindowSafetyTimeoutMs)ms) reached for \(item.fullDisplayName); re-hiding"
                )
                return
            }
        }
        if !Task.isCancelled {
            onDiagnosticLog?(
                "Transient reveal max watch duration (\(Self.maxPopoverWatchDurationMs)ms) reached for \(item.fullDisplayName); re-hiding"
            )
        }
    }

    // MARK: - Target & Ownership Matching

    private func candidateBundleIDs(for item: BarwiseBarItem) -> [String] {
        var result: [String] = []
        func appendUnique(_ id: String?) {
            guard let id, !id.isEmpty, !result.contains(id) else { return }
            result.append(id)
        }

        appendUnique(item.bundleID)
        switch item.target {
        case .app(let appID):
            appendUnique(appID)
            if let entry = visibility.discoveredApps.first(where: { $0.key.canonicalID == appID }) {
                for loc in entry.menuItemLocations {
                    appendUnique(loc.canonicalID)
                }
            }
        case .systemControl(let control):
            switch control {
            case .spotlight:
                appendUnique("com.apple.Spotlight")
                appendUnique("com.apple.campo")
                appendUnique("com.apple.controlcenter")
            case .textInput:
                appendUnique("com.apple.TextInputMenuAgent")
            default:
                appendUnique("com.apple.controlcenter")
                appendUnique("com.apple.MenuBarAgent")
                appendUnique("com.apple.systemuiserver")
            }
        }
        return result
    }

    private func matchAXItem(
        for item: BarwiseBarItem,
        in candidates: [AXMenuBarItemInfo],
        candidateBundleIDs: Set<String>
    ) -> AXMenuBarItemInfo? {
        let matching = candidates.filter { ax in
            ax.isVisibleOnBar
                && ax.frame != nil
                && candidateBundleIDs.contains(ax.bundleID)
        }
        guard !matching.isEmpty else { return nil }

        // System controls share Control Center's bundle ID (and default axItemIndex == 0):
        // match strictly by semantic system-control identity first so we never hit Clock/BentoBox.
        if case .systemControl(let control) = item.target {
            if let exactControl = matching.first(where: { ax in
                BarwiseItemCatalog.resolveManageableTarget(
                    forAXItem: ax,
                    isProtected: { visibility.core.isProtectedAppID($0) }
                )?.target == .systemControl(control: control)
            }) {
                return exactControl
            }
            if let label = item.itemLabel?.lowercased() {
                if let byLabel = matching.first(where: { $0.displayLabel?.lowercased() == label }) {
                    return byLabel
                }
            }
            return matching.count == 1 ? matching.first : nil
        }

        // Third-party apps: match by autosaveName/positionKey suffix -> displayLabel -> axItemIndex -> first.
        if let posKey = item.positionKey, let sepRange = posKey.range(of: "::") {
            let suffix = String(posKey[sepRange.upperBound...])
            if !suffix.isEmpty,
               let exactAutosave = matching.first(where: { $0.autosaveName == suffix })
            {
                return exactAutosave
            }
        }
        if let label = item.itemLabel, !label.isEmpty,
           let byLabel = matching.first(where: { $0.displayLabel == label })
        {
            return byLabel
        }
        if let exactIndex = matching.first(where: { $0.itemIndex == item.axItemIndex }) {
            return exactIndex
        }
        return matching.first
    }

    private func verifyHitOwner(
        hit: AXMenuBarItemInfo?,
        targetItem: BarwiseBarItem,
        matched: AXMenuBarItemInfo,
        candidateBundleIDs: Set<String>
    ) -> HitVerification {
        guard let hit else {
            return .ambiguous
        }
        if hit.bundleID.isEmpty {
            return .ambiguous
        }

        if case .systemControl(let control) = targetItem.target {
            if let resolved = BarwiseItemCatalog.resolveManageableTarget(
                forAXItem: hit,
                isProtected: { visibility.core.isProtectedAppID($0) }
            ) {
                return resolved.target == .systemControl(control: control)
                    ? .verifiedTarget
                    : .differentApp(bundleID: hit.bundleID, pid: hit.pid)
            }
            if hit.bundleID == "com.apple.MenuBarAgent" {
                return .ambiguous
            }
            // Control Center returned Clock/BentoBox or another unmanageable module.
            return .differentApp(bundleID: hit.bundleID, pid: hit.pid)
        }

        if hit.bundleID == "com.apple.MenuBarAgent" {
            return .ambiguous
        }

        if (matched.pid > 0 && hit.pid == matched.pid) || candidateBundleIDs.contains(hit.bundleID) {
            return .verifiedTarget
        }
        return .differentApp(bundleID: hit.bundleID, pid: hit.pid)
    }

    private func pointCollidesWithNotchOrOtherVisibleItem(
        _ point: BarwisePoint,
        excludingBundleIDs: Set<String>,
        excludingPID: Int32
    ) -> Bool {
        let display = screens.displayGeometry(containing: point)
        if let notch = display.notchRect,
           point.x >= notch.x && point.x <= notch.x + notch.width
            && point.y >= notch.y && point.y <= notch.y + notch.height
        {
            return true
        }

        var hiddenAppIDs = Set<String>()
        for entry in visibility.discoveredApps where !entry.isAllowed {
            if let canonical = entry.key.canonicalID {
                hiddenAppIDs.insert(canonical)
            }
            for loc in entry.menuItemLocations {
                if let helperID = loc.canonicalID {
                    hiddenAppIDs.insert(helperID)
                }
            }
        }

        for other in accessibility.visibleExtraMenuBarItems() {
            if other.pid == excludingPID || excludingBundleIDs.contains(other.bundleID) {
                continue
            }
            if hiddenAppIDs.contains(other.bundleID) {
                continue
            }
            guard let frame = other.frame else { continue }
            if point.x >= frame.x && point.x <= frame.x + frame.width
                && point.y >= frame.y && point.y <= frame.y + frame.height
            {
                return true
            }
        }
        return false
    }

    private func canPlaceTransientItemAtLeftEdge(for item: BarwiseBarItem) -> Bool {
        let display = screens.activeDisplayGeometry()
        guard !display.isFullscreenHidden else { return false }

        let leftBoundaryX: Double
        if let notch = display.notchRect {
            leftBoundaryX = notch.x + notch.width + 8.0
        } else {
            let appMenuMaxX = accessibility
                .frontmostAppMenuFrames()
                .map { $0.x + $0.width }
                .max() ?? 0.0
            leftBoundaryX = max(display.screenBounds.x + 8.0, appMenuMaxX + 8.0)
        }

        var hiddenAppIDs = Set<String>()
        for entry in visibility.discoveredApps where !entry.isAllowed {
            if let canonical = entry.key.canonicalID {
                hiddenAppIDs.insert(canonical)
            }
            for loc in entry.menuItemLocations {
                if let helperID = loc.canonicalID {
                    hiddenAppIDs.insert(helperID)
                }
            }
        }

        var visibleLeftEdges: [Double] = accessibility
            .visibleExtraMenuBarItems()
            .filter { !hiddenAppIDs.contains($0.bundleID) }
            .compactMap { $0.frame?.x }
        if let anchor = screens.anchorStatusItemFrame(), anchor.width > 0.5 {
            visibleLeftEdges.append(anchor.x)
        }

        guard let leftmostVisibleX = visibleLeftEdges.min() else {
            // No visible status items measured yet — plenty of room on the left edge.
            return true
        }

        let estimatedRequiredWidth = max(36.0, Double(max(1, item.siblingCount)) * 32.0)
        return (leftmostVisibleX - leftBoundaryX) >= estimatedRequiredWidth
    }

    private func framesNearlyEqual(_ lhs: BarwiseRect, _ rhs: BarwiseRect?) -> Bool {
        guard let rhs else { return false }
        return abs(lhs.x - rhs.x) < 1.5
            && abs(lhs.y - rhs.y) < 1.5
            && abs(lhs.width - rhs.width) < 1.5
            && abs(lhs.height - rhs.height) < 1.5
    }
}
