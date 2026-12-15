import BarwiseKit
import Foundation
import Testing

// MARK: - Scoped Mocks for macOS 27.3+ Hardening Tests

private final class ScopedAXMock: AccessibilityClient, @unchecked Sendable {
    private let lock = NSLock()
    private var diagnostics: AccessibilityRuntimeDiagnostics
    private var items: [AXMenuBarItemInfo]

    init(
        diagnostics: AccessibilityRuntimeDiagnostics,
        items: [AXMenuBarItemInfo] = []
    ) {
        self.diagnostics = diagnostics
        self.items = items
    }

    func setDiagnostics(_ next: AccessibilityRuntimeDiagnostics) {
        lock.lock()
        diagnostics = next
        lock.unlock()
    }

    func setItems(_ next: [AXMenuBarItemInfo]) {
        lock.lock()
        items = next
        lock.unlock()
    }

    func isTrusted(prompt: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return diagnostics.isGloballyTrusted
    }

    func accessibilityDiagnostics() -> AccessibilityRuntimeDiagnostics {
        lock.lock()
        defer { lock.unlock() }
        return diagnostics
    }

    func visibleExtraMenuBarItems() -> [AXMenuBarItemInfo] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    func extraMenuBarItem(at point: BarwisePoint) -> AXMenuBarItemInfo? {
        visibleExtraMenuBarItems().first { item in
            guard let f = item.frame else { return false }
            return point.x >= f.x && point.x <= f.x + f.width
                && point.y >= f.y && point.y <= f.y + f.height
        }
    }

    func startObservingMenuBarLayout(
        onLayoutChanged: @escaping @Sendable () -> Void,
        onMenuBarAgentRestarted: @escaping @Sendable () -> Void
    ) {}
    func stopObservingMenuBarLayout() {}
}

private final class SimpleFileAccessMock: FileAccessProviding, @unchecked Sendable {
    private let granted: Set<MenuBarPlistTarget>
    init(granted: Set<MenuBarPlistTarget> = [.controlCenter, .menuBarLayout]) {
        self.granted = granted
    }
    func hasBookmark(for target: MenuBarPlistTarget) -> Bool { granted.contains(target) }
    func resolveURL(for target: MenuBarPlistTarget, promptIfMissing: Bool) -> URL? {
        hasBookmark(for: target) ? URL(fileURLWithPath: "/tmp/\(target.fileName)") : nil
    }
    func clearBookmarks() {}
}

private final class SimpleOnboardingStore: OnboardingStateStoring, @unchecked Sendable {
    var hasCompletedOnboarding: Bool
    init(completed: Bool = true) { self.hasCompletedOnboarding = completed }
}

private final class SimpleBackendMock: VisibilityBackend, @unchecked Sendable {
    var tracked: [TrackedAppEntry] = []
    var positions: [PositionEntry] = []
    var systemControls: [SystemControlId: Bool] = [:]

    func readTrackedApplications() throws -> [TrackedAppEntry] { tracked }
    func applyTrackedAppPatches(_ patches: [TrackedAppPatch]) throws -> TrackedPatchResult {
        TrackedPatchResult(
            patchedBytes: Data(),
            changedKeys: patches.map(\.targetId),
            unchangedKeys: [],
            notFoundTargets: []
        )
    }
    func readPreferredPositions() throws -> [PositionEntry] { positions }
    func applyPreferredPositionPatches(_ patches: [PositionEntry]) throws {}
    func readSystemControlBaseline(_ control: SystemControlId) throws -> SystemControlBaseline {
        .controlCenterInt(value: nil)
    }
    func setSystemControl(_ control: SystemControlId, visible: Bool) throws {
        systemControls[control] = visible
    }
    func restoreSystemControl(_ action: SystemControlRestoreAction) throws {}
    func resyncMenuBarAgent() throws {}
}

private final class SimpleWindowListMock: WindowListProviding, @unchecked Sendable {
    func listWindows() -> [WindowSnapshot] { [] }
}

private final class SimpleScreenMock: ScreenProviding, @unchecked Sendable {
    let display: DisplayMenuBarGeometry
    init(width: Double = 1440) {
        self.display = DisplayMenuBarGeometry(
            displayId: "main",
            screenBounds: BarwiseRect(x: 0, y: 0, width: width, height: 900),
            menuBarHeight: 30,
            notchRect: BarwiseRect(x: 620, y: 0, width: 200, height: 30),
            isFullscreenHidden: false
        )
    }
    func activeDisplayGeometry() -> DisplayMenuBarGeometry { display }
    func displayGeometry(containing point: BarwisePoint) -> DisplayMenuBarGeometry { display }
    func allDisplayGeometries() -> [DisplayMenuBarGeometry] { [display] }
    func anchorStatusItemFrame() -> BarwiseRect? { BarwiseRect(x: 1200, y: 3, width: 28, height: 24) }
    func currentMouseLocation() -> BarwisePoint { BarwisePoint(x: 500, y: 500) }
}

private final class SimpleAppearanceObserver: AppearanceObserving, @unchecked Sendable {
    func isDarkMode() -> Bool { true }
    func isReduceTransparencyEnabled() -> Bool { false }
    func startObserving(
        onAppearanceChanged: @escaping @Sendable () -> Void,
        onScreensOrSpacesChanged: @escaping @Sendable () -> Void
    ) {}
    func stopObserving() {}
}

@Suite("macOS 27.3+ Compatibility & Best-Practices Hardening")
struct MacOS27_3HardeningTests {
    @Test("MacOSVersion distinguishes pre-27.3 from 27.3+ accurately")
    func macOSVersionGating() {
        #expect(!MacOSVersion(major: 27, minor: 0, patch: 0).isMacOS27_3OrLater)
        #expect(!MacOSVersion(major: 27, minor: 2, patch: 1).isMacOS27_3OrLater)
        #expect(MacOSVersion(major: 27, minor: 3, patch: 0).isMacOS27_3OrLater)
        #expect(MacOSVersion(major: 27, minor: 3, patch: 1).isMacOS27_3OrLater)
        #expect(MacOSVersion(major: 28, minor: 0, patch: 0).isMacOS27_3OrLater)
    }

    @Test("PermissionHealthCoordinator detects partial macOS 27.3 Choose Apps scope vs full override")
    @MainActor
    func triStateTrustAndCopy() {
        let ax = ScopedAXMock(
            diagnostics: AccessibilityRuntimeDiagnostics(
                isGloballyTrusted: false,
                isMenuBarAgentAttached: false
            )
        )
        let files = SimpleFileAccessMock()
        let store = SimpleOnboardingStore(completed: true)

        // Pre-27.3 missing copy stays "Accessibility"
        let legacyHealth = PermissionHealthCoordinator(
            accessibility: ax,
            fileAccess: files,
            onboardingStore: store,
            macOSVersion: MacOSVersion(major: 27, minor: 2, patch: 1)
        )
        #expect(legacyHealth.snapshot.degradedBannerTitle == "Degraded Mode — Accessibility Needed")

        // 27.3+ missing copy uses "System & App Protection Override"
        let health27_3 = PermissionHealthCoordinator(
            accessibility: ax,
            fileAccess: files,
            onboardingStore: store,
            macOSVersion: MacOSVersion(major: 27, minor: 3, patch: 0)
        )
        #expect(health27_3.snapshot.degradedBannerTitle == "Degraded Mode — System & App Protection Override Needed")

        // 27.3+ partial scope (e.g. "Choose Apps" without MenuBarAgent -> AXObserverAddNotification failed)
        ax.setDiagnostics(
            AccessibilityRuntimeDiagnostics(
                isGloballyTrusted: true,
                isMenuBarAgentAttached: false,
                hasAttemptedMenuBarAgentAttach: true,
                lastObserverErrorCode: -25204,
                deniedBundleIDs: ["com.example.hidden"]
            )
        )
        let partial = health27_3.refresh()
        #expect(partial.isAccessibilityGranted == true)
        #expect(partial.isPartiallyScopedAccessibility == true)
        #expect(partial.isHealthy == false)
        #expect(partial.isDegraded == true)
        #expect(partial.degradedBannerTitle.contains("Override System Protections"))
        #expect(partial.degradedBannerDetail.contains("Choose Apps"))

        // Full override attached cleanly -> healthy
        ax.setDiagnostics(
            AccessibilityRuntimeDiagnostics(
                isGloballyTrusted: true,
                isMenuBarAgentAttached: true,
                hasAttemptedMenuBarAgentAttach: true,
                lastObserverErrorCode: nil,
                deniedBundleIDs: []
            )
        )
        let healthy = health27_3.refresh()
        #expect(healthy.isHealthy == true)
        #expect(healthy.isPartiallyScopedAccessibility == false)
        #expect(healthy.accessibilityTrustState == .fullOverride)
    }

    @Test("EventTapPolicy enforces demand-driven tap masks and disables tap while paused or in Presentation Mode")
    func demandDrivenEventTapPolicy() {
        // Default Option A config (⌘-drag ON, left-click/hover OFF, bar closed):
        // narrow Click & Drag (no mouseMoved).
        let defaultInput = EventTapPolicyInput(
            isAccessibilityTrusted: true,
            isPaused: false,
            isPresentationModeActive: false,
            emptySpaceClickEnabled: false,
            emptySpaceHoverEnabled: false,
            hoverAnchorToReveal: false,
            commandDragToDrawerEnabled: true,
            isBarwiseBarVisible: false,
            barwiseBarAutoHideOnPointerLeave: false,
            isDragSessionActive: false
        )
        #expect(EventTapPolicy.demand(for: defaultInput) == .clickAndDrag)
        #expect(!EventTapPolicy.demand(for: defaultInput).includesMouseMoved)

        // Turning off ⌘-drag narrows to clickOnly (for always-on empty-space right-click/Control+click menu, zero mouseMoved).
        var optInOff = defaultInput
        optInOff.commandDragToDrawerEnabled = false
        #expect(EventTapPolicy.demand(for: optInOff) == .clickOnly)
        #expect(!EventTapPolicy.demand(for: optInOff).includesMouseMoved)

        // Empty-space click only -> narrow clickOnly
        var clickOnly = optInOff
        clickOnly.emptySpaceClickEnabled = true
        #expect(EventTapPolicy.demand(for: clickOnly) == .clickOnly)

        // Hover enabled -> full pointer (includes mouseMoved)
        var hoverOn = optInOff
        hoverOn.emptySpaceHoverEnabled = true
        #expect(EventTapPolicy.demand(for: hoverOn) == .fullPointer)

        // Paused or Presentation Mode ALWAYS tears down the tap even if every trigger is ON
        var pausedAllOn = hoverOn
        pausedAllOn.commandDragToDrawerEnabled = true
        pausedAllOn.emptySpaceClickEnabled = true
        pausedAllOn.hoverAnchorToReveal = true
        pausedAllOn.isPaused = true
        #expect(EventTapPolicy.demand(for: pausedAllOn) == .disabled)

        var presentationAllOn = pausedAllOn
        presentationAllOn.isPaused = false
        presentationAllOn.isPresentationModeActive = true
        #expect(EventTapPolicy.demand(for: presentationAllOn) == .disabled)

        // Untrusted stays disabled while idle, only clickOnly while Barwise Bar is open
        var untrustedIdle = defaultInput
        untrustedIdle.isAccessibilityTrusted = false
        #expect(EventTapPolicy.demand(for: untrustedIdle) == .disabled)
        untrustedIdle.isBarwiseBarVisible = true
        #expect(EventTapPolicy.demand(for: untrustedIdle) == .clickOnly)

        // Local Esc monitor only active when Barwise Bar or drag is open
        #expect(!EventTapPolicy.needsLocalEscapeMonitor(isBarwiseBarVisible: false, isDragSessionActive: false))
        #expect(EventTapPolicy.needsLocalEscapeMonitor(isBarwiseBarVisible: true, isDragSessionActive: false))
        #expect(EventTapPolicy.needsLocalEscapeMonitor(isBarwiseBarVisible: false, isDragSessionActive: true))
    }

    @Test("BarwiseItemCatalog protects AXVisualSupportAgent even when AX description mentions keyboard")
    func axVisualSupportAgentNeverMisclassified() {
        let core = CoreBridge()
        let axPill = AXMenuBarItemInfo(
            bundleID: "com.apple.accessibility.AXVisualSupportAgent",
            pid: 1188,
            title: "Accessibility Services",
            itemIndex: 0,
            autosaveName: "Item-0",
            accessibilityDescription: "Accessing keyboard and mouse and 2 others",
            frame: BarwiseRect(x: 1150, y: 3, width: 28, height: 24),
            isVisibleOnBar: true
        )
        let resolved = BarwiseItemCatalog.resolveManageableTarget(
            forAXItem: axPill,
            isProtected: { core.isProtectedAppID($0) }
        )
        #expect(resolved == nil)

        // Legitimate Text Input and Control Center Wi-Fi still resolve cleanly
        let textInput = AXMenuBarItemInfo(
            bundleID: "com.apple.TextInputMenuAgent",
            pid: 500,
            title: "U.S.",
            itemIndex: 0,
            autosaveName: "Item-0",
            accessibilityDescription: "Text Input",
            frame: BarwiseRect(x: 1100, y: 3, width: 28, height: 24),
            isVisibleOnBar: true
        )
        let resolvedText = BarwiseItemCatalog.resolveManageableTarget(
            forAXItem: textInput,
            isProtected: { core.isProtectedAppID($0) }
        )
        #expect(resolvedText?.target == .systemControl(control: .textInput))

        let wifi = AXMenuBarItemInfo(
            bundleID: "com.apple.controlcenter",
            pid: 501,
            title: "Wi-Fi",
            itemIndex: 0,
            autosaveName: "WiFi",
            accessibilityDescription: "Wi-Fi",
            frame: BarwiseRect(x: 1050, y: 3, width: 28, height: 24),
            isVisibleOnBar: true
        )
        let resolvedWifi = BarwiseItemCatalog.resolveManageableTarget(
            forAXItem: wifi,
            isProtected: { core.isProtectedAppID($0) }
        )
        #expect(resolvedWifi?.target == .systemControl(control: .wifi))
    }

    @Test("DragDropCoordinator ignores ⌘-drag while Paused, when toggle is OFF, or on AXVisualSupportAgent")
    @MainActor
    func dragDropGuardsPausedAndToggleAndAXAgent() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("barwise-273-drag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let axItem = AXMenuBarItemInfo(
            bundleID: "com.example.demo",
            pid: 700,
            title: "Demo",
            itemIndex: 0,
            autosaveName: "Item-0",
            frame: BarwiseRect(x: 1000, y: 3, width: 28, height: 24),
            isVisibleOnBar: true
        )
        let axIndicator = AXMenuBarItemInfo(
            bundleID: "com.apple.accessibility.AXVisualSupportAgent",
            pid: 1188,
            title: "Accessibility Services",
            itemIndex: 0,
            autosaveName: "Item-0",
            accessibilityDescription: "Accessing keyboard and mouse",
            frame: BarwiseRect(x: 1150, y: 3, width: 28, height: 24),
            isVisibleOnBar: true
        )
        let ax = ScopedAXMock(
            diagnostics: AccessibilityRuntimeDiagnostics(isGloballyTrusted: true, isMenuBarAgentAttached: true),
            items: [axItem, axIndicator]
        )
        let backend = SimpleBackendMock()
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
            windowList: SimpleWindowListMock(),
            screens: SimpleScreenMock(),
            clock: clock
        )
        drag.rebuildVisibleItemCache()

        // 1. ⌘-drag on AXVisualSupportAgent must never start a drag session
        drag.handleGlobalEvent(GlobalPointerEvent(
            kind: .leftMouseDown,
            location: BarwisePoint(x: 1160, y: 12),
            commandPressed: true
        ))
        #expect(drag.dragInSession == nil)

        // 2. While Paused, ⌘-drag on a normal app must be blocked
        visibility.dispatch(.setPaused(paused: true))
        drag.handleGlobalEvent(GlobalPointerEvent(
            kind: .leftMouseDown,
            location: BarwisePoint(x: 1010, y: 12),
            commandPressed: true
        ))
        #expect(drag.dragInSession == nil)

        // 3. After Resume, turning OFF commandDragToDrawerEnabled blocks ⌘-drag
        visibility.dispatch(.setPaused(paused: false))
        try visibility.updateCommandDragToDrawerEnabled(false)
        drag.handleGlobalEvent(GlobalPointerEvent(
            kind: .leftMouseDown,
            location: BarwisePoint(x: 1010, y: 12),
            commandPressed: true
        ))
        #expect(drag.dragInSession == nil)

        // 4. Re-enabling commandDragToDrawerEnabled allows ⌘-drag on normal app
        try visibility.updateCommandDragToDrawerEnabled(true)
        drag.handleGlobalEvent(GlobalPointerEvent(
            kind: .leftMouseDown,
            location: BarwisePoint(x: 1010, y: 12),
            commandPressed: true
        ))
        #expect(drag.dragInSession?.target == .app(id: "com.example.demo"))
    }

    @Test("Split Pills hug steady AXVisualSupportAgent fallback icon but ignore wide transient Live Activity pills")
    @MainActor
    func splitPillsAXVisualSupportAgentGeometry() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("barwise-273-split-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let steadyFallback = AXMenuBarItemInfo(
            bundleID: "com.apple.accessibility.AXVisualSupportAgent",
            pid: 1188,
            title: "Accessibility Services",
            itemIndex: 0,
            frame: BarwiseRect(x: 1120, y: 3, width: 28, height: 24),
            isVisibleOnBar: true
        )
        let ax = ScopedAXMock(
            diagnostics: AccessibilityRuntimeDiagnostics(isGloballyTrusted: true, isMenuBarAgentAttached: true),
            items: [steadyFallback]
        )
        let clock = MockClock()
        let visibility = VisibilityCoordinator(
            backend: SimpleBackendMock(),
            accessibility: ax,
            clock: clock,
            configPath: dir.appendingPathComponent("layout.json").path,
            journalPath: dir.appendingPathComponent("journal.json").path
        )
        let overlay = OverlayCoordinator(
            visibility: visibility,
            accessibility: ax,
            screens: SimpleScreenMock(),
            appearanceObserver: SimpleAppearanceObserver(),
            clock: clock,
            appearancePath: dir.appendingPathComponent("appearance.json").path
        )
        visibility.start()
        overlay.start()
        try overlay.selectTheme(id: "builtin-split-pills")

        let steadyRightStart = overlay.renderPlans[0].layout.rects.last?.x ?? 0
        #expect(steadyRightStart <= 1120.0)

        // Replace with a transient wide Live Activity pill (> 44pt) further left -> should be ignored
        let wideLiveActivity = AXMenuBarItemInfo(
            bundleID: "com.apple.accessibility.AXVisualSupportAgent",
            pid: 1188,
            title: "System & App Protection Override",
            itemIndex: 0,
            frame: BarwiseRect(x: 920, y: 3, width: 96, height: 24),
            isVisibleOnBar: true
        )
        ax.setItems([wideLiveActivity])
        overlay.recompute()
        let wideRightStart = overlay.renderPlans[0].layout.rects.last?.x ?? 0
        #expect(wideRightStart > 1150.0)
    }

    @Test("DiagnosticReportBuilder renders macOS 27.3+ mode, tri-state trust, observer error, and event tap mode")
    func diagnosticReportIncludes27_3Telemetry() {
        let core = CoreBridge()
        let diag = AccessibilityRuntimeDiagnostics(
            isGloballyTrusted: true,
            isMenuBarAgentAttached: false,
            hasAttemptedMenuBarAgentAttach: true,
            lastObserverErrorCode: -25204,
            deniedBundleIDs: ["com.example.alpha"]
        )
        let snap = PermissionHealthSnapshot(
            isAccessibilityGranted: true,
            hasControlCenterPlistAccess: true,
            hasMenuBarLayoutPlistAccess: true,
            hasCompletedOnboarding: true,
            accessibilityTrustState: diag.resolvedTrustState,
            macOSVersion: MacOSVersion(major: 27, minor: 3, patch: 0)
        )
        let report = DiagnosticReportBuilder.buildReport(
            DiagnosticReportInput(
                appVersion: "1.0.0",
                buildNumber: "100",
                coreVersion: core.version(),
                targetArch: "aarch64-apple-darwin",
                osVersion: "Version 27.3 (Build 26C62)",
                generatedAtISO8601: "2026-12-15T19:00:00Z",
                permissionSnapshot: snap,
                loginItemStatus: .enabled,
                isPaused: false,
                isPresentationActive: false,
                isDarkMode: true,
                isReduceTransparencyEnabled: false,
                displays: [],
                activeOverlaySummary: "0 active",
                journalSnapshot: nil,
                layoutConfig: core.defaultLayoutConfig(),
                appearanceConfig: core.defaultAppearanceConfig(),
                discoveredAppCount: 5,
                preferredPositionCount: 10,
                lastErrorMessage: nil,
                recoveryNotice: nil,
                unifiedLogs: "",
                logSourceDescription: "test",
                homeDirectoryPath: "/Users/test",
                macOSVersion: MacOSVersion(major: 27, minor: 3, patch: 0),
                accessibilityDiagnostics: diag,
                eventTapDemandSummary: EventTapDemand.clickAndDrag.diagnosticSummary
            )
        )
        #expect(report.contains("macOS 27.3+ Mode:     Yes (27.3)"))
        #expect(report.contains("Partially Scoped"))
        #expect(report.contains("AXError=-25204"))
        #expect(report.contains("com.example.alpha"))
        #expect(report.contains("Event Tap Mode:       Click & Drag"))
        #expect(report.contains("⌘-Drag to Drawer:     Enabled"))
    }
}
