import BarwiseKit
import Foundation
import Testing

// MARK: - Phase 4 Host-Safe Mocks

private final class P4MockAccessibilityClient: AccessibilityClient, @unchecked Sendable {
    private let lock = NSLock()
    private var trusted: Bool

    init(trusted: Bool) {
        self.trusted = trusted
    }

    func setTrusted(_ value: Bool) {
        lock.lock()
        trusted = value
        lock.unlock()
    }

    func isTrusted(prompt: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return trusted
    }

    func visibleExtraMenuBarItems() -> [AXMenuBarItemInfo] { [] }
    func startObservingMenuBarLayout(
        onLayoutChanged: @escaping @Sendable () -> Void,
        onMenuBarAgentRestarted: @escaping @Sendable () -> Void
    ) {}
    func stopObservingMenuBarLayout() {}
}

private final class P4MockFileAccess: FileAccessProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var grantedTargets: Set<MenuBarPlistTarget>

    init(granted: Set<MenuBarPlistTarget>) {
        self.grantedTargets = granted
    }

    func setGranted(_ granted: Bool, for target: MenuBarPlistTarget) {
        lock.lock()
        if granted {
            grantedTargets.insert(target)
        } else {
            grantedTargets.remove(target)
        }
        lock.unlock()
    }

    func hasBookmark(for target: MenuBarPlistTarget) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return grantedTargets.contains(target)
    }

    func resolveURL(for target: MenuBarPlistTarget, promptIfMissing: Bool) -> URL? {
        hasBookmark(for: target) ? URL(fileURLWithPath: "/tmp/\(target.fileName)") : nil
    }

    func clearBookmarks() {
        lock.lock()
        grantedTargets.removeAll()
        lock.unlock()
    }
}

private final class P4MockOnboardingStore: OnboardingStateStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var completed: Bool

    init(completed: Bool = false) {
        self.completed = completed
    }

    var hasCompletedOnboarding: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return completed
        }
        set {
            lock.lock()
            completed = newValue
            lock.unlock()
        }
    }
}

private final class P4MockVisibilityBackend: VisibilityBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var trackedApps: [TrackedAppEntry]
    private var positions: [PositionEntry]

    init(trackedApps: [TrackedAppEntry], positions: [PositionEntry]) {
        self.trackedApps = trackedApps
        self.positions = positions
    }

    func isAllowed(appID: String) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return trackedApps.first(where: { $0.key.canonicalID == appID })?.isAllowed
    }

    func currentPositions() -> [PositionEntry] {
        lock.lock()
        defer { lock.unlock() }
        return positions
    }

    func readTrackedApplications() throws -> [TrackedAppEntry] {
        lock.lock()
        defer { lock.unlock() }
        return trackedApps
    }

    func applyTrackedAppPatches(_ patches: [TrackedAppPatch]) throws -> TrackedPatchResult {
        lock.lock()
        defer { lock.unlock() }
        var changed: [String] = []
        var unchanged: [String] = []
        var notFound: [String] = []
        for patch in patches {
            if let idx = trackedApps.firstIndex(where: { $0.key.canonicalID == patch.targetId }) {
                if trackedApps[idx].isAllowed != patch.isAllowed {
                    trackedApps[idx].isAllowed = patch.isAllowed
                    changed.append(patch.targetId)
                } else {
                    unchanged.append(patch.targetId)
                }
            } else {
                notFound.append(patch.targetId)
            }
        }
        return TrackedPatchResult(
            patchedBytes: Data(),
            changedKeys: changed,
            unchangedKeys: unchanged,
            notFoundTargets: notFound
        )
    }

    func readPreferredPositions() throws -> [PositionEntry] {
        lock.lock()
        defer { lock.unlock() }
        return positions
    }

    func applyPreferredPositionPatches(_ patches: [PositionEntry]) throws {
        lock.lock()
        defer { lock.unlock() }
        for patch in patches {
            if let idx = positions.firstIndex(where: { $0.key == patch.key }) {
                positions[idx] = patch
            } else {
                positions.append(patch)
            }
        }
    }

    func readSystemControlBaseline(_ control: SystemControlId) throws -> SystemControlBaseline {
        .controlCenterInt(value: 18)
    }

    func setSystemControl(_ control: SystemControlId, visible: Bool) throws {}
    func restoreSystemControl(_ action: SystemControlRestoreAction) throws {}
    func resyncMenuBarAgent() throws {}
}

private final class P4MockScreenProvider: ScreenProviding, @unchecked Sendable {
    func activeDisplayGeometry() -> DisplayMenuBarGeometry {
        DisplayMenuBarGeometry(
            displayId: "main",
            screenBounds: BarwiseRect(x: 0, y: 0, width: 1512, height: 982),
            menuBarHeight: 30,
            notchRect: nil,
            isFullscreenHidden: false
        )
    }
    func displayGeometry(containing point: BarwisePoint) -> DisplayMenuBarGeometry { activeDisplayGeometry() }
    func anchorStatusItemFrame() -> BarwiseRect? { nil }
    func currentMouseLocation() -> BarwisePoint { BarwisePoint(x: 100, y: 100) }
}

private final class P4MockAppearanceObserver: AppearanceObserving, @unchecked Sendable {
    func isDarkMode() -> Bool { false }
    func isReduceTransparencyEnabled() -> Bool { false }
    func startObserving(
        onAppearanceChanged: @escaping @Sendable () -> Void,
        onScreensOrSpacesChanged: @escaping @Sendable () -> Void
    ) {}
    func stopObserving() {}
}

// MARK: - 4.1 Onboarding & Partial Degraded Mode Tests

@MainActor
@Test
func firstLaunchAutoPresentsOnboardingAndRespectsSkip() {
    let ax = P4MockAccessibilityClient(trusted: false)
    let files = P4MockFileAccess(granted: [.controlCenter])
    let store = P4MockOnboardingStore(completed: false)

    let coordinator = PermissionHealthCoordinator(
        accessibility: ax,
        fileAccess: files,
        onboardingStore: store
    )

    // First launch with missing permissions -> auto-show onboarding, partial degraded capabilities intact.
    #expect(coordinator.snapshot.shouldAutoPresentOnboardingOnLaunch == true)
    #expect(coordinator.snapshot.isDegraded == true)
    #expect(coordinator.snapshot.canHideItems == true)
    #expect(coordinator.snapshot.canReorderItems == false)
    #expect(coordinator.snapshot.canUseAccessibilityFeatures == false)
    #expect(coordinator.snapshot.missingPermissions == [.accessibility, .menuBarLayoutPlist])

    // Skipping/dismissing prevents auto-popup on future launches while remaining calmly in Degraded Mode.
    coordinator.markOnboardingCompleted()
    #expect(coordinator.snapshot.shouldAutoPresentOnboardingOnLaunch == false)
    #expect(coordinator.snapshot.isDegraded == true)
}

@MainActor
@Test
func livePermissionRevocationAndRecoveryEmitHealthCallbacks() {
    let ax = P4MockAccessibilityClient(trusted: true)
    let files = P4MockFileAccess(granted: [.controlCenter, .menuBarLayout])
    let store = P4MockOnboardingStore(completed: true)

    let coordinator = PermissionHealthCoordinator(
        accessibility: ax,
        fileAccess: files,
        onboardingStore: store
    )

    var transitions: [Bool] = []
    coordinator.onHealthChanged = { snap in
        transitions.append(snap.isHealthy)
    }

    #expect(coordinator.snapshot.isHealthy == true)
    #expect(coordinator.snapshot.shouldAutoPresentOnboardingOnLaunch == false)

    // Revoke Accessibility -> transitions to partial Degraded Mode without triggering auto-onboarding.
    ax.setTrusted(false)
    let degraded = coordinator.refresh()
    #expect(degraded.isDegraded == true)
    #expect(degraded.canHideItems == true)
    #expect(degraded.canReorderItems == true)
    #expect(degraded.canUseAccessibilityFeatures == false)
    #expect(degraded.shouldAutoPresentOnboardingOnLaunch == false)

    // Re-grant Accessibility -> heals back to Healthy.
    ax.setTrusted(true)
    let healed = coordinator.refresh()
    #expect(healed.isHealthy == true)
    #expect(transitions == [false, true])
}

// MARK: - 4.2 Visual 3-Zone Layout Board & Slot Reordering Tests

@MainActor
@Test
func layoutBoardProjectsThreeZonesOrdersVisibleLeftToRightAndPlansReorders() throws {
    let core = CoreBridge()
    var cfg = core.defaultLayoutConfig()
    cfg = try core.setSection(config: cfg, target: .app(id: "com.example.hidden"), section: .hidden)
    cfg = try core.setSection(config: cfg, target: .app(id: "com.example.secret"), section: .alwaysHidden)
    cfg = try core.setShowWhileFrontmost(config: cfg, target: .app(id: "com.example.hidden"), enabled: true)

    let apps: [TrackedAppEntry] = [
        TrackedAppEntry(key: .bundle(bundleId: "com.barwise.app"), isAllowed: true, location: nil, menuItemLocations: []),
        TrackedAppEntry(key: .bundle(bundleId: "eu.exelban.Stats"), isAllowed: true, location: nil, menuItemLocations: []),
        TrackedAppEntry(key: .bundle(bundleId: "com.knollsoft.Rectangle"), isAllowed: true, location: nil, menuItemLocations: []),
        TrackedAppEntry(key: .bundle(bundleId: "com.example.hidden"), isAllowed: false, location: nil, menuItemLocations: []),
        TrackedAppEntry(key: .bundle(bundleId: "com.example.secret"), isAllowed: false, location: nil, menuItemLocations: []),
    ]

    // Higher position = further LEFT on macOS 27 menu bar; Clock = 0.0 is rightmost.
    let positions: [PositionEntry] = [
        PositionEntry(key: "module:Clock", position: 0.0),
        PositionEntry(key: "module:BentoBox-0", position: 117.5),
        PositionEntry(key: "status:com.knollsoft.Rectangle::Item-0", position: 210.0),
        PositionEntry(key: "status:eu.exelban.Stats::RAM_mini", position: 300.0),
        PositionEntry(key: "status:eu.exelban.Stats::CPU_mini", position: 340.0),
        PositionEntry(key: "status:com.barwise.app::Item-0", position: 420.0),
    ]

    let snapshot = LayoutBoardModel.build(
        discoveredApps: apps,
        systemControls: [],
        preferredPositions: positions,
        config: cfg,
        core: core
    )

    // Visible order left-to-right: Barwise (420) -> Stats (340, 2 icons) -> Rectangle (210)
    #expect(snapshot.visible.map(\.bundleID) == ["com.barwise.app", "eu.exelban.Stats", "com.knollsoft.Rectangle"])
    #expect(snapshot.visible[0].isProtected == true)
    #expect(snapshot.visible[1].slotCount == 2)
    #expect(snapshot.visible[1].positionKeys == ["status:eu.exelban.Stats::CPU_mini", "status:eu.exelban.Stats::RAM_mini"])
    #expect(snapshot.hidden.map(\.bundleID) == ["com.example.hidden"])
    #expect(snapshot.hidden[0].isShowWhileFrontmost == true)
    #expect(snapshot.alwaysHidden.map(\.bundleID) == ["com.example.secret"])

    // Drag Rectangle (rightmost) left onto Barwise (leftmost) -> places Rectangle to the left of Barwise.
    let chipSteps = LayoutBoardModel.planVisibleChipReorder(
        draggedID: "app:com.knollsoft.Rectangle",
        ontoDestinationID: "app:com.barwise.app",
        visibleItems: snapshot.visible,
        allPreferredPositions: positions
    )
    #expect(chipSteps.count == 1)
    #expect(chipSteps[0].movedKey == "status:com.knollsoft.Rectangle::Item-0")
    #expect(chipSteps[0].rightNeighbor == "status:com.barwise.app::Item-0")
    #expect(chipSteps[0].leftNeighbor == nil)

    // Verify planned step solves cleanly in Rust midpoint solver (> 420.0).
    let solved = try core.solveMidpointReorder(
        currentPositions: positions,
        movedKey: chipSteps[0].movedKey,
        rightNeighbor: chipSteps[0].rightNeighbor,
        leftNeighbor: chipSteps[0].leftNeighbor
    )
    #expect(solved.targetPosition > 420.0)

    // Fine-tune slot reorder refuses to drop right of module:Clock.
    let fineStep = LayoutBoardModel.planFineTuneSlotReorder(
        draggedKey: "status:eu.exelban.Stats::CPU_mini",
        ontoDestinationKey: "module:Clock",
        fineTuneSlots: snapshot.fineTuneSlots
    )
    #expect(fineStep != nil)
    #expect(fineStep?.rightNeighbor == "module:Clock")

    // Live search filters cleanly across display names & bundle IDs.
    let filtered = LayoutBoardModel.build(
        discoveredApps: apps,
        systemControls: core.allSystemControls(),
        preferredPositions: positions,
        config: cfg,
        core: core,
        searchQuery: "rect"
    )
    #expect(filtered.visible.map(\.bundleID) == ["com.knollsoft.Rectangle"])
    #expect(filtered.hidden.isEmpty)
}

// MARK: - 4.2 Diagnostic Report Sanitization Tests

@Test
func diagnosticReportRedactsUserPathsWhilePreservingBundleIDsAndSections() {
    let core = CoreBridge()
    let perm = PermissionHealthSnapshot(
        isAccessibilityGranted: true,
        hasControlCenterPlistAccess: true,
        hasMenuBarLayoutPlistAccess: false,
        hasCompletedOnboarding: true
    )
    let input = DiagnosticReportInput(
        appVersion: "1.0.0",
        buildNumber: "100",
        coreVersion: core.version(),
        targetArch: "aarch64",
        osVersion: "Version 27.2.1 (Build 26B131)",
        generatedAtISO8601: "2026-12-14T20:00:00Z",
        permissionSnapshot: perm,
        loginItemStatus: .enabled,
        isPaused: false,
        isPresentationActive: false,
        isDarkMode: true,
        isReduceTransparencyEnabled: false,
        displays: [
            ConnectedDisplayInfo(
                displayID: "main",
                localizedName: "Built-in Retina Display",
                widthPt: 1512,
                heightPt: 982,
                hasNotch: true,
                isMain: true
            )
        ],
        activeOverlaySummary: "1 / 1 display(s) styled — Split Pills",
        journalSnapshot: nil,
        layoutConfig: core.defaultLayoutConfig(),
        appearanceConfig: core.defaultAppearanceConfig(),
        discoveredAppCount: 5,
        preferredPositionCount: 12,
        lastErrorMessage: "Failed reading /Users/ahmet/Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar.plist",
        recoveryNotice: nil,
        unifiedLogs: "2026-12-14 20:00:00 I Barwise: Loaded /Users/ahmet/Desktop/Barwise.app for com.barwise.fakeitems",
        logSourceDescription: "/usr/bin/log show --last 15m",
        homeDirectoryPath: "/Users/ahmet"
    )

    let report = DiagnosticReportBuilder.buildReport(input)
    #expect(report.contains("/Users/ahmet") == false)
    #expect(report.contains("~/Desktop/Barwise.app"))
    #expect(report.contains("~/Library/Group Containers/com.apple.MenuBar"))
    #expect(report.contains("com.barwise.fakeitems"))
    #expect(report.contains("Barwise App Version:  1.0.0"))
    #expect(report.contains("Built-in Retina Display"))
    #expect(report.contains("Degraded Mode — Menu Bar Layout File Needed"))
}

// MARK: - 4.2 Scoped Resets & Per-Display Reveal Override Tests

@MainActor
@Test
func scopedResetsRestoreHiddenItemsAndOptionallyKeepCustomThemes() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("barwise-p4-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P4MockVisibilityBackend(
        trackedApps: [
            TrackedAppEntry(key: .bundle(bundleId: "com.example.tool"), isAllowed: true, location: nil, menuItemLocations: []),
        ],
        positions: [
            PositionEntry(key: "module:Clock", position: 0.0),
        ]
    )
    let ax = P4MockAccessibilityClient(trusted: true)
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: MockClock(),
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    let overlay = OverlayCoordinator(
        visibility: visibility,
        accessibility: ax,
        screens: P4MockScreenProvider(),
        appearanceObserver: P4MockAppearanceObserver(),
        clock: MockClock(),
        appearancePath: dir.appendingPathComponent("appearance.json").path
    )

    visibility.start()
    overlay.start()

    // Hide an app, set an external display override, and save a custom theme.
    try visibility.updateSection(target: .app(id: "com.example.tool"), section: .hidden)
    try visibility.updateDisplayRevealMode(displayID: "display-2", mode: .inlineExpand)
    #expect(backend.isAllowed(appID: "com.example.tool") == false)

    // Clear external display override -> falls back cleanly.
    try visibility.clearDisplayRevealMode(displayID: "display-2")
    #expect(visibility.config.perDisplayRevealModes.isEmpty)

    // Reset layout rules -> restores hidden app via WAL journal and clears rules.
    try visibility.resetLayoutRulesToDefault()
    #expect(backend.isAllowed(appID: "com.example.tool") == true)
    #expect(visibility.config.rules.isEmpty)

    // Appearance reset keeping custom themes vs wiping them.
    let frostedID = try #require(overlay.builtinPresets.first(where: { $0.name == "Frosted" })?.id)
    try overlay.selectTheme(id: frostedID, enableStyling: true)
    try overlay.saveCurrentAsCustomTheme(id: "custom-night", name: "Night")
    #expect(overlay.config.menuBarStylingEnabled == true)
    #expect(overlay.config.customThemes.count == 1)

    try overlay.resetAppearanceToDefault(preserveCustomThemes: true)
    #expect(overlay.config.menuBarStylingEnabled == false)
    #expect(overlay.config.customThemes.count == 1)

    try overlay.resetAppearanceToDefault(preserveCustomThemes: false)
    #expect(overlay.config.customThemes.isEmpty)
}

// MARK: - Performance & Stability Regression Tests

@MainActor
@Test
func overlayRecomputeAndHiddenSecondaryBarSuppressNoOpCallbacks() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("barwise-noop-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P4MockVisibilityBackend(
        trackedApps: [
            TrackedAppEntry(key: .bundle(bundleId: "com.example.tool"), isAllowed: true, location: nil, menuItemLocations: []),
        ],
        positions: [
            PositionEntry(key: "module:Clock", position: 0.0),
        ]
    )
    let ax = P4MockAccessibilityClient(trusted: true)
    let screens = P4MockScreenProvider()
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: MockClock(),
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    let overlay = OverlayCoordinator(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        appearanceObserver: P4MockAppearanceObserver(),
        clock: MockClock(),
        appearancePath: dir.appendingPathComponent("appearance.json").path
    )
    let secondaryBar = SecondaryBarCoordinator(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        clock: MockClock()
    )

    visibility.start()
    overlay.start()

    var overlayCallbacks = 0
    var appearanceCallbacks = 0
    var barPresentationCallbacks = 0
    overlay.onOverlaysChanged = { overlayCallbacks += 1 }
    overlay.onAppearanceStateChanged = { appearanceCallbacks += 1 }
    secondaryBar.onPresentationChanged = { barPresentationCallbacks += 1 }

    // Repeated unchanged recompute & appearance notifications must emit 0 callbacks (prevents CPU loops).
    overlay.recompute()
    overlay.recompute()
    overlay.handleSystemAppearanceChanged()
    #expect(overlayCallbacks == 0)
    #expect(appearanceCallbacks == 0)

    // Repeated syncFromVisibility while Barwise Bar remains hidden must emit 0 callbacks.
    secondaryBar.syncFromVisibility()
    secondaryBar.syncFromVisibility()
    #expect(barPresentationCallbacks == 0)

    // Real theme change emits exactly once, then subsequent unchanged recompute emits 0.
    try overlay.selectTheme(id: "builtin-split-pills", enableStyling: true)
    #expect(overlayCallbacks == 1)
    #expect(appearanceCallbacks == 1)
    overlay.recompute()
    #expect(overlayCallbacks == 1)
    #expect(appearanceCallbacks == 1)
}

@MainActor
@Test
func itemCatalogHandlesDuplicateBarwiseBarOrderSafely() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("barwise-dup-order-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P4MockVisibilityBackend(
        trackedApps: [
            TrackedAppEntry(key: .bundle(bundleId: "com.example.alpha"), isAllowed: true, location: nil, menuItemLocations: []),
        ],
        positions: []
    )
    let ax = P4MockAccessibilityClient(trusted: true)
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: MockClock(),
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()

    var cfg = visibility.config
    cfg.barwiseBarOrder = ["app:com.example.alpha::fallback", "app:com.example.alpha::fallback"]
    try visibility.replaceConfig(cfg)

    let items = BarwiseItemCatalog.buildAllItems(visibility: visibility, accessibility: ax)
    #expect(items.contains(where: { $0.bundleID == "com.example.alpha" }))
}

private struct P4MockWindowList: WindowListProviding {
    func listWindows() -> [WindowSnapshot] { [] }
}

@MainActor
@Test
func passiveVisualSeparatorsIntegrateAcrossBoardBarwiseBarAndSearch() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("barwise-separators-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P4MockVisibilityBackend(
        trackedApps: [
            TrackedAppEntry(key: .bundle(bundleId: "com.barwise.app"), isAllowed: true, location: nil, menuItemLocations: []),
            TrackedAppEntry(key: .bundle(bundleId: "com.example.alpha"), isAllowed: true, location: nil, menuItemLocations: []),
            TrackedAppEntry(key: .bundle(bundleId: "com.example.beta"), isAllowed: true, location: nil, menuItemLocations: []),
        ],
        positions: [
            PositionEntry(key: "status:com.barwise.app::Item-0", position: 260.0),
            PositionEntry(key: "status:com.barwise.app::barwise-sep-s1", position: 210.0),
            PositionEntry(key: "status:com.example.alpha::Item-0", position: 180.0),
            PositionEntry(key: "module:Clock", position: 0.0),
        ]
    )
    let ax = P4MockAccessibilityClient(trusted: true)
    let screens = P4MockScreenProvider()
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: MockClock(),
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    let secondaryBar = SecondaryBarCoordinator(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        clock: MockClock()
    )
    let invocation = ItemInvocationCoordinator(
        visibility: visibility,
        accessibility: ax,
        windowList: P4MockWindowList(),
        screens: screens,
        clock: MockClock()
    )
    let search = SearchCoordinator(
        visibility: visibility,
        accessibility: ax,
        invocation: invocation
    )
    visibility.start()

    try visibility.updateSection(target: .app(id: "com.example.alpha"), section: .hidden)
    try visibility.updateSection(target: .app(id: "com.example.beta"), section: .hidden)

    let topSep = MenuBarSeparator(
        id: "s1",
        name: "Work Divider",
        style: .hairline,
        location: .topMenuBar,
        widthPt: 4,
        opacityPercent: 40,
        leadingSpacePt: 6,
        trailingSpacePt: 10
    )
    let barSep = MenuBarSeparator(
        id: "s2",
        name: "",
        style: .dot,
        location: .barwiseBar,
        widthPt: 6,
        opacityPercent: 40,
        leadingSpacePt: 8,
        trailingSpacePt: 14
    )
    try visibility.addSeparator(topSep)
    try visibility.addSeparator(barSep)

    #expect(visibility.core.separatorCoreWidthPt(topSep) == 4)
    #expect(visibility.core.separatorTotalWidthPt(topSep) == 20)
    #expect(visibility.core.separatorDisplayName(topSep) == "Work Divider")
    #expect(visibility.core.separatorDisplayName(barSep) == "Separator #2")
    #expect(visibility.core.separatorShortBadge(barSep.id) == "#2")
    #expect(
        LayoutBoardModel.humanSlotLabel(
            for: "status:com.barwise.app::barwise-sep-s1",
            separators: visibility.config.separators
        ) == "Work Divider (#1 · Hairline)"
    )
    #expect(BarwiseBarLayoutMetrics.entryWidth(for: .separator(barSep), config: visibility.config.barwiseBar) == 28.0)

    // 1. LayoutBoard separates top-bar separator slot from Barwise's own anchor chip.
    let board = LayoutBoardModel.build(
        discoveredApps: visibility.discoveredApps,
        systemControls: visibility.core.allSystemControls(),
        preferredPositions: visibility.preferredPositions,
        config: visibility.config,
        core: visibility.core
    )
    let barwiseChip = try #require(board.visible.first(where: { $0.id == "app:com.barwise.app" }))
    #expect(barwiseChip.positionKeys == ["status:com.barwise.app::Item-0"])
    let topSepChip = try #require(board.visible.first(where: { $0.id == "sep:s1" }))
    #expect(topSepChip.isSeparator)
    #expect(topSepChip.positionKeys == ["status:com.barwise.app::barwise-sep-s1"])

    // 2. Hidden tray includes the Barwise Bar separator and supports drag reordering into barwiseBarOrder.
    let hiddenIDsBefore = board.hidden.map(\.id)
    #expect(hiddenIDsBefore.contains("sep:s2"))
    let nextOrder = try #require(
        LayoutBoardModel.planHiddenBarChipReorder(
            draggedID: "sep:s2",
            ontoDestinationID: "app:com.example.alpha",
            hiddenItems: board.hidden,
            existingBarwiseBarOrder: visibility.config.barwiseBarOrder
        )
    )
    try visibility.updateBarwiseBarOrder(nextOrder)

    // 3. SecondaryBarCoordinator interleaves passive separators in custom order and computes width accurately.
    visibility.dispatch(.clickReveal(includeAlwaysHidden: false))
    secondaryBar.syncFromVisibility()
    #expect(secondaryBar.isPanelVisible)
    #expect(secondaryBar.entries.contains(where: { $0.orderID == "sep:s2" }))
    #expect(secondaryBar.entries.first?.orderID == "sep:s2")
    let expectedWidth = BarwiseBarLayoutMetrics.requiredContentWidth(
        entries: secondaryBar.entries,
        config: visibility.config.barwiseBar
    )
    #expect(expectedWidth > 100.0)

    // 4. Quick Keyboard Search never surfaces passive visual separators.
    search.open()
    search.updateQuery("separator")
    #expect(search.matches.isEmpty)
    search.updateQuery("")
    #expect(!search.matches.contains(where: { $0.id.hasPrefix("sep:") }))

    // 5. Removing separator cleans both separators list and barwiseBarOrder.
    try visibility.removeSeparator(id: "s2")
    #expect(!visibility.config.separators.contains(where: { $0.id == "s2" }))
    #expect(!visibility.config.barwiseBarOrder.contains("sep:s2"))
}
