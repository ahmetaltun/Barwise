import BarwiseKit
import Foundation
import Testing

// MARK: - Phase 3 Host-Safe Mocks

private final class P3MockVisibilityBackend: VisibilityBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var trackedApps: [TrackedAppEntry]

    init(trackedApps: [TrackedAppEntry] = []) {
        self.trackedApps = trackedApps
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

    func readPreferredPositions() throws -> [PositionEntry] { [] }
    func applyPreferredPositionPatches(_ patches: [PositionEntry]) throws {}
    func readSystemControlBaseline(_ control: SystemControlId) throws -> SystemControlBaseline {
        .controlCenterInt(value: 18)
    }
    func setSystemControl(_ control: SystemControlId, visible: Bool) throws {}
    func restoreSystemControl(_ action: SystemControlRestoreAction) throws {}
    func resyncMenuBarAgent() throws {}
}

private final class P3MockAccessibilityClient: AccessibilityClient, @unchecked Sendable {
    private let lock = NSLock()
    var appMenuFrames: [BarwiseRect] = []
    var visibleItems: [AXMenuBarItemInfo] = []

    func isTrusted(prompt: Bool) -> Bool { true }
    func visibleExtraMenuBarItems() -> [AXMenuBarItemInfo] {
        lock.lock()
        defer { lock.unlock() }
        return visibleItems
    }
    func frontmostAppMenuFrames() -> [BarwiseRect] {
        lock.lock()
        defer { lock.unlock() }
        return appMenuFrames
    }
    func startObservingMenuBarLayout(
        onLayoutChanged: @escaping @Sendable () -> Void,
        onMenuBarAgentRestarted: @escaping @Sendable () -> Void
    ) {}
    func stopObservingMenuBarLayout() {}
}

private final class P3MockScreenProvider: ScreenProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var displays: [DisplayMenuBarGeometry]
    private var anchor: BarwiseRect?

    init(displays: [DisplayMenuBarGeometry], anchor: BarwiseRect? = nil) {
        self.displays = displays
        self.anchor = anchor
    }

    func setDisplays(_ updated: [DisplayMenuBarGeometry]) {
        lock.lock()
        displays = updated
        lock.unlock()
    }

    func activeDisplayGeometry() -> DisplayMenuBarGeometry {
        lock.lock()
        defer { lock.unlock() }
        return displays.first ?? DisplayMenuBarGeometry(
            displayId: "main",
            screenBounds: BarwiseRect(x: 0, y: 0, width: 1512, height: 982),
            menuBarHeight: 30,
            notchRect: nil,
            isFullscreenHidden: false
        )
    }

    func displayGeometry(containing point: BarwisePoint) -> DisplayMenuBarGeometry {
        activeDisplayGeometry()
    }

    func allDisplayGeometries() -> [DisplayMenuBarGeometry] {
        lock.lock()
        defer { lock.unlock() }
        return displays
    }

    func anchorStatusItemFrame() -> BarwiseRect? {
        lock.lock()
        defer { lock.unlock() }
        return anchor
    }

    func currentMouseLocation() -> BarwisePoint {
        BarwisePoint(x: 400, y: 200)
    }
}

private final class P3MockAppearanceObserver: AppearanceObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var darkMode: Bool
    private var reduceTransparency: Bool
    private var appearanceCallback: (@Sendable () -> Void)?
    private var screenCallback: (@Sendable () -> Void)?

    init(darkMode: Bool = false, reduceTransparency: Bool = false) {
        self.darkMode = darkMode
        self.reduceTransparency = reduceTransparency
    }

    func setDarkMode(_ value: Bool) {
        lock.lock()
        darkMode = value
        let cb = appearanceCallback
        lock.unlock()
        cb?()
    }

    func setReduceTransparency(_ value: Bool) {
        lock.lock()
        reduceTransparency = value
        let cb = appearanceCallback
        lock.unlock()
        cb?()
    }

    func emitScreensOrSpacesChanged() {
        lock.lock()
        let cb = screenCallback
        lock.unlock()
        cb?()
    }

    func isDarkMode() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return darkMode
    }

    func isReduceTransparencyEnabled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return reduceTransparency
    }

    func startObserving(
        onAppearanceChanged: @escaping @Sendable () -> Void,
        onScreensOrSpacesChanged: @escaping @Sendable () -> Void
    ) {
        lock.lock()
        appearanceCallback = onAppearanceChanged
        screenCallback = onScreensOrSpacesChanged
        lock.unlock()
    }

    func stopObserving() {
        lock.lock()
        appearanceCallback = nil
        screenCallback = nil
        lock.unlock()
    }
}

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("barwise-p3-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func mainNotchedDisplay(fullscreenHidden: Bool = false) -> DisplayMenuBarGeometry {
    DisplayMenuBarGeometry(
        displayId: "main",
        screenBounds: BarwiseRect(x: 0, y: 0, width: 1512, height: 982),
        menuBarHeight: 30,
        notchRect: BarwiseRect(x: 656, y: 0, width: 200, height: 30),
        isFullscreenHidden: fullscreenHidden
    )
}

private func externalDisplay(fullscreenHidden: Bool = false) -> DisplayMenuBarGeometry {
    DisplayMenuBarGeometry(
        displayId: "display-2",
        screenBounds: BarwiseRect(x: 1512, y: 0, width: 1920, height: 1080),
        menuBarHeight: 30,
        notchRect: nil,
        isFullscreenHidden: fullscreenHidden
    )
}

// MARK: - Phase 3 Tests

@Suite("Phase 3 — OverlayCoordinator, Presets, Split Pills & .barwise.json")
@MainActor
struct Phase3OverlayAndConfigTests {

    @Test("Fresh launch starts with menu bar styling Off and native Liquid Glass Barwise Bar")
    func freshLaunchDefaultsOff() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let backend = P3MockVisibilityBackend()
        let ax = P3MockAccessibilityClient()
        let screens = P3MockScreenProvider(displays: [mainNotchedDisplay()])
        let appearanceObs = P3MockAppearanceObserver(darkMode: false)

        let visibility = VisibilityCoordinator(
            backend: backend,
            accessibility: ax,
            clock: MockClock(),
            configPath: dir.appendingPathComponent("layout-state.json").path,
            journalPath: dir.appendingPathComponent("recovery-journal.json").path
        )
        let overlay = OverlayCoordinator(
            visibility: visibility,
            accessibility: ax,
            screens: screens,
            appearanceObserver: appearanceObs,
            appearancePath: dir.appendingPathComponent("appearance-state.json").path
        )

        visibility.start()
        overlay.start()

        #expect(overlay.builtinPresets.count == 6)
        #expect(overlay.config.menuBarStylingEnabled == false)
        #expect(overlay.renderPlans.count == 1)
        #expect(overlay.renderPlans[0].isVisible == false)
        #expect(overlay.resolvedBarwiseBarStyle.useNativeLiquidGlass == true)
    }

    @Test("Multi-display overlays react to full-screen auto-hide, display disconnect, Pause, and Presentation")
    func multiDisplayFullscreenPauseAndPresentation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let backend = P3MockVisibilityBackend()
        let ax = P3MockAccessibilityClient()
        let screens = P3MockScreenProvider(displays: [mainNotchedDisplay(), externalDisplay()])
        let appearanceObs = P3MockAppearanceObserver(darkMode: true)

        let visibility = VisibilityCoordinator(
            backend: backend,
            accessibility: ax,
            clock: MockClock(),
            configPath: dir.appendingPathComponent("layout-state.json").path,
            journalPath: dir.appendingPathComponent("recovery-journal.json").path
        )
        let overlay = OverlayCoordinator(
            visibility: visibility,
            accessibility: ax,
            screens: screens,
            appearanceObserver: appearanceObs,
            appearancePath: dir.appendingPathComponent("appearance-state.json").path
        )
        visibility.onStateDidChange = { [weak overlay] in overlay?.recompute() }

        visibility.start()
        overlay.start()

        try overlay.selectTheme(id: "builtin-notch-stealth-black")
        #expect(overlay.renderPlans.count == 2)
        #expect(overlay.renderPlans.allSatisfy { $0.isVisible })

        // External display enters full-screen -> only external display hides its overlay (C8)
        screens.setDisplays([mainNotchedDisplay(), externalDisplay(fullscreenHidden: true)])
        overlay.recompute()
        #expect(overlay.renderPlans[0].isVisible == true)
        #expect(overlay.renderPlans[1].isVisible == false)

        // Presentation Mode keeps the active menu bar theme visible (Decision 3)
        visibility.dispatch(.setManualPresentation(enabled: true))
        #expect(overlay.renderPlans[0].isVisible == true)

        // Pause Barwise hides ALL overlays immediately (Decision 3)
        visibility.dispatch(.setPaused(paused: true))
        #expect(overlay.renderPlans.allSatisfy { !$0.isVisible })

        // Resume restores overlays; disconnecting external display drops its plan cleanly
        screens.setDisplays([mainNotchedDisplay()])
        visibility.dispatch(.setPaused(paused: false))
        #expect(overlay.renderPlans.count == 1)
        #expect(overlay.renderPlans[0].isVisible == true)
    }

    @Test("Light/Dark switching updates active menu bar style, WCAG rating, and Barwise Bar theme")
    func lightDarkModeAndBarwiseBarModes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let backend = P3MockVisibilityBackend()
        let ax = P3MockAccessibilityClient()
        let screens = P3MockScreenProvider(displays: [mainNotchedDisplay()])
        let appearanceObs = P3MockAppearanceObserver(darkMode: false)

        let visibility = VisibilityCoordinator(
            backend: backend,
            accessibility: ax,
            clock: MockClock(),
            configPath: dir.appendingPathComponent("layout-state.json").path,
            journalPath: dir.appendingPathComponent("recovery-journal.json").path
        )
        let overlay = OverlayCoordinator(
            visibility: visibility,
            accessibility: ax,
            screens: screens,
            appearanceObserver: appearanceObs,
            appearancePath: dir.appendingPathComponent("appearance-state.json").path
        )

        visibility.start()
        overlay.start()

        try overlay.selectTheme(id: "builtin-soft-gradient")
        let lightStyle = overlay.activeMenuBarStyle
        #expect(overlay.isDarkMode == false)
        #expect(overlay.resolvedBarwiseBarStyle.useNativeLiquidGlass == false)
        #expect(overlay.resolvedBarwiseBarStyle.style.fill == lightStyle.fill)

        // Switch to Dark Mode
        appearanceObs.setDarkMode(true)
        overlay.handleSystemAppearanceChanged()
        let darkStyle = overlay.activeMenuBarStyle
        #expect(overlay.isDarkMode == true)
        #expect(darkStyle != lightStyle)
        #expect(overlay.resolvedBarwiseBarStyle.style.fill == darkStyle.fill)

        // Switch Barwise Bar to Custom Theme (C5) — decoupled from menu bar styling Off
        var customBar = overlay.config.customBarwiseBarTheme
        customBar.dark.fill = .solidColor(color: RgbaColor(r: 0.05, g: 0.10, b: 0.20, a: 0.95))
        try overlay.updateBarwiseBarTheme(mode: .custom, customTheme: customBar)
        try overlay.setStylingEnabled(false)

        #expect(overlay.renderPlans[0].isVisible == false)
        #expect(overlay.resolvedBarwiseBarStyle.useNativeLiquidGlass == false)
        #expect(overlay.resolvedBarwiseBarStyle.style.fill == customBar.dark.fill)
    }

    @Test("Split Pills filters out hidden apps' stale AX frames (L-017) and hugs visible items")
    func splitPillsFiltersHiddenAppsAndHugsVisibleContent() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let backend = P3MockVisibilityBackend(trackedApps: [
            TrackedAppEntry(
                key: .bundle(bundleId: "com.example.hidden"),
                isAllowed: false,
                location: nil,
                menuItemLocations: []
            ),
            TrackedAppEntry(
                key: .bundle(bundleId: "com.example.visible"),
                isAllowed: true,
                location: nil,
                menuItemLocations: []
            ),
        ])
        let ax = P3MockAccessibilityClient()
        ax.appMenuFrames = [
            BarwiseRect(x: 8, y: 0, width: 250, height: 30)
        ]
        // Hidden app has a stale far-left AX frame (900) that MUST be ignored (L-017);
        // visible app starts at 1280.
        ax.visibleItems = [
            AXMenuBarItemInfo(
                bundleID: "com.example.hidden",
                pid: 100,
                frame: BarwiseRect(x: 900, y: 0, width: 28, height: 30),
                isVisibleOnBar: true
            ),
            AXMenuBarItemInfo(
                bundleID: "com.example.visible",
                pid: 101,
                frame: BarwiseRect(x: 1280, y: 0, width: 28, height: 30),
                isVisibleOnBar: true
            ),
        ]

        let screens = P3MockScreenProvider(displays: [mainNotchedDisplay()])
        let appearanceObs = P3MockAppearanceObserver(darkMode: true)

        let visibility = VisibilityCoordinator(
            backend: backend,
            accessibility: ax,
            clock: MockClock(),
            configPath: dir.appendingPathComponent("layout-state.json").path,
            journalPath: dir.appendingPathComponent("recovery-journal.json").path
        )
        let overlay = OverlayCoordinator(
            visibility: visibility,
            accessibility: ax,
            screens: screens,
            appearanceObserver: appearanceObs,
            appearancePath: dir.appendingPathComponent("appearance-state.json").path
        )

        visibility.start()
        try visibility.updateSection(target: .app(id: "com.example.hidden"), section: .hidden)
        overlay.start()
        try overlay.selectTheme(id: "builtin-split-pills")

        let plan = try #require(overlay.renderPlans.first)
        #expect(plan.isVisible == true)
        #expect(plan.layout.usedContentBounds == true)
        #expect(plan.layout.rects.count == 2)
        // Right pill must start near 1280 - 10 = 1270, NOT near 900 (the hidden app's stale frame!)
        #expect(plan.layout.rects[1].x > 1200)
        #expect(plan.layout.rects[0].x + plan.layout.rects[0].width < 656)
    }

    @Test("Export and Import .barwise.json supports Full Config, Themes Only, and rejects bad schemas")
    func exportAndImportBarwiseJsonRoundTrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let backend = P3MockVisibilityBackend()
        let ax = P3MockAccessibilityClient()
        let screens = P3MockScreenProvider(displays: [mainNotchedDisplay()])
        let appearanceObs = P3MockAppearanceObserver(darkMode: true)

        let visibility = VisibilityCoordinator(
            backend: backend,
            accessibility: ax,
            clock: MockClock(),
            configPath: dir.appendingPathComponent("layout-state.json").path,
            journalPath: dir.appendingPathComponent("recovery-journal.json").path
        )
        let overlay = OverlayCoordinator(
            visibility: visibility,
            accessibility: ax,
            screens: screens,
            appearanceObserver: appearanceObs,
            appearancePath: dir.appendingPathComponent("appearance-state.json").path,
            wallClockUnixMs: { 1_765_000_000_000 }
        )

        visibility.start()
        overlay.start()

        try visibility.updateSection(target: .app(id: "com.uninstalled.tool"), section: .alwaysHidden)
        try overlay.selectTheme(id: "builtin-frosted")
        try overlay.saveCurrentAsCustomTheme(id: "custom-studio", name: "Studio Frost")

        let exportedJSON = try overlay.exportBundleJSON()

        // Create a fresh target coordinator with its own local rule
        let dir2 = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir2) }
        let vis2 = VisibilityCoordinator(
            backend: backend,
            accessibility: ax,
            clock: MockClock(),
            configPath: dir2.appendingPathComponent("layout-state.json").path,
            journalPath: dir2.appendingPathComponent("recovery-journal.json").path
        )
        let ov2 = OverlayCoordinator(
            visibility: vis2,
            accessibility: ax,
            screens: screens,
            appearanceObserver: appearanceObs,
            appearancePath: dir2.appendingPathComponent("appearance-state.json").path
        )
        vis2.start()
        ov2.start()
        try vis2.updateSection(target: .app(id: "com.local.app"), section: .hidden)

        // 1. Themes Only keeps com.local.app and imports Studio Frost
        let themesResult = try ov2.importBundleJSON(exportedJSON, mode: .themesOnly)
        #expect(themesResult.importedMode == .themesOnly)
        #expect(vis2.config.rules.contains(where: { $0.target == .app(id: "com.local.app") }))
        #expect(!vis2.config.rules.contains(where: { $0.target == .app(id: "com.uninstalled.tool") }))
        #expect(ov2.config.activeThemeId == "custom-studio")
        #expect(ov2.config.customThemes.count == 1)

        // 2. Full Config imports layout rule (including uninstalled bundle ID) + themes
        let fullResult = try ov2.importBundleJSON(exportedJSON, mode: .fullConfig)
        #expect(fullResult.importedMode == .fullConfig)
        #expect(vis2.config.rules.contains(where: { $0.target == .app(id: "com.uninstalled.tool") && $0.section == .alwaysHidden }))

        // 3. Reject future schema version cleanly
        let futurePayload = #"{"schema_version": 42}"#
        #expect(throws: CoreBridgeError.schemaVersionUnsupported(
            found: 42,
            supported: 1,
            message: "this .barwise.json file uses schema v42, but this Barwise build supports schema v1"
        )) {
            try ov2.importBundleJSON(futurePayload, mode: .fullConfig)
        }
    }

    @Test("Space transition settle timer catches post-animation full-screen state using MockClock")
    func spaceTransitionSettleTimerCatchesDelayedFullscreen() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = MockClock()
        let backend = P3MockVisibilityBackend()
        let ax = P3MockAccessibilityClient()
        let screens = P3MockScreenProvider(displays: [mainNotchedDisplay(fullscreenHidden: false)])
        let appearanceObs = P3MockAppearanceObserver(darkMode: true)

        let visibility = VisibilityCoordinator(
            backend: backend,
            accessibility: ax,
            clock: clock,
            configPath: dir.appendingPathComponent("layout-state.json").path,
            journalPath: dir.appendingPathComponent("recovery-journal.json").path
        )
        let overlay = OverlayCoordinator(
            visibility: visibility,
            accessibility: ax,
            screens: screens,
            appearanceObserver: appearanceObs,
            clock: clock,
            appearancePath: dir.appendingPathComponent("appearance-state.json").path
        )

        visibility.start()
        overlay.start()
        try overlay.selectTheme(id: "builtin-split-pills")
        #expect(overlay.renderPlans[0].isVisible == true)

        // macOS fires activeSpaceDidChangeNotification at the START of the full-screen zoom animation
        // while the desktop menu bar is still briefly on-screen, then finishes ~400ms later.
        overlay.scheduleSpaceTransitionRecompute()
        #expect(overlay.renderPlans[0].isVisible == true)

        screens.setDisplays([mainNotchedDisplay(fullscreenHidden: true)])
        for _ in 0..<50 where clock.pendingWaiterCount == 0 {
            await Task.yield()
        }
        clock.advance(by: .milliseconds(600))
        for _ in 0..<50 where overlay.renderPlans[0].isVisible {
            await Task.yield()
        }

        #expect(overlay.renderPlans[0].isVisible == false)
    }
}
