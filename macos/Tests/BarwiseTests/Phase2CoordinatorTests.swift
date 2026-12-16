import BarwiseKit
import Foundation
import Testing

// MARK: - Phase 2 Host-Safe Mocks

private final class P2MockVisibilityBackend: VisibilityBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var trackedApps: [TrackedAppEntry]
    private var positions: [PositionEntry]
    private var systemControls: [SystemControlId: SystemControlBaseline]

    init(
        trackedApps: [TrackedAppEntry] = [],
        positions: [PositionEntry] = [],
        systemControls: [SystemControlId: SystemControlBaseline] = [:]
    ) {
        self.trackedApps = trackedApps
        self.positions = positions
        self.systemControls = systemControls
    }

    func isAppAllowed(_ id: String) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return trackedApps.first(where: { $0.key.canonicalID == id })?.isAllowed
    }

    func position(for key: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return positions.first(where: { $0.key == key })?.position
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
                positions[idx].position = patch.position
            } else {
                positions.append(patch)
            }
        }
    }

    func readSystemControlBaseline(_ control: SystemControlId) throws -> SystemControlBaseline {
        lock.lock()
        defer { lock.unlock() }
        return systemControls[control] ?? .controlCenterInt(value: 18)
    }

    func setSystemControl(_ control: SystemControlId, visible: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        systemControls[control] = .controlCenterInt(value: visible ? 18 : 8)
    }

    func restoreSystemControl(_ action: SystemControlRestoreAction) throws {
        lock.lock()
        defer { lock.unlock() }
        systemControls[action.control] = action.baseline
    }

    func resyncMenuBarAgent() throws {}
}

private final class P2MockAccessibilityClient: AccessibilityClient, @unchecked Sendable {
    private let lock = NSLock()
    var visibleItems: [AXMenuBarItemInfo] = []
    var liveItemsOverride: [AXMenuBarItemInfo]?
    var allItems: [AXMenuBarItemInfo] = []
    var directHitItem: AXMenuBarItemInfo?
    var hitTestHandler: (@Sendable (BarwisePoint) -> AXMenuBarItemInfo?)?
    var appMenuFrames: [BarwiseRect] = []
    var mirroredMenus: [String: [MirroredMenuEntry]] = [:]
    var layoutGeneration: UInt64 = 0
    var selectedMenuKeys: Set<String> = []
    private(set) var pressedMenuPaths: [(String, Int, [Int])] = []
    private(set) var sentHIDClicks: [BarwisePoint] = []
    private(set) var snapshotRefreshRequests: Int = 0
    private var onLayoutChangedCallback: (@Sendable () -> Void)?

    func isTrusted(prompt: Bool) -> Bool { true }

    func visibleExtraMenuBarItems() -> [AXMenuBarItemInfo] {
        lock.lock()
        defer { lock.unlock() }
        return visibleItems
    }

    func allExtraMenuBarItems() -> [AXMenuBarItemInfo] {
        lock.lock()
        defer { lock.unlock() }
        return allItems
    }

    func extraMenuBarItem(at point: BarwisePoint) -> AXMenuBarItemInfo? {
        lock.lock()
        let handler = hitTestHandler
        let fixed = directHitItem
        lock.unlock()
        if let handler {
            return handler(point)
        }
        return fixed
    }

    func menuBarLayoutGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return layoutGeneration
    }

    func liveExtraMenuBarItems(forBundleIDs bundleIDs: [String], preferredPID: Int32?) -> [AXMenuBarItemInfo] {
        lock.lock()
        let source = liveItemsOverride ?? visibleItems
        lock.unlock()
        let bundleSet = Set(bundleIDs)
        return source.filter { item in
            if let preferredPID, preferredPID > 0, item.pid == preferredPID {
                return true
            }
            return bundleSet.contains(item.bundleID)
        }
    }

    func isMenuBarItemSelected(bundleID: String, pid: Int32, itemIndex: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return selectedMenuKeys.contains("\(bundleID)::\(itemIndex)")
    }

    func scheduleSnapshotRefresh() {
        lock.lock()
        snapshotRefreshRequests += 1
        lock.unlock()
    }

    func frontmostAppMenuFrames() -> [BarwiseRect] {
        lock.lock()
        defer { lock.unlock() }
        return appMenuFrames
    }

    func readMirroredMenu(bundleID: String, pid: Int32, itemIndex: Int) -> [MirroredMenuEntry]? {
        lock.lock()
        defer { lock.unlock() }
        return mirroredMenus["\(bundleID)::\(itemIndex)"]
    }

    func pressMirroredMenuItem(bundleID: String, pid: Int32, itemIndex: Int, axPath: [Int]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        pressedMenuPaths.append((bundleID, itemIndex, axPath))
        return true
    }

    func sendHIDClick(at point: BarwisePoint) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        sentHIDClicks.append(point)
        return true
    }

    func startObservingMenuBarLayout(
        onLayoutChanged: @escaping @Sendable () -> Void,
        onMenuBarAgentRestarted: @escaping @Sendable () -> Void
    ) {
        lock.lock()
        onLayoutChangedCallback = onLayoutChanged
        lock.unlock()
    }

    func emitLayoutChanged() {
        lock.lock()
        let cb = onLayoutChangedCallback
        lock.unlock()
        cb?()
    }

    func stopObservingMenuBarLayout() {
        lock.lock()
        onLayoutChangedCallback = nil
        lock.unlock()
    }
}

private final class P2MockWindowList: WindowListProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var windows: [WindowSnapshot] = []

    func setWindows(_ newWindows: [WindowSnapshot]) {
        lock.lock()
        windows = newWindows
        lock.unlock()
    }

    func listWindows() -> [WindowSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return windows
    }
}

private final class P2MockScreens: ScreenProviding, @unchecked Sendable {
    var display = DisplayMenuBarGeometry(
        displayId: "main",
        screenBounds: BarwiseRect(x: 0, y: 0, width: 1512, height: 982),
        menuBarHeight: 30,
        notchRect: BarwiseRect(x: 656, y: 0, width: 200, height: 30),
        isFullscreenHidden: false
    )
    var anchorFrame: BarwiseRect? = BarwiseRect(x: 1320, y: 0, width: 28, height: 30)
    var mouseLocation = BarwisePoint(x: 500, y: 15)

    func activeDisplayGeometry() -> DisplayMenuBarGeometry { display }
    func displayGeometry(containing point: BarwisePoint) -> DisplayMenuBarGeometry { display }
    func anchorStatusItemFrame() -> BarwiseRect? { anchorFrame }
    func currentMouseLocation() -> BarwisePoint { mouseLocation }
}

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("barwise-p2-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func trackedEntry(_ bundleID: String, allowed: Bool = true) -> TrackedAppEntry {
    TrackedAppEntry(
        key: .bundle(bundleId: bundleID),
        isAllowed: allowed,
        location: nil,
        menuItemLocations: [.bundle(bundleId: bundleID)]
    )
}

@MainActor
private func yieldTasks(_ count: Int = 8) async {
    for _ in 0..<count {
        await Task.yield()
    }
}

// MARK: - Tests

@Test("SecondaryBar expands multi-item hidden apps, respects Option-click AlwaysHidden, and honors PointerLeave auto-hide")
@MainActor
func secondaryBarMultiItemExpansionAndAutoHide() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(trackedApps: [
        trackedEntry("com.barwise.fakeitems", allowed: true),
        trackedEntry("com.example.secret", allowed: true),
    ])
    let ax = P2MockAccessibilityClient()
    ax.allItems = [
        AXMenuBarItemInfo(bundleID: "com.barwise.fakeitems", pid: 400, title: "Static", itemIndex: 0, autosaveName: "FakeStatic", isVisibleOnBar: false),
        AXMenuBarItemInfo(bundleID: "com.barwise.fakeitems", pid: 400, title: "Dynamic", itemIndex: 1, autosaveName: "FakeDynamic", isVisibleOnBar: false),
        AXMenuBarItemInfo(bundleID: "com.barwise.fakeitems", pid: 400, title: "Popover", itemIndex: 2, autosaveName: "FakePopover", isVisibleOnBar: false),
        AXMenuBarItemInfo(bundleID: "com.barwise.fakeitems", pid: 400, title: "Window", itemIndex: 3, autosaveName: "FakeWindow", isVisibleOnBar: false),
        AXMenuBarItemInfo(bundleID: "com.example.secret", pid: 401, title: "Secret", itemIndex: 0, isVisibleOnBar: false),
    ]
    let screens = P2MockScreens()
    let clock = MockClock()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    try visibility.updateSection(target: .app(id: "com.barwise.fakeitems"), section: .hidden)
    try visibility.updateSection(target: .systemControl(control: .wifi), section: .hidden)
    try visibility.updateSection(target: .app(id: "com.example.secret"), section: .alwaysHidden)

    var barCfg = visibility.config.barwiseBar
    barCfg.autoHide = .pointerLeave
    barCfg.autoHideDelayMs = 400
    try visibility.updateBarwiseBarConfig(barCfg)

    let bar = SecondaryBarCoordinator(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        clock: clock
    )

    // Normal click reveal shows 4 FakeItems tiles + 1 Wi-Fi system tile (5 total), excluding AlwaysHidden.
    visibility.dispatch(.clickReveal(includeAlwaysHidden: false))
    bar.syncFromVisibility()
    #expect(bar.isPanelVisible)
    #expect(bar.items.count == 5)
    #expect(bar.items.filter { $0.bundleID == "com.barwise.fakeitems" }.count == 4)
    #expect(bar.items.first(where: { $0.bundleID == "com.barwise.fakeitems" })?.siblingCount == 4)
    let hasWifiTile = bar.items.contains { item in
        item.target == .systemControl(control: .wifi) && item.sfSymbolName == "wifi"
    }
    #expect(hasWifiTile)
    #expect(bar.panelFrame != nil)

    // Option-click reveal includes AlwaysHidden (6 total).
    visibility.dispatch(.clickReveal(includeAlwaysHidden: true))
    bar.syncFromVisibility()
    #expect(bar.items.count == 6)
    #expect(bar.items.contains(where: { $0.target == .app(id: "com.example.secret") }))

    // Pointer leave auto-hides cleanly after 400ms on MockClock.
    bar.handlePointerEnteredPanel()
    bar.handlePointerExitedPanel()
    await yieldTasks()
    clock.advance(by: .milliseconds(350))
    await yieldTasks()
    #expect(visibility.engineState.isRevealed)

    clock.advance(by: .milliseconds(100))
    await yieldTasks()
    #expect(!visibility.engineState.isRevealed)
}

@Test("ItemInvocationCoordinator mirrors AXMenu first and runs transient-reveal popover lifecycle on fallback")
@MainActor
func itemInvocationMirrorsMenuAndRunsTransientRevealFallback() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(trackedApps: [
        trackedEntry("com.barwise.fakeitems", allowed: true),
    ])
    let ax = P2MockAccessibilityClient()
    ax.mirroredMenus["com.barwise.fakeitems::0"] = [
        MirroredMenuEntry(title: "Trigger Static Action", axPath: [0]),
    ]
    let windows = P2MockWindowList()
    let screens = P2MockScreens()
    let clock = MockClock()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    try visibility.updateSection(target: .app(id: "com.barwise.fakeitems"), section: .hidden)
    #expect(backend.isAppAllowed("com.barwise.fakeitems") == false)

    let invocation = ItemInvocationCoordinator(
        visibility: visibility,
        accessibility: ax,
        windowList: windows,
        screens: screens,
        clock: clock
    )

    var presentedEntries: [MirroredMenuEntry] = []
    invocation.onPresentMirroredMenu = { _, entries, _ in
        presentedEntries = entries
    }

    // 1. Primary path: AX Menu Mirroring (zero top-bar flicker, isAllowed stays false!)
    visibility.dispatch(.clickReveal(includeAlwaysHidden: false))
    let staticItem = BarwiseBarItem(
        id: "app:com.barwise.fakeitems::0",
        target: .app(id: "com.barwise.fakeitems"),
        title: "FakeItems",
        itemLabel: "Static",
        subtitle: "com.barwise.fakeitems",
        section: .hidden,
        bundleID: "com.barwise.fakeitems",
        pid: 900,
        axItemIndex: 0
    )
    let res1 = invocation.invoke(item: staticItem, at: BarwisePoint(x: 1200, y: 60))
    #expect(res1 == .mirroredMenuPresented(entryCount: 1))
    #expect(presentedEntries.count == 1)
    #expect(backend.isAppAllowed("com.barwise.fakeitems") == false)

    // Selecting a mirrored entry sends AXPress and auto-conceals Barwise Bar.
    #expect(invocation.selectMirroredMenuItem(item: staticItem, axPath: [0]))
    #expect(ax.pressedMenuPaths.count == 1)
    #expect(!visibility.engineState.isRevealed)

    // 2. Fallback path: FakePopover (no AXMenu) -> transient reveal -> HID click -> popover watch -> re-hide
    visibility.dispatch(.clickReveal(includeAlwaysHidden: false))
    let popoverItem = BarwiseBarItem(
        id: "app:com.barwise.fakeitems::2",
        target: .app(id: "com.barwise.fakeitems"),
        title: "FakeItems",
        itemLabel: "Popover",
        subtitle: "com.barwise.fakeitems",
        section: .hidden,
        bundleID: "com.barwise.fakeitems",
        pid: 900,
        axItemIndex: 2
    )
    let res2 = invocation.invoke(item: popoverItem, at: BarwisePoint(x: 1240, y: 60))
    #expect(res2 == .transientRevealStarted(target: .app(id: "com.barwise.fakeitems")))
    #expect(!visibility.engineState.isRevealed) // auto-concealed before popover opens
    #expect(backend.isAppAllowed("com.barwise.fakeitems") == true) // transiently revealed!

    // Simulate MenuBarAgent drawing the revealed item frame after 50ms.
    ax.visibleItems = [
        AXMenuBarItemInfo(
            bundleID: "com.barwise.fakeitems",
            pid: 900,
            title: "Popover",
            itemIndex: 2,
            frame: BarwiseRect(x: 1260, y: 0, width: 24, height: 30),
            isVisibleOnBar: true
        )
    ]
    await yieldTasks()
    clock.advance(by: .milliseconds(50))
    await yieldTasks()

    // HID click dispatched at center (1272, 15).
    #expect(ax.sentHIDClicks.count == 1)
    #expect(ax.sentHIDClicks[0] == BarwisePoint(x: 1272, y: 15))

    // Simulate a tiny utility overlay (ignored by Rust geometry) + real popover window opening.
    windows.setWindows([
        WindowSnapshot(
            windowId: 1,
            ownerPid: 900,
            layer: 101,
            alpha: 0.01,
            bounds: BarwiseRect(x: 10, y: 10, width: 2, height: 2),
            isOnscreen: true
        ),
        WindowSnapshot(
            windowId: 2,
            ownerPid: 900,
            layer: 25,
            alpha: 1.0,
            bounds: BarwiseRect(x: 1150, y: 34, width: 240, height: 140),
            isOnscreen: true
        ),
    ])
    clock.advance(by: .milliseconds(100))
    await yieldTasks()
    // Popover is open -> stays transiently visible!
    #expect(backend.isAppAllowed("com.barwise.fakeitems") == true)

    // Popover closes (only invisible 1x1 utility overlay remains) -> auto re-hides cleanly!
    windows.setWindows([
        WindowSnapshot(
            windowId: 1,
            ownerPid: 900,
            layer: 101,
            alpha: 0.01,
            bounds: BarwiseRect(x: 10, y: 10, width: 1, height: 1),
            isOnscreen: true
        )
    ])
    clock.advance(by: .milliseconds(100))
    await yieldTasks()
    #expect(backend.isAppAllowed("com.barwise.fakeitems") == false)
    #expect(invocation.activeTransientTarget == nil)
}

@Test("HoverClickController stays OFF by default, honors exclusions, and enforces Rust hover/click latch")
@MainActor
func hoverClickEmptySpaceTriggersAndLatch() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend()
    let ax = P2MockAccessibilityClient()
    ax.appMenuFrames = [BarwiseRect(x: 0, y: 0, width: 400, height: 30)]
    ax.visibleItems = [
        AXMenuBarItemInfo(
            bundleID: "com.example.clock",
            pid: 100,
            frame: BarwiseRect(x: 1300, y: 0, width: 212, height: 30)
        )
    ]
    let screens = P2MockScreens()
    let clock = MockClock()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()

    let controller = HoverClickController(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        clock: clock
    )
    controller.rebuildBoundsCache()

    // Default: both toggles OFF -> clicking empty space (500, 15) does nothing.
    controller.handlePointerEvent(GlobalPointerEvent(kind: .leftMouseDown, location: BarwisePoint(x: 500, y: 15)))
    #expect(!visibility.engineState.isRevealed)

    // Enable click + hover empty space.
    try visibility.updateEmptySpaceTriggers(
        EmptySpaceTriggerConfig(clickEnabled: true, hoverEnabled: true, hoverDelayMs: 200)
    )

    // Over app menu (200, 15) or notch (750, 15) -> ignored.
    controller.handlePointerEvent(GlobalPointerEvent(kind: .leftMouseDown, location: BarwisePoint(x: 200, y: 15)))
    controller.handlePointerEvent(GlobalPointerEvent(kind: .leftMouseDown, location: BarwisePoint(x: 750, y: 15)))
    #expect(!visibility.engineState.isRevealed)

    // Over empty space (500, 15) -> click reveals & latches hoverAllowed = false.
    controller.handlePointerEvent(GlobalPointerEvent(kind: .leftMouseDown, location: BarwisePoint(x: 500, y: 15)))
    #expect(visibility.engineState.isRevealed)
    #expect(!visibility.engineState.hoverAllowed)

    // Conceal resets hoverAllowed = true; hover over empty space reveals after 200ms.
    visibility.dispatch(.conceal)
    #expect(visibility.engineState.hoverAllowed)

    controller.handlePointerEvent(GlobalPointerEvent(kind: .mouseMoved, location: BarwisePoint(x: 500, y: 15)))
    await yieldTasks()
    clock.advance(by: .milliseconds(150))
    await yieldTasks()
    #expect(!visibility.engineState.isRevealed)

    clock.advance(by: .milliseconds(60))
    await yieldTasks()
    #expect(visibility.engineState.isRevealed)
    #expect(visibility.engineState.revealSource == .hover)

    // Moving cursor out of menu bar band conceals hover reveal cleanly.
    controller.handlePointerEvent(GlobalPointerEvent(kind: .mouseMoved, location: BarwisePoint(x: 500, y: 120)))
    #expect(!visibility.engineState.isRevealed)
}

@Test("Empty menu bar click reveals Barwise Bar in Split Pills gap, skips same-click outside dismiss, and excludes anchor + hidden helpers")
@MainActor
func emptyMenuBarClickRevealsBarwiseBarWithoutSameClickDismissal() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    // Hidden outer app whose status item lives in a LoginItem helper (L-017 / M-004).
    let hiddenWithHelper = TrackedAppEntry(
        key: .bundle(bundleId: "com.example.outer"),
        isAllowed: false,
        location: nil,
        menuItemLocations: [.bundle(bundleId: "com.example.outer.Helper")]
    )
    let backend = P2MockVisibilityBackend(
        trackedApps: [
            hiddenWithHelper,
            trackedEntry("eu.exelban.Stats", allowed: true),
        ]
    )
    let ax = P2MockAccessibilityClient()
    // Simulate Split Pills menu bar: left app menus end at x=392; right visible items start at x=787.
    ax.appMenuFrames = [
        BarwiseRect(x: 10, y: 0, width: 382, height: 30),
    ]
    ax.visibleItems = [
        // Stale macOS 27 AX frame from hidden LoginItem helper sitting in the empty middle gap (x=620).
        AXMenuBarItemInfo(
            bundleID: "com.example.outer.Helper",
            pid: 510,
            frame: BarwiseRect(x: 610, y: 0, width: 32, height: 30)
        ),
        // Visible right-pill item (e.g. CPU 37%).
        AXMenuBarItemInfo(
            bundleID: "eu.exelban.Stats",
            pid: 520,
            frame: BarwiseRect(x: 787, y: 0, width: 48, height: 30)
        ),
    ]

    let screens = P2MockScreens()
    screens.display = DisplayMenuBarGeometry(
        displayId: "main",
        screenBounds: BarwiseRect(x: 0, y: 0, width: 1262, height: 900),
        menuBarHeight: 30,
        notchRect: nil,
        isFullscreenHidden: false
    )
    screens.anchorFrame = BarwiseRect(x: 1120, y: 0, width: 28, height: 30)
    let clock = MockClock()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    let secondaryBar = SecondaryBarCoordinator(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        clock: clock
    )
    let controller = HoverClickController(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        clock: clock
    )

    visibility.onStateDidChange = {
        controller.rebuildBoundsCache()
        secondaryBar.syncFromVisibility()
    }
    visibility.start()
    try visibility.updateSection(target: .app(id: "com.example.outer"), section: .hidden)
    try visibility.updateEmptySpaceTriggers(
        EmptySpaceTriggerConfig(clickEnabled: true, hoverEnabled: false, hoverDelayMs: 200)
    )

    // Helper matching AppDelegate.handleGlobalPointerEvent ordering.
    func dispatchLeftClick(at point: BarwisePoint, optionPressed: Bool = false) -> Bool {
        let event = GlobalPointerEvent(
            kind: .leftMouseDown,
            location: point,
            optionPressed: optionPressed
        )
        let handled = controller.handlePointerEvent(event)
        if !handled && secondaryBar.isPanelVisible {
            secondaryBar.handleOutsideClick()
        }
        return handled
    }

    // 1. Click in the Split Pills empty middle gap (including over the hidden helper's stale AX frame at x=620):
    //    must return handled=true and keep Barwise Bar OPEN (not immediately dismissed!).
    let opened = dispatchLeftClick(at: BarwisePoint(x: 620, y: 15))
    #expect(opened)
    #expect(controller.lastLeftClickHit == .emptySpace)
    #expect(visibility.engineState.isRevealed)
    #expect(secondaryBar.isPanelVisible)

    // 2. Option-click in empty pill-cap padding (x=398, right after Help): keeps bar open and enables Always Hidden.
    let switchedToAlwaysHidden = dispatchLeftClick(at: BarwisePoint(x: 398, y: 15), optionPressed: true)
    #expect(switchedToAlwaysHidden)
    #expect(visibility.engineState.isRevealed)
    #expect(visibility.engineState.includeAlwaysHidden)
    #expect(secondaryBar.isPanelVisible)

    // 3. Normal click at top pixel edge y=0 in empty gap toggles back to normal reveal (since includeAlwaysHidden differed),
    //    then another empty-space click toggles closed cleanly.
    #expect(dispatchLeftClick(at: BarwisePoint(x: 520, y: 0)))
    #expect(visibility.engineState.isRevealed)
    #expect(!visibility.engineState.includeAlwaysHidden)
    #expect(dispatchLeftClick(at: BarwisePoint(x: 520, y: 15)))
    #expect(!visibility.engineState.isRevealed)
    #expect(!secondaryBar.isPanelVisible)

    // 4. Clicking Barwise's own anchor icon (x=1134, y=15) MUST NOT be treated as empty space
    //    (prevents double-toggle with NSStatusItem's statusItemClicked).
    let clickedAnchor = controller.handlePointerEvent(
        GlobalPointerEvent(kind: .leftMouseDown, location: BarwisePoint(x: 1134, y: 15))
    )
    #expect(!clickedAnchor)
    #expect(controller.lastLeftClickHit == .overStatusItem)
    #expect(!visibility.engineState.isRevealed)

    // 5. Clicking empty space opens bar, and clicking below the menu bar dismisses it via outside-click.
    #expect(dispatchLeftClick(at: BarwisePoint(x: 780, y: 15)))
    #expect(secondaryBar.isPanelVisible)
    #expect(!dispatchLeftClick(at: BarwisePoint(x: 500, y: 300)))
    #expect(!secondaryBar.isPanelVisible)
}

@Test("Empty menu bar space right-click and Control+click always open Barwise menu while honoring all exclusions")
@MainActor
func emptyMenuBarRightClickAndControlClickContextMenu() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend()
    let ax = P2MockAccessibilityClient()
    ax.appMenuFrames = [BarwiseRect(x: 0, y: 0, width: 380, height: 30)]
    ax.visibleItems = [
        AXMenuBarItemInfo(
            bundleID: "com.apple.accessibility.AXVisualSupportAgent",
            pid: 900,
            frame: BarwiseRect(x: 1180, y: 0, width: 42, height: 30)
        ),
        AXMenuBarItemInfo(
            bundleID: "com.example.clock",
            pid: 100,
            frame: BarwiseRect(x: 1300, y: 0, width: 212, height: 30)
        ),
    ]
    let screens = P2MockScreens()
    screens.anchorFrame = BarwiseRect(x: 1120, y: 0, width: 28, height: 30)
    let clock = MockClock()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    #expect(visibility.config.emptySpaceTriggers.clickEnabled == false)
    #expect(visibility.config.emptySpaceTriggers.hoverEnabled == false)

    let controller = HoverClickController(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        clock: clock
    )
    var requests: [EmptySpaceContextMenuRequest] = []
    controller.onRequestContextMenu = { requests.append($0) }
    controller.rebuildBoundsCache()

    // 1. Always ON: right-click on empty menu bar space captures down and emits context menu on rightMouseUp
    //    so mouse-up never cancels NSMenu tracking.
    let handledRightDown = controller.handlePointerEvent(
        GlobalPointerEvent(kind: .rightMouseDown, location: BarwisePoint(x: 520, y: 15))
    )
    #expect(handledRightDown)
    #expect(controller.lastContextMenuHit == .emptySpace)
    #expect(requests.isEmpty)
    let handledRightUp = controller.handlePointerEvent(
        GlobalPointerEvent(kind: .rightMouseUp, location: BarwisePoint(x: 520, y: 15))
    )
    #expect(handledRightUp)
    #expect(requests.count == 1)
    #expect(requests[0].displayID == "main")
    #expect(requests[0].menuAnchorPoint == BarwisePoint(x: 520, y: 32))
    #expect(!visibility.engineState.isRevealed)

    // 2. Always ON: Control+left-click on empty space also triggers context menu on leftMouseUp
    //    (even when clickEnabled is ON).
    try visibility.updateEmptySpaceTriggers(
        EmptySpaceTriggerConfig(clickEnabled: true, hoverEnabled: false, hoverDelayMs: 200)
    )
    let handledCtrlDown = controller.handlePointerEvent(
        GlobalPointerEvent(kind: .leftMouseDown, location: BarwisePoint(x: 560, y: 12), controlPressed: true)
    )
    #expect(handledCtrlDown)
    #expect(requests.count == 1)
    let handledCtrlUp = controller.handlePointerEvent(
        GlobalPointerEvent(kind: .leftMouseUp, location: BarwisePoint(x: 560, y: 12), controlPressed: true)
    )
    #expect(handledCtrlUp)
    #expect(requests.count == 2)
    #expect(requests[1].menuAnchorPoint == BarwisePoint(x: 560, y: 32))
    #expect(!visibility.engineState.isRevealed)

    // 3. Exclusions: app menu, notch, Barwise anchor, AXVisualSupportAgent pill, clock, outside menu bar.
    let excludedPoints: [(BarwisePoint, EmptySpaceHitResult)] = [
        (BarwisePoint(x: 150, y: 15), .overAppMenu),
        (BarwisePoint(x: 750, y: 15), .overNotch),
        (BarwisePoint(x: 1134, y: 15), .overStatusItem),
        (BarwisePoint(x: 1200, y: 15), .overStatusItem),
        (BarwisePoint(x: 1350, y: 15), .overStatusItem),
        (BarwisePoint(x: 520, y: 80), .outsideMenuBar),
    ]
    for (pt, expectedHit) in excludedPoints {
        let handled = controller.handlePointerEvent(GlobalPointerEvent(kind: .rightMouseDown, location: pt))
        #expect(!handled)
        #expect(controller.lastContextMenuHit == expectedHit)
    }
    #expect(requests.count == 2)

    // 4. Suppressed while paused or in Presentation Mode, and resumes cleanly afterwards.
    visibility.dispatch(.setPaused(paused: true))
    #expect(!controller.handlePointerEvent(
        GlobalPointerEvent(kind: .rightMouseDown, location: BarwisePoint(x: 520, y: 15))
    ))
    visibility.dispatch(.setPaused(paused: false))

    visibility.dispatch(.setManualPresentation(enabled: true))
    #expect(!controller.handlePointerEvent(
        GlobalPointerEvent(kind: .leftMouseDown, location: BarwisePoint(x: 520, y: 15), controlPressed: true)
    ))
    visibility.dispatch(.setManualPresentation(enabled: false))
    #expect(requests.count == 2)
    #expect(!visibility.engineState.isRevealed)
}

@Test("DragDropCoordinator supports ⌘-drag-in with 50ms settle and custom drag-out midpoint reorder")
@MainActor
func dragDropTwoWayInAndOut() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(
        trackedApps: [
            trackedEntry("com.barwise.fakeitems", allowed: true),
            trackedEntry("com.example.left", allowed: true),
        ],
        positions: [
            PositionEntry(key: "module:Clock", position: 0.0),
            PositionEntry(key: "status:com.example.left::Item-0", position: 100.0),
            PositionEntry(key: "status:com.barwise.fakeitems::FakeStatic", position: 200.0),
        ]
    )
    let ax = P2MockAccessibilityClient()
    ax.visibleItems = [
        AXMenuBarItemInfo(
            bundleID: "com.barwise.fakeitems",
            pid: 400,
            title: "Static",
            itemIndex: 0,
            autosaveName: "FakeStatic",
            frame: BarwiseRect(x: 1200, y: 0, width: 24, height: 30)
        ),
        AXMenuBarItemInfo(
            bundleID: "com.barwise.fakeitems",
            pid: 400,
            title: "Dynamic",
            itemIndex: 1,
            autosaveName: "FakeDynamic",
            frame: BarwiseRect(x: 1230, y: 0, width: 24, height: 30)
        ),
        AXMenuBarItemInfo(
            bundleID: "com.example.left",
            pid: 401,
            itemIndex: 0,
            autosaveName: "Item-0",
            frame: BarwiseRect(x: 1320, y: 0, width: 24, height: 30)
        ),
    ]
    let windows = P2MockWindowList()
    let screens = P2MockScreens()
    let clock = MockClock()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()

    let drag = DragDropCoordinator(
        visibility: visibility,
        accessibility: ax,
        windowList: windows,
        screens: screens,
        clock: clock
    )
    drag.rebuildVisibleItemCache()
    drag.hiddenPillFrame = BarwiseRect(x: 1180, y: 40, width: 120, height: 40)
    drag.alwaysHiddenPillFrame = BarwiseRect(x: 1310, y: 40, width: 140, height: 40)

    // 1. ⌘-Drag-In onto Always Hidden pill
    drag.handleGlobalEvent(
        GlobalPointerEvent(kind: .leftMouseDown, location: BarwisePoint(x: 1210, y: 15), commandPressed: true)
    )
    #expect(drag.dragInSession?.badgeText == "Fakeitems · 2 icons")

    drag.handleGlobalEvent(
        GlobalPointerEvent(kind: .leftMouseDragged, location: BarwisePoint(x: 1350, y: 55), commandPressed: true)
    )
    #expect(drag.dragInSession?.hoveredDropSection == .alwaysHidden)

    drag.handleGlobalEvent(
        GlobalPointerEvent(kind: .leftMouseUp, location: BarwisePoint(x: 1350, y: 55), commandPressed: true)
    )
    // Must wait 50ms settle before flipping isAllowed (L-009)!
    #expect(visibility.effectiveSection(for: .app(id: "com.barwise.fakeitems")) == .visible)
    await yieldTasks()
    clock.advance(by: .milliseconds(55))
    await yieldTasks()
    #expect(visibility.effectiveSection(for: .app(id: "com.barwise.fakeitems")) == .alwaysHidden)
    #expect(backend.isAppAllowed("com.barwise.fakeitems") == false)

    // 2. Custom Drag-Out back onto the top menu bar (between com.example.left and module:Clock)
    ax.visibleItems = [
        AXMenuBarItemInfo(
            bundleID: "com.example.left",
            pid: 401,
            itemIndex: 0,
            autosaveName: "Item-0",
            frame: BarwiseRect(x: 1320, y: 0, width: 24, height: 30)
        ),
        AXMenuBarItemInfo(
            bundleID: "module:Clock",
            pid: 1,
            itemIndex: 0,
            frame: BarwiseRect(x: 1420, y: 0, width: 80, height: 30)
        ),
    ]
    drag.rebuildVisibleItemCache()

    let hiddenTile = BarwiseBarItem(
        id: "app:com.barwise.fakeitems::0",
        target: .app(id: "com.barwise.fakeitems"),
        title: "FakeItems",
        itemLabel: "Static",
        subtitle: "com.barwise.fakeitems",
        section: .alwaysHidden,
        bundleID: "com.barwise.fakeitems",
        pid: 400,
        axItemIndex: 0,
        siblingCount: 2,
        positionKey: "status:com.barwise.fakeitems::FakeStatic"
    )
    drag.beginDragOut(item: hiddenTile, at: BarwisePoint(x: 1200, y: 70))
    drag.updateDragOut(to: BarwisePoint(x: 1380, y: 15))
    #expect(drag.dragOutSession?.insertionSlot != nil)

    let dropped = drag.finishDragOut(at: BarwisePoint(x: 1380, y: 15))
    #expect(dropped)
    #expect(visibility.effectiveSection(for: .app(id: "com.barwise.fakeitems")) == .visible)
    #expect(backend.isAppAllowed("com.barwise.fakeitems") == true)
}

@Test("SearchCoordinator ranks Hidden first on empty query, fuzzy-matches via nucleo-matcher, and supports ⌘1/⌘2/⌘3 section shortcuts")
@MainActor
func searchCoordinatorFuzzyRankingAndShortcuts() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(trackedApps: [
        trackedEntry("com.barwise.fakeitems", allowed: true),
        trackedEntry("com.example.visibleapp", allowed: true),
    ])
    let ax = P2MockAccessibilityClient()
    ax.allItems = [
        AXMenuBarItemInfo(bundleID: "com.barwise.fakeitems", pid: 400, title: "Static Menu", itemIndex: 0, isVisibleOnBar: false),
        AXMenuBarItemInfo(bundleID: "com.example.visibleapp", pid: 401, title: "Alpha Visible", itemIndex: 0, isVisibleOnBar: true),
    ]
    ax.mirroredMenus["com.barwise.fakeitems::0"] = [
        MirroredMenuEntry(title: "Ping", axPath: [0]),
    ]
    let windows = P2MockWindowList()
    let screens = P2MockScreens()
    let clock = MockClock()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    try visibility.updateSection(target: .app(id: "com.barwise.fakeitems"), section: .hidden)

    let invocation = ItemInvocationCoordinator(
        visibility: visibility,
        accessibility: ax,
        windowList: windows,
        screens: screens,
        clock: clock
    )
    let search = SearchCoordinator(
        visibility: visibility,
        accessibility: ax,
        invocation: invocation
    )

    search.open()
    #expect(search.isVisible)
    // Empty query puts Hidden items first!
    #expect(search.matches.first?.section == .hidden)
    #expect(search.matches.first?.target == .app(id: "com.barwise.fakeitems"))

    // Fuzzy search for "wireless" finds Wi-Fi system control via keyword.
    search.updateQuery("wireless")
    #expect(search.matches.first?.target == .systemControl(control: .wifi))

    // ⌘2 moves selected Wi-Fi to Hidden immediately.
    #expect(search.moveSelected(to: .hidden))
    #expect(visibility.effectiveSection(for: .systemControl(control: .wifi)) == .hidden)

    // Fuzzy search for "Static" matches FakeItems and Return invokes + dismisses palette.
    search.updateQuery("Static")
    #expect(search.matches.first?.target == .app(id: "com.barwise.fakeitems"))
    let result = search.invokeSelected(at: BarwisePoint(x: 700, y: 200))
    #expect(result == .mirroredMenuPresented(entryCount: 1))
    #expect(!search.isVisible)
}

@Test("BarwiseItemCatalog derives crisp labels from position keys and keeps Barwise Bar single-row")
@MainActor
func barwiseItemCatalogStatsLabelsAndSingleRowSizing() throws {
    #expect(BarwiseBarItem.labelFromPositionKey("status:eu.exelban.Stats::CPU_mini") == "CPU")
    #expect(BarwiseBarItem.labelFromPositionKey("status:eu.exelban.Stats::GPU_mini") == "GPU")
    #expect(BarwiseBarItem.labelFromPositionKey("status:eu.exelban.Stats::RAM_mini") == "RAM")
    #expect(BarwiseBarItem.labelFromPositionKey("status:eu.exelban.Stats::Disk_mini") == "Disk")
    #expect(BarwiseBarItem.labelFromPositionKey("status:eu.exelban.Stats::Network_speed") == "Net")
    #expect(BarwiseBarItem.labelFromPositionKey("status:com.barwise.fakeitems::FakeStatic") == "Static")
    #expect(BarwiseBarItem.labelFromPositionKey("status:com.example.app::Item-0") == nil)

    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let backend = P2MockVisibilityBackend()
    let ax = P2MockAccessibilityClient()
    let screens = P2MockScreens()
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: MockClock(),
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    let bar = SecondaryBarCoordinator(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        clock: MockClock()
    )

    let sizeFor4 = bar.estimatedPanelSize(itemCount: 4)
    let sizeFor12 = bar.estimatedPanelSize(itemCount: 12)
    // Single-row height remains identical regardless of item count, while width grows horizontally.
    #expect(sizeFor4.height == sizeFor12.height)
    #expect(sizeFor12.width > sizeFor4.width)
    #expect(sizeFor12.width <= screens.display.screenBounds.width - 32.0)

    // Updating horizontal/vertical padding updates panel width and height by exact 2× delta.
    var tighter = visibility.config.barwiseBar
    tighter.horizontalPaddingPt = 4
    tighter.verticalPaddingPt = 2
    try visibility.updateBarwiseBarConfig(tighter)
    let tighterSize = bar.estimatedPanelSize(itemCount: 4)
    #expect(tighterSize.width == sizeFor4.width - 16.0)
    #expect(tighterSize.height == sizeFor4.height - 8.0)

    var wider = visibility.config.barwiseBar
    wider.horizontalPaddingPt = 24
    wider.verticalPaddingPt = 16
    try visibility.updateBarwiseBarConfig(wider)
    let widerSize = bar.estimatedPanelSize(itemCount: 4)
    #expect(widerSize.width == sizeFor4.width + 24.0)
    #expect(widerSize.height == sizeFor4.height + 20.0)
}

@Test("⌘-drag resolves Spotlight and Control Center Wi-Fi while protecting Clock, and in-bar drag reorders Barwise Bar")
@MainActor
func dragDropSystemControlsAndInBarReorder() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(
        trackedApps: [
            trackedEntry("com.example.alpha", allowed: true),
            trackedEntry("com.example.beta", allowed: true),
        ],
        systemControls: [
            .spotlight: .spotlightHidden(value: false),
            .wifi: .controlCenterInt(value: 18),
        ]
    )
    let ax = P2MockAccessibilityClient()
    ax.allItems = [
        AXMenuBarItemInfo(bundleID: "com.example.alpha", pid: 501, title: "Alpha", itemIndex: 0),
        AXMenuBarItemInfo(bundleID: "com.example.beta", pid: 502, title: "Beta", itemIndex: 0),
    ]
    let windows = P2MockWindowList()
    let screens = P2MockScreens()
    let clock = MockClock()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()

    let bar = SecondaryBarCoordinator(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        clock: clock
    )
    let drag = DragDropCoordinator(
        visibility: visibility,
        accessibility: ax,
        windowList: windows,
        screens: screens,
        clock: clock
    )
    drag.hiddenPillFrame = BarwiseRect(x: 1180, y: 40, width: 120, height: 40)
    drag.barwiseBarFrameProvider = { bar.panelFrame }
    drag.barwiseBarItemsProvider = { bar.items }

    // 1. ⌘-drag Spotlight via live AX hit-test -> hides .systemControl(.spotlight)
    ax.directHitItem = AXMenuBarItemInfo(
        bundleID: "com.apple.Spotlight",
        pid: 200,
        title: nil,
        accessibilityDescription: "Spotlight",
        frame: BarwiseRect(x: 1360, y: 0, width: 24, height: 30)
    )
    drag.handleGlobalEvent(
        GlobalPointerEvent(kind: .leftMouseDown, location: BarwisePoint(x: 1370, y: 15), commandPressed: true)
    )
    #expect(drag.dragInSession?.target == .systemControl(control: .spotlight))
    #expect(drag.dragInSession?.title == "Spotlight")

    drag.handleGlobalEvent(
        GlobalPointerEvent(kind: .leftMouseUp, location: BarwisePoint(x: 1220, y: 55), commandPressed: true)
    )
    await yieldTasks()
    clock.advance(by: .milliseconds(55))
    await yieldTasks()
    #expect(visibility.effectiveSection(for: .systemControl(control: .spotlight)) == .hidden)

    // 2. ⌘-drag Clock (Control Center protected anchor) -> must NOT open drop session
    ax.directHitItem = AXMenuBarItemInfo(
        bundleID: "com.apple.controlcenter",
        pid: 201,
        accessibilityDescription: "Clock",
        frame: BarwiseRect(x: 1440, y: 0, width: 70, height: 30)
    )
    drag.handleGlobalEvent(
        GlobalPointerEvent(kind: .leftMouseDown, location: BarwisePoint(x: 1470, y: 15), commandPressed: true)
    )
    #expect(drag.dragInSession == nil)

    // 3. In-bar horizontal drag reorders items inside Barwise Bar and persists custom order
    try visibility.updateSection(target: .app(id: "com.example.alpha"), section: .hidden)
    try visibility.updateSection(target: .app(id: "com.example.beta"), section: .hidden)
    visibility.dispatch(.clickReveal(includeAlwaysHidden: false))
    bar.syncFromVisibility()
    #expect(bar.items.count == 3) // Alpha, Beta, Spotlight
    let firstItem = bar.items[0]
    let lastItem = bar.items[2]
    let frame = try #require(bar.panelFrame)

    drag.beginDragOut(item: lastItem, at: BarwisePoint(x: frame.x + frame.width - 80, y: frame.y + 20))
    drag.updateDragOut(to: BarwisePoint(x: frame.x + 14, y: frame.y + 20))
    #expect(drag.dragOutSession?.inBarTargetIndex == 0)

    let reordered = drag.finishDragOut(at: BarwisePoint(x: frame.x + 14, y: frame.y + 20))
    #expect(reordered)
    bar.syncFromVisibility()
    #expect(bar.items.first?.id == lastItem.id)
    #expect(bar.items[1].id == firstItem.id)
}

@Test("Transient reveal refuses stale L-017 coordinate occupied by neighbor (Stats) and clicks verified Rectangle frame on first try")
@MainActor
func transientRevealRefusesStaleFrameOccupiedByNeighborAndClicksVerifiedTarget() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(trackedApps: [
        trackedEntry("com.knollsoft.Rectangle", allowed: true),
        trackedEntry("eu.exelban.Stats", allowed: true),
    ])
    let ax = P2MockAccessibilityClient()
    // Pre-hide stale L-017 frame: Rectangle still reports x=1120 even while hidden,
    // and Stats is now physically drawn at x=1120!
    let staleRectFrame = BarwiseRect(x: 1120, y: 3, width: 24, height: 24)
    let statsLiveItem = AXMenuBarItemInfo(
        bundleID: "eu.exelban.Stats",
        pid: 3730,
        title: "CPU",
        itemIndex: 0,
        frame: BarwiseRect(x: 1110, y: 3, width: 48, height: 24),
        isVisibleOnBar: true
    )
    ax.visibleItems = [
        AXMenuBarItemInfo(
            bundleID: "com.knollsoft.Rectangle",
            pid: 1182,
            title: "Rectangle",
            itemIndex: 0,
            frame: staleRectFrame,
            isVisibleOnBar: true
        ),
        statsLiveItem,
    ]
    ax.liveItemsOverride = ax.visibleItems
    ax.hitTestHandler = { point in
        // Initially Stats owns x=1110..1158
        if point.x >= 1110 && point.x <= 1158 {
            return statsLiveItem
        }
        return nil
    }

    let windows = P2MockWindowList()
    let screens = P2MockScreens()
    let clock = MockClock()
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    try visibility.updateSection(target: .app(id: "com.knollsoft.Rectangle"), section: .hidden)
    #expect(backend.isAppAllowed("com.knollsoft.Rectangle") == false)

    let invocation = ItemInvocationCoordinator(
        visibility: visibility,
        accessibility: ax,
        windowList: windows,
        screens: screens,
        clock: clock
    )

    let rectangleItem = BarwiseBarItem(
        id: "app:com.knollsoft.Rectangle::0",
        target: .app(id: "com.knollsoft.Rectangle"),
        title: "Rectangle",
        subtitle: "com.knollsoft.Rectangle",
        section: .hidden,
        bundleID: "com.knollsoft.Rectangle",
        pid: 1182,
        axItemIndex: 0
    )

    let res = invocation.invoke(item: rectangleItem, at: BarwisePoint(x: 1200, y: 60))
    #expect(res == .transientRevealStarted(target: .app(id: "com.knollsoft.Rectangle")))
    #expect(backend.isAppAllowed("com.knollsoft.Rectangle") == true)

    // At t=50ms and t=90ms, MenuBarAgent has not finished relocating Rectangle yet -> Stats still owns 1132.
    // Barwise MUST refuse to click Stats!
    await yieldTasks()
    clock.advance(by: .milliseconds(50))
    await yieldTasks()
    #expect(ax.sentHIDClicks.isEmpty)

    clock.advance(by: .milliseconds(40))
    await yieldTasks()
    #expect(ax.sentHIDClicks.isEmpty)

    // Now MenuBarAgent finishes laying out Rectangle at its REAL position x=1040, and hit-test confirms Rectangle!
    let freshRectangleItem = AXMenuBarItemInfo(
        bundleID: "com.knollsoft.Rectangle",
        pid: 1182,
        title: "Rectangle",
        itemIndex: 0,
        frame: BarwiseRect(x: 1040, y: 3, width: 24, height: 24),
        isVisibleOnBar: true
    )
    ax.layoutGeneration += 1
    ax.liveItemsOverride = [freshRectangleItem, statsLiveItem]
    ax.hitTestHandler = { point in
        if point.x >= 1040 && point.x <= 1064 {
            return freshRectangleItem
        }
        return statsLiveItem
    }

    clock.advance(by: .milliseconds(40))
    await yieldTasks()

    // Click lands strictly on Rectangle's verified center (1052, 15) — never Stats!
    #expect(ax.sentHIDClicks == [BarwisePoint(x: 1052, y: 15)])
    #expect(ax.snapshotRefreshRequests >= 1)

    // Simulate Rectangle's NSMenu staying selected via AX signal, then closing -> re-hides cleanly.
    ax.selectedMenuKeys.insert("com.knollsoft.Rectangle::0")
    clock.advance(by: .milliseconds(100))
    await yieldTasks()
    #expect(backend.isAppAllowed("com.knollsoft.Rectangle") == true)

    ax.selectedMenuKeys.removeAll()
    clock.advance(by: .milliseconds(100))
    await yieldTasks()
    #expect(backend.isAppAllowed("com.knollsoft.Rectangle") == false)
}

@Test("Transient reveal aborts safely with zero HID clicks if coordinate remains owned by another app")
@MainActor
func transientRevealAbortsSafelyWithoutBlindClickWhenOccupiedByOtherApp() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(trackedApps: [
        trackedEntry("com.knollsoft.Rectangle", allowed: true),
        trackedEntry("eu.exelban.Stats", allowed: true),
    ])
    let ax = P2MockAccessibilityClient()
    let staleRect = AXMenuBarItemInfo(
        bundleID: "com.knollsoft.Rectangle",
        pid: 1182,
        title: "Rectangle",
        itemIndex: 0,
        frame: BarwiseRect(x: 1120, y: 3, width: 24, height: 24),
        isVisibleOnBar: true
    )
    let statsItem = AXMenuBarItemInfo(
        bundleID: "eu.exelban.Stats",
        pid: 3730,
        title: "Stats",
        itemIndex: 0,
        frame: BarwiseRect(x: 1110, y: 3, width: 48, height: 24),
        isVisibleOnBar: true
    )
    ax.visibleItems = [staleRect, statsItem]
    ax.liveItemsOverride = [staleRect, statsItem]
    ax.directHitItem = statsItem // Always occupied by Stats!

    let clock = MockClock()
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    try visibility.updateSection(target: .app(id: "com.knollsoft.Rectangle"), section: .hidden)

    let invocation = ItemInvocationCoordinator(
        visibility: visibility,
        accessibility: ax,
        windowList: P2MockWindowList(),
        screens: P2MockScreens(),
        clock: clock
    )

    let rectangleItem = BarwiseBarItem(
        id: "app:com.knollsoft.Rectangle::0",
        target: .app(id: "com.knollsoft.Rectangle"),
        title: "Rectangle",
        subtitle: "com.knollsoft.Rectangle",
        section: .hidden,
        bundleID: "com.knollsoft.Rectangle",
        pid: 1182,
        axItemIndex: 0
    )

    _ = invocation.invoke(item: rectangleItem, at: BarwisePoint(x: 1200, y: 60))
    await yieldTasks()
    for _ in 0..<30 {
        clock.advance(by: .milliseconds(50))
        await yieldTasks()
    }

    // Must never fire a blind click onto Stats, and must restore Rectangle to hidden cleanly.
    #expect(ax.sentHIDClicks.isEmpty)
    #expect(backend.isAppAllowed("com.knollsoft.Rectangle") == false)
    #expect(invocation.lastInvocationError?.contains("eu.exelban.Stats") == true)
}

@Test("Transient reveal matches Control Center system controls by semantic identity rather than index 0")
@MainActor
func transientRevealMatchesSystemControlBySemanticIdentity() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(
        trackedApps: [],
        systemControls: [.wifi: .controlCenterInt(value: 18)]
    )
    let ax = P2MockAccessibilityClient()
    let clockItem = AXMenuBarItemInfo(
        bundleID: "com.apple.controlcenter",
        pid: 500,
        title: nil,
        itemIndex: 0,
        autosaveName: "Clock",
        accessibilityDescription: "Clock",
        frame: BarwiseRect(x: 1420, y: 0, width: 70, height: 30),
        isVisibleOnBar: true
    )
    let wifiItem = AXMenuBarItemInfo(
        bundleID: "com.apple.controlcenter",
        pid: 500,
        title: nil,
        itemIndex: 2,
        autosaveName: "WiFi",
        accessibilityDescription: "Wi-Fi",
        frame: BarwiseRect(x: 1300, y: 0, width: 26, height: 30),
        isVisibleOnBar: true
    )
    ax.visibleItems = [clockItem]
    ax.liveItemsOverride = [clockItem, wifiItem]
    ax.hitTestHandler = { point in
        if point.x >= 1300 && point.x <= 1326 {
            return wifiItem
        }
        return clockItem
    }

    let clock = MockClock()
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    try visibility.updateSection(target: .systemControl(control: .wifi), section: .hidden)

    let invocation = ItemInvocationCoordinator(
        visibility: visibility,
        accessibility: ax,
        windowList: P2MockWindowList(),
        screens: P2MockScreens(),
        clock: clock
    )

    let barWifi = BarwiseBarItem(
        id: "sys:Wifi",
        target: .systemControl(control: .wifi),
        title: "Wi-Fi",
        subtitle: "System Control",
        section: .hidden,
        sfSymbolName: "wifi",
        bundleID: "com.apple.controlcenter",
        pid: nil,
        axItemIndex: 0,
        positionKey: "module:WiFi"
    )

    _ = invocation.invoke(item: barWifi, at: BarwisePoint(x: 1200, y: 60))
    await yieldTasks()
    clock.advance(by: .milliseconds(50))
    await yieldTasks()

    // Must click Wi-Fi (1313, 15), NOT Clock (index 0 at 1455, 15)!
    #expect(ax.sentHIDClicks == [BarwisePoint(x: 1313, y: 15)])
}

@Test("AX menu mirroring succeeds when item.pid is nil and HoverClickController suppresses empty-space clicks during transient reveal")
@MainActor
func mirroringWithNilPIDAndHoverClickSuppressedDuringTransientReveal() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(trackedApps: [
        trackedEntry("com.knollsoft.Rectangle", allowed: true),
        trackedEntry("com.example.popover", allowed: true),
    ])
    let ax = P2MockAccessibilityClient()
    ax.mirroredMenus["com.knollsoft.Rectangle::0"] = [
        MirroredMenuEntry(title: "Left Half", keyEquivalent: "a", axPath: [0]),
    ]

    let screens = P2MockScreens()
    let clock = MockClock()
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    try visibility.updateEmptySpaceTriggers(
        EmptySpaceTriggerConfig(clickEnabled: true, hoverEnabled: true, hoverDelayMs: 200)
    )
    try visibility.updateSection(target: .app(id: "com.knollsoft.Rectangle"), section: .hidden)
    try visibility.updateSection(target: .app(id: "com.example.popover"), section: .hidden)

    let invocation = ItemInvocationCoordinator(
        visibility: visibility,
        accessibility: ax,
        windowList: P2MockWindowList(),
        screens: screens,
        clock: clock
    )
    let hoverClick = HoverClickController(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        clock: clock
    )

    // 1. Even with pid == nil, AX menu mirroring attempts live resolution and presents without revealing.
    let rectFallback = BarwiseBarItem(
        id: "app:com.knollsoft.Rectangle::fallback",
        target: .app(id: "com.knollsoft.Rectangle"),
        title: "Rectangle",
        subtitle: "com.knollsoft.Rectangle",
        section: .hidden,
        bundleID: "com.knollsoft.Rectangle",
        pid: nil,
        axItemIndex: 0
    )
    let res = invocation.invoke(item: rectFallback, at: BarwisePoint(x: 1200, y: 60))
    #expect(res == .mirroredMenuPresented(entryCount: 1))
    #expect(backend.isAppAllowed("com.knollsoft.Rectangle") == false)

    // 2. While transient reveal is active for a popover app, passive hover is suppressed so moving the
    //    cursor never interrupts an open popover, while a deliberate click cancels the lingering reveal
    //    instead of deadlocking Barwise.
    let popItem = BarwiseBarItem(
        id: "app:com.example.popover::0",
        target: .app(id: "com.example.popover"),
        title: "Popover",
        subtitle: "com.example.popover",
        section: .hidden,
        bundleID: "com.example.popover",
        pid: 444,
        axItemIndex: 0
    )
    hoverClick.onCancelActiveTransientReveal = { invocation.cancelActiveTransientReveal() }
    _ = invocation.invoke(item: popItem, at: BarwisePoint(x: 1200, y: 60))
    #expect(visibility.transientRevealTarget == .app(id: "com.example.popover"))

    let hoverHandled = hoverClick.handlePointerEvent(
        GlobalPointerEvent(kind: .mouseMoved, location: BarwisePoint(x: 500, y: 15))
    )
    #expect(!hoverHandled)
    #expect(!visibility.engineState.isRevealed)
    #expect(visibility.transientRevealTarget == .app(id: "com.example.popover"))

    let clickHandled = hoverClick.handlePointerEvent(
        GlobalPointerEvent(kind: .leftMouseDown, location: BarwisePoint(x: 500, y: 15))
    )
    #expect(clickHandled)
    #expect(visibility.transientRevealTarget == nil)
    #expect(visibility.engineState.isRevealed)

    invocation.cancelActiveTransientReveal()
}

@Test("Transient reveal temporarily places hidden icon to the left of all visible items and restores original slot on close")
@MainActor
func transientRevealTemporarilyPlacesIconOnLeftAndRestoresOriginalPosition() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    // Rectangle's saved slot (330.0) sits right between Stats RAM (300.0) and Stats GPU (360.0),
    // with Stats CPU leftmost at 410.0.
    let backend = P2MockVisibilityBackend(
        trackedApps: [
            trackedEntry("com.knollsoft.Rectangle", allowed: true),
            trackedEntry("eu.exelban.Stats", allowed: true),
        ],
        positions: [
            PositionEntry(key: "module:Clock", position: 0.0),
            PositionEntry(key: "status:eu.exelban.Stats::RAM_mini", position: 300.0),
            PositionEntry(key: "status:com.knollsoft.Rectangle::Item-0", position: 330.0),
            PositionEntry(key: "status:eu.exelban.Stats::GPU_mini", position: 360.0),
            PositionEntry(key: "status:eu.exelban.Stats::CPU_mini", position: 410.0),
        ]
    )
    let ax = P2MockAccessibilityClient()
    let statsCPU = AXMenuBarItemInfo(
        bundleID: "eu.exelban.Stats",
        pid: 3730,
        title: "CPU",
        itemIndex: 0,
        frame: BarwiseRect(x: 1050, y: 0, width: 42, height: 30),
        isVisibleOnBar: true
    )
    let rectLeftEdge = AXMenuBarItemInfo(
        bundleID: "com.knollsoft.Rectangle",
        pid: 1182,
        title: "Rectangle",
        itemIndex: 0,
        frame: BarwiseRect(x: 1018, y: 0, width: 24, height: 30),
        isVisibleOnBar: true
    )
    ax.visibleItems = [statsCPU]
    ax.liveItemsOverride = [rectLeftEdge, statsCPU]
    ax.hitTestHandler = { point in
        if point.x >= 1018 && point.x <= 1042 {
            return rectLeftEdge
        }
        return statsCPU
    }

    let screens = P2MockScreens()
    let clock = MockClock()
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    try visibility.updateSection(target: .app(id: "com.knollsoft.Rectangle"), section: .hidden)

    let invocation = ItemInvocationCoordinator(
        visibility: visibility,
        accessibility: ax,
        windowList: P2MockWindowList(),
        screens: screens,
        clock: clock
    )

    let rectangleItem = BarwiseBarItem(
        id: "app:com.knollsoft.Rectangle::0",
        target: .app(id: "com.knollsoft.Rectangle"),
        title: "Rectangle",
        subtitle: "com.knollsoft.Rectangle",
        section: .hidden,
        bundleID: "com.knollsoft.Rectangle",
        pid: 1182,
        axItemIndex: 0,
        positionKey: "status:com.knollsoft.Rectangle::Item-0"
    )

    // 1. Trigger transient reveal: ample space between notch (maxX=856) and Stats CPU (x=1050) -> shifted left of 410.0!
    let res = invocation.invoke(item: rectangleItem, at: BarwisePoint(x: 1200, y: 60))
    #expect(res == .transientRevealStarted(target: .app(id: "com.knollsoft.Rectangle")))
    #expect(visibility.hasActiveTransientPositionOverride)
    #expect(backend.position(for: "status:com.knollsoft.Rectangle::Item-0") == 450.0) // 410.0 + 40.0 (left of Stats CPU!)
    #expect(backend.position(for: "status:eu.exelban.Stats::CPU_mini") == 410.0) // Stats untouched

    // 2. Click lands cleanly at Rectangle's left-edge frame, then menu opens and closes -> original 330.0 is restored!
    await yieldTasks()
    clock.advance(by: .milliseconds(50))
    await yieldTasks()
    #expect(ax.sentHIDClicks == [BarwisePoint(x: 1030, y: 15)])

    ax.selectedMenuKeys.insert("com.knollsoft.Rectangle::0")
    clock.advance(by: .milliseconds(100))
    await yieldTasks()
    #expect(backend.position(for: "status:com.knollsoft.Rectangle::Item-0") == 450.0)

    ax.selectedMenuKeys.removeAll()
    clock.advance(by: .milliseconds(100))
    await yieldTasks()
    #expect(backend.isAppAllowed("com.knollsoft.Rectangle") == false)
    #expect(!visibility.hasActiveTransientPositionOverride)
    #expect(backend.position(for: "status:com.knollsoft.Rectangle::Item-0") == 330.0)

    // 3. Notch overflow guard: if visible icons already crowd right up to the notch (x=870 vs notch maxX=856),
    //    Barwise skips the left shift so the revealed icon is not pushed behind the notch.
    ax.visibleItems = [
        AXMenuBarItemInfo(
            bundleID: "eu.exelban.Stats",
            pid: 3730,
            title: "CPU",
            itemIndex: 0,
            frame: BarwiseRect(x: 870, y: 0, width: 42, height: 30),
            isVisibleOnBar: true
        )
    ]
    _ = invocation.invoke(item: rectangleItem, at: BarwisePoint(x: 1200, y: 60))
    #expect(!visibility.hasActiveTransientPositionOverride)
    #expect(backend.position(for: "status:com.knollsoft.Rectangle::Item-0") == 330.0)
    invocation.cancelActiveTransientReveal()
}

@Test("Transient reveal ignores pre-existing layer-0 background windows (Windscribe) and deliberate empty-space clicks cancel lingering reveals")
@MainActor
func transientRevealIgnoresPreExistingBackgroundWindowAndNeverDeadlocksHoverClick() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(
        trackedApps: [trackedEntry("com.windscribe.client", allowed: true)],
        positions: [PositionEntry(key: "status:com.windscribe.client::Item-0", position: 420.0)]
    )
    let ax = P2MockAccessibilityClient()
    let windscribeFrame = BarwiseRect(x: 902, y: 4, width: 24, height: 24)
    let windscribeItemInfo = AXMenuBarItemInfo(
        bundleID: "com.windscribe.client",
        pid: 3028,
        title: "Windscribe",
        itemIndex: 0,
        frame: windscribeFrame,
        isVisibleOnBar: true
    )
    ax.visibleItems = [windscribeItemInfo]
    ax.liveItemsOverride = [windscribeItemInfo]
    ax.hitTestHandler = { _ in windscribeItemInfo }

    let windows = P2MockWindowList()
    // Pre-existing Windscribe permanent layer=0 window at (0, 34, 350x240) present BEFORE the click!
    windows.setWindows([
        WindowSnapshot(
            windowId: 777,
            ownerPid: 3028,
            layer: 0,
            alpha: 1.0,
            bounds: BarwiseRect(x: 0, y: 34, width: 350, height: 240),
            isOnscreen: true
        )
    ])

    let screens = P2MockScreens()
    let clock = MockClock()
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    try visibility.updateSection(target: .app(id: "com.windscribe.client"), section: .hidden)
    var triggers = visibility.config.emptySpaceTriggers
    triggers.clickEnabled = true
    try visibility.updateEmptySpaceTriggers(triggers)

    let invocation = ItemInvocationCoordinator(
        visibility: visibility,
        accessibility: ax,
        windowList: windows,
        screens: screens,
        clock: clock
    )
    let hover = HoverClickController(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        clock: clock
    )
    hover.onCancelActiveTransientReveal = { invocation.cancelActiveTransientReveal() }

    let windscribeItem = BarwiseBarItem(
        id: "app:com.windscribe.client::0",
        target: .app(id: "com.windscribe.client"),
        title: "Windscribe",
        subtitle: "com.windscribe.client",
        section: .hidden,
        bundleID: "com.windscribe.client",
        pid: 3028,
        axItemIndex: 0,
        positionKey: "status:com.windscribe.client::Item-0"
    )

    // 1. Invoke Windscribe: permanent pre-existing (0,34,350x240) window must NOT keep reveal stuck for 120s!
    _ = invocation.invoke(item: windscribeItem, at: BarwisePoint(x: 1100, y: 60))
    await yieldTasks()
    clock.advance(by: .milliseconds(50))
    await yieldTasks()
    #expect(ax.sentHIDClicks.count == 1)

    // Advance 2000ms (no-window safety timeout) -> Windscribe re-hides cleanly instead of hanging for 120s!
    for _ in 0..<20 {
        clock.advance(by: .milliseconds(100))
        await yieldTasks()
    }
    #expect(visibility.transientRevealTarget == nil)
    #expect(backend.isAppAllowed("com.windscribe.client") == false)

    // 2. If a transient reveal IS active and the user clicks empty menu bar space, HoverClickController
    //    must cancel the active transient reveal and open Barwise instead of deadlocking.
    _ = invocation.invoke(item: windscribeItem, at: BarwisePoint(x: 1100, y: 60))
    #expect(visibility.transientRevealTarget == .app(id: "com.windscribe.client"))

    let handled = hover.handlePointerEvent(
        GlobalPointerEvent(kind: .leftMouseDown, location: BarwisePoint(x: 1000, y: 12))
    )
    #expect(handled)
    #expect(visibility.transientRevealTarget == nil)
    #expect(visibility.engineState.isRevealed)
}

@Test("Deferred initial reconcile suppresses premature AXLayoutChanged hides and supports startup capture batches")
@MainActor
func deferredInitialReconcileAndStartupCaptureBatches() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(trackedApps: [
        trackedEntry("com.apphousekitchen.aldente-pro", allowed: true),
        trackedEntry("com.windscribe.client", allowed: true),
    ])
    let ax = P2MockAccessibilityClient()
    let clock = MockClock()
    let configPath = dir.appendingPathComponent("layout.json").path
    let journalPath = dir.appendingPathComponent("journal.json").path

    // Seed saved hidden rules first.
    let setupVis = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: configPath,
        journalPath: journalPath
    )
    setupVis.start()
    try setupVis.updateSection(target: .app(id: "com.apphousekitchen.aldente-pro"), section: .hidden)
    try setupVis.updateSection(target: .app(id: "com.windscribe.client"), section: .hidden)
    setupVis.handleCleanQuit()
    #expect(backend.isAppAllowed("com.apphousekitchen.aldente-pro") == true)
    #expect(backend.isAppAllowed("com.windscribe.client") == true)

    // Relaunch with deferInitialReconcile = true: premature AXLayoutChanged must NOT hide items early.
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: configPath,
        journalPath: journalPath
    )
    visibility.start(deferInitialReconcile: true)
    ax.emitLayoutChanged()
    clock.advance(by: .milliseconds(300))
    await yieldTasks()
    #expect(visibility.isInitialReconcileDeferred)
    #expect(backend.isAppAllowed("com.apphousekitchen.aldente-pro") == true)
    #expect(backend.isAppAllowed("com.windscribe.client") == true)

    // Completing deferred reconcile hides both apps.
    visibility.completeDeferredInitialReconcile()
    #expect(!visibility.isInitialReconcileDeferred)
    #expect(backend.isAppAllowed("com.apphousekitchen.aldente-pro") == false)
    #expect(backend.isAppAllowed("com.windscribe.client") == false)

    // Pass 2 startup batch temporarily reveals only Windscribe, then restores both hidden.
    visibility.setStartupCaptureRevealTargets([.app(id: "com.windscribe.client")])
    #expect(backend.isAppAllowed("com.windscribe.client") == true)
    #expect(backend.isAppAllowed("com.apphousekitchen.aldente-pro") == false)

    visibility.setStartupCaptureRevealTargets([])
    #expect(backend.isAppAllowed("com.windscribe.client") == false)
    #expect(backend.isAppAllowed("com.apphousekitchen.aldente-pro") == false)
}

@Test("SecondaryBarCoordinator immediately omits quit apps from Barwise Bar while preserving saved Hidden rules")
@MainActor
func secondaryBarOmitsNonRunningAppsImmediately() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(trackedApps: [
        trackedEntry("com.wireguard.macos", allowed: true),
        trackedEntry("com.if.Amphetamine", allowed: true),
    ])
    let ax = P2MockAccessibilityClient()
    // Simulate stale AX cache still containing WireGuard right after the user quits it.
    ax.allItems = [
        AXMenuBarItemInfo(bundleID: "com.wireguard.macos", pid: 4001, title: "WireGuard", itemIndex: 0),
        AXMenuBarItemInfo(bundleID: "com.if.Amphetamine", pid: 4002, title: "Amphetamine", itemIndex: 0),
    ]
    let screens = P2MockScreens()
    let clock = MockClock()
    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    try visibility.updateSection(target: .app(id: "com.wireguard.macos"), section: .hidden)
    try visibility.updateSection(target: .app(id: "com.if.Amphetamine"), section: .hidden)

    var runningBundles: Set<String> = ["com.wireguard.macos", "com.if.Amphetamine"]
    let bar = SecondaryBarCoordinator(
        visibility: visibility,
        accessibility: ax,
        screens: screens,
        clock: clock
    )
    bar.runningBundleIDsProvider = { runningBundles }

    visibility.dispatch(.clickReveal(includeAlwaysHidden: false))
    bar.syncFromVisibility()
    #expect(bar.items.map(\.bundleID).sorted { ($0 ?? "") < ($1 ?? "") } == ["com.if.Amphetamine", "com.wireguard.macos"])

    // User quits WireGuard -> disappears immediately from Barwise Bar even while AX cache is still stale!
    runningBundles.remove("com.wireguard.macos")
    bar.syncFromVisibility()
    #expect(bar.items.map(\.bundleID) == ["com.if.Amphetamine"])
    // Saved Hidden rule stays intact so relaunching WireGuard restores it cleanly.
    #expect(visibility.effectiveSection(for: .app(id: "com.wireguard.macos")) == .hidden)
}

@Test("Captured narrow icon never inherits phantom liveText width in BarwiseBarLayoutMetrics")
func capturedNarrowIconDoesNotInheritLiveTextWidth() {
    let core = CoreBridge()
    var cfg = core.defaultLayoutConfig().barwiseBar
    cfg.iconSizePt = 26
    cfg.showLabels = false

    let vizItem = BarwiseBarItem(
        id: "app:com.alienator88.Viz::0",
        target: .app(id: "com.alienator88.Viz"),
        title: "Viz",
        subtitle: "com.alienator88.Viz",
        section: .hidden,
        bundleID: "com.alienator88.Viz",
        liveText: "Show"
    )
    // Captured width 26pt (<= iconSizePt 26pt) must stay 26pt, NOT fall through to liveText width!
    let widthWithCapture = BarwiseBarLayoutMetrics.contentWidth(
        for: vizItem,
        config: cfg,
        capturedContentWidthPt: 26.0
    )
    #expect(widthWithCapture == 26.0)
}

@Test("ItemInvocationCoordinator fires post-action refresh hooks after mirrored menu actions and before transient re-hide")
@MainActor
func invocationFiresLiveVisualRefreshHooks() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let backend = P2MockVisibilityBackend(
        trackedApps: [
            trackedEntry("com.if.Amphetamine", allowed: true),
            trackedEntry("com.apphousekitchen.aldente-pro", allowed: true),
        ],
        positions: [
            PositionEntry(key: "status:com.if.Amphetamine::Item-0", position: 300.0),
            PositionEntry(key: "status:com.apphousekitchen.aldente-pro::Item-0", position: 360.0),
        ]
    )
    let ax = P2MockAccessibilityClient()
    let aldenteInfo = AXMenuBarItemInfo(
        bundleID: "com.apphousekitchen.aldente-pro",
        pid: 3160,
        title: "AlDente",
        itemIndex: 0,
        frame: BarwiseRect(x: 903, y: 4, width: 55, height: 24),
        isVisibleOnBar: true
    )
    ax.visibleItems = [aldenteInfo]
    ax.liveItemsOverride = [aldenteInfo]
    ax.hitTestHandler = { _ in aldenteInfo }
    let windows = P2MockWindowList()
    let screens = P2MockScreens()
    let clock = MockClock()

    let visibility = VisibilityCoordinator(
        backend: backend,
        accessibility: ax,
        clock: clock,
        configPath: dir.appendingPathComponent("layout.json").path,
        journalPath: dir.appendingPathComponent("journal.json").path
    )
    visibility.start()
    try visibility.updateSection(target: .app(id: "com.if.Amphetamine"), section: .hidden)
    try visibility.updateSection(target: .app(id: "com.apphousekitchen.aldente-pro"), section: .hidden)

    let invocation = ItemInvocationCoordinator(
        visibility: visibility,
        accessibility: ax,
        windowList: windows,
        screens: screens,
        clock: clock
    )

    var mirroredRefreshed: [String] = []
    var rehideCapturedWhileStillAllowed: [Bool] = []
    invocation.onAfterMirroredMenuAction = { item in
        mirroredRefreshed.append(item.bundleID ?? "")
    }
    invocation.onBeforeTransientRehide = { _, _ in
        rehideCapturedWhileStillAllowed.append(backend.isAppAllowed("com.apphousekitchen.aldente-pro") == true)
    }

    // 1. Mirrored menu action triggers onAfterMirroredMenuAction
    let ampItem = BarwiseBarItem(
        id: "app:com.if.Amphetamine::0",
        target: .app(id: "com.if.Amphetamine"),
        title: "Amphetamine",
        subtitle: "com.if.Amphetamine",
        section: .hidden,
        bundleID: "com.if.Amphetamine",
        pid: 555,
        axItemIndex: 0
    )
    let ok = invocation.selectMirroredMenuItem(item: ampItem, axPath: [0])
    #expect(ok)
    #expect(mirroredRefreshed == ["com.if.Amphetamine"])

    // 2. Transient reveal popover close triggers onBeforeTransientRehide strictly BEFORE re-hiding
    let aldenteItem = BarwiseBarItem(
        id: "app:com.apphousekitchen.aldente-pro::0",
        target: .app(id: "com.apphousekitchen.aldente-pro"),
        title: "AlDente",
        subtitle: "com.apphousekitchen.aldente-pro",
        section: .hidden,
        bundleID: "com.apphousekitchen.aldente-pro",
        pid: 3160,
        axItemIndex: 0,
        positionKey: "status:com.apphousekitchen.aldente-pro::Item-0"
    )
    _ = invocation.invoke(item: aldenteItem, at: BarwisePoint(x: 1000, y: 60))
    await yieldTasks()
    clock.advance(by: .milliseconds(50))
    await yieldTasks()
    ax.selectedMenuKeys.insert("com.apphousekitchen.aldente-pro::0")
    clock.advance(by: .milliseconds(100))
    await yieldTasks()
    ax.selectedMenuKeys.removeAll()
    clock.advance(by: .milliseconds(100))
    await yieldTasks()
    clock.advance(by: .milliseconds(120))
    await yieldTasks()

    #expect(rehideCapturedWhileStillAllowed == [true])
    #expect(backend.isAppAllowed("com.apphousekitchen.aldente-pro") == false)
}
