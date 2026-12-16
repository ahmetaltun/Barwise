import BarwiseKit
import Foundation
import Testing

private final class SettingsNoopVisibilityBackend: VisibilityBackend, @unchecked Sendable {
    func readTrackedApplications() throws -> [TrackedAppEntry] { [] }
    func applyTrackedAppPatches(_ patches: [TrackedAppPatch]) throws -> TrackedPatchResult {
        TrackedPatchResult(patchedBytes: Data(), changedKeys: [], unchangedKeys: [], notFoundTargets: [])
    }
    func readPreferredPositions() throws -> [PositionEntry] { [] }
    func applyPreferredPositionPatches(_ patches: [PositionEntry]) throws {}
    func readSystemControlBaseline(_ control: SystemControlId) throws -> SystemControlBaseline {
        .controlCenterInt(value: nil)
    }
    func setSystemControl(_ control: SystemControlId, visible: Bool) throws {}
    func restoreSystemControl(_ action: SystemControlRestoreAction) throws {}
    func resyncMenuBarAgent() throws {}
}

private final class SettingsNoopAccessibility: AccessibilityClient, @unchecked Sendable {
    func isTrusted(prompt: Bool) -> Bool { true }
    func visibleExtraMenuBarItems() -> [AXMenuBarItemInfo] { [] }
    func startObservingMenuBarLayout(
        onLayoutChanged: @escaping @Sendable () -> Void,
        onMenuBarAgentRestarted: @escaping @Sendable () -> Void
    ) {}
    func stopObservingMenuBarLayout() {}
}

private final class SettingsStaticScreenProvider: ScreenProviding, @unchecked Sendable {
    var anchorFrame: BarwiseRect?

    init(anchorFrame: BarwiseRect? = BarwiseRect(x: 1180, y: 0, width: 28, height: 30)) {
        self.anchorFrame = anchorFrame
    }

    func activeDisplayGeometry() -> DisplayMenuBarGeometry {
        DisplayMenuBarGeometry(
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

    func anchorStatusItemFrame() -> BarwiseRect? {
        anchorFrame
    }

    func currentMouseLocation() -> BarwisePoint {
        BarwisePoint(x: 600, y: 400)
    }
}

private final class SettingsStaticAppearanceObserver: AppearanceObserving, @unchecked Sendable {
    var darkMode = true
    var reduceTransparency = false

    func isDarkMode() -> Bool { darkMode }
    func isReduceTransparencyEnabled() -> Bool { reduceTransparency }
    func startObserving(
        onAppearanceChanged: @escaping @Sendable () -> Void,
        onScreensOrSpacesChanged: @escaping @Sendable () -> Void
    ) {}
    func stopObserving() {}
}

@Suite("Settings Window UI/UX Hardening & Error Prevention")
struct SettingsUXHardeningTests {
    @Test("SettingsFeedbackQueue deduplicates by key, caps visible items, and supports explicit dismissal")
    func feedbackQueueBehavior() {
        var queue = SettingsFeedbackQueue(maxVisible: 2)
        queue.post(SettingsToast(key: "login", severity: .error, title: "Login item failed"))
        queue.post(SettingsToast(key: "export", severity: .success, title: "Exported backup"))
        #expect(queue.items.count == 2)

        // Updating existing key replaces in place without growing the queue.
        let originalLoginID = queue.items.first(where: { $0.key == "login" })?.id
        queue.post(SettingsToast(key: "login", severity: .warning, title: "Needs approval"))
        #expect(queue.items.count == 2)
        let updatedLogin = queue.items.first(where: { $0.key == "login" })
        #expect(updatedLogin?.id == originalLoginID)
        #expect(updatedLogin?.severity == .warning)

        // Pushing a 3rd distinct key respects maxVisible=2.
        queue.post(SettingsToast(key: "theme", severity: .info, title: "Reverted edits"))
        #expect(queue.items.count == 2)
        #expect(queue.items.first?.key == "theme")

        // Explicit dismissal removes strictly that entry.
        queue.dismiss(key: "theme")
        #expect(queue.items.count == 1)
    }

    @Test("SettingsSearchCatalog covers all 6 panes and routes synonym queries accurately")
    func searchCatalogCoversAllSixPanes() {
        #expect(BarwiseSettingsPane.allCases.count == 6)
        #expect(BarwiseSettingsPane.corePanes.count == 5)
        #expect(BarwiseSettingsPane.maintenancePanes == [.backupAndTroubleshooting])

        #expect(SettingsSearchCatalog.search("").isEmpty)
        #expect(SettingsSearchCatalog.search("   ").isEmpty)

        let spacingHits = SettingsSearchCatalog.search("nsstatusitemspacing")
        #expect(spacingHits.contains(where: { $0.pane == .appearance }))

        let hotkeyHits = SettingsSearchCatalog.search("hotkey conflict")
        #expect(hotkeyHits.contains(where: { $0.pane == .triggersAndShortcuts }))

        let loginHits = SettingsSearchCatalog.search("startup login")
        #expect(loginHits.contains(where: { $0.pane == .general }))

        let backupHits = SettingsSearchCatalog.search("backup json")
        #expect(backupHits.contains(where: { $0.pane == .backupAndTroubleshooting }))

        let barHits = SettingsSearchCatalog.search("auto-hide notch")
        #expect(barHits.contains(where: { $0.pane == .barwiseBar }))

        let layoutHits = SettingsSearchCatalog.search("separator divider")
        #expect(layoutHits.contains(where: { $0.pane == .menuBarLayout }))
    }

    @Test("MenuBarPlistTarget.matches rejects Desktop/Downloads copies and accepts canonical Group Containers paths")
    func plistTargetRejectsWrongDirectoryCopies() {
        let validControlCenter = URL(
            fileURLWithPath: "/Users/tester/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist"
        )
        let desktopCopyControlCenter = URL(
            fileURLWithPath: "/Users/tester/Desktop/group.com.apple.controlcenter.plist"
        )
        #expect(MenuBarPlistTarget.controlCenter.matches(url: validControlCenter))
        #expect(!MenuBarPlistTarget.controlCenter.matches(url: desktopCopyControlCenter))

        let validMenuBar = URL(
            fileURLWithPath: "/Users/tester/Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar.plist"
        )
        let wrongGroupMenuBar = URL(
            fileURLWithPath: "/Users/tester/Library/Group Containers/group.com.apple.MenuBar/Library/Preferences/com.apple.MenuBar.plist"
        )
        #expect(MenuBarPlistTarget.menuBarLayout.matches(url: validMenuBar))
        #expect(!MenuBarPlistTarget.menuBarLayout.matches(url: wrongGroupMenuBar))
    }

    @Test("OverlayCoordinator supports live slider previews without disk writes, discard override, update custom theme, and import preview")
    @MainActor
    func overlayCoordinatorLivePreviewAndImportPreview() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("barwise-settings-ux-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let core = CoreBridge()
        let visibility = VisibilityCoordinator(
            core: core,
            backend: SettingsNoopVisibilityBackend(),
            accessibility: SettingsNoopAccessibility(),
            clock: MockClock(),
            configPath: dir.appendingPathComponent("layout.json").path,
            journalPath: dir.appendingPathComponent("journal.json").path
        )
        visibility.start()

        let overlay = OverlayCoordinator(
            core: core,
            visibility: visibility,
            accessibility: SettingsNoopAccessibility(),
            screens: SettingsStaticScreenProvider(),
            appearanceObserver: SettingsStaticAppearanceObserver(),
            clock: MockClock(),
            appearancePath: dir.appendingPathComponent("appearance.json").path,
            wallClockUnixMs: { 1_765_000_000_000 }
        )
        overlay.start()

        try overlay.selectTheme(id: "builtin-clear-glass", enableStyling: true)
        #expect(!overlay.hasUnsavedStyleOverride)

        // 1. Live slider preview updates activeMenuBarStyle without mutating persisted config.
        var previewStyle = overlay.styleForEditing(darkMode: true)
        previewStyle.cornerRadiusPt = 15
        overlay.setLiveMenuBarStylePreview(darkMode: true, style: previewStyle)
        #expect(overlay.activeMenuBarStyle.cornerRadiusPt == 15)
        #expect(!overlay.hasUnsavedStyleOverride)

        overlay.clearLiveStylePreviews()
        #expect(overlay.activeMenuBarStyle.cornerRadiusPt == 10)

        // 2. Committing a style override sets hasUnsavedStyleOverride; discard restores preset cleanly.
        try overlay.updateActiveStyle(forDarkMode: true, style: previewStyle)
        #expect(overlay.hasUnsavedStyleOverride)
        try overlay.discardActiveStyleOverride()
        #expect(!overlay.hasUnsavedStyleOverride)
        #expect(overlay.styleForEditing(darkMode: true).cornerRadiusPt == 10)

        // 3. Save custom theme and update it in place without creating duplicates.
        try overlay.updateActiveStyle(forDarkMode: true, style: previewStyle)
        try overlay.saveCurrentAsCustomTheme(id: "custom-night", name: "Night Glass")
        #expect(overlay.config.customThemes.count == 1)
        try overlay.updateExistingCustomTheme(id: "custom-night", newName: "Night Glass Pro")
        #expect(overlay.config.customThemes.count == 1)
        #expect(overlay.config.customThemes[0].name == "Night Glass Pro")

        // 4. Preview bundle JSON validates and reports counts without mutating active configs.
        let exported = try overlay.exportBundleJSON()
        let preview = try overlay.previewBundleJSON(exported)
        #expect(preview.schemaVersion == 1)
        #expect(preview.customThemeCount == 1)
        #expect(preview.activeThemeName == "Night Glass Pro")
        #expect(!preview.willChangeSystemSpacing)
    }

    @Test("SecondaryBarCoordinator pins live preview open across outside clicks until unpinned")
    @MainActor
    func secondaryBarPreviewPinningLifecycle() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("barwise-pin-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = MockClock()
        let visibility = VisibilityCoordinator(
            core: CoreBridge(),
            backend: SettingsNoopVisibilityBackend(),
            accessibility: SettingsNoopAccessibility(),
            clock: clock,
            configPath: dir.appendingPathComponent("layout.json").path,
            journalPath: dir.appendingPathComponent("journal.json").path
        )
        visibility.start()

        let secondaryBar = SecondaryBarCoordinator(
            visibility: visibility,
            accessibility: SettingsNoopAccessibility(),
            screens: SettingsStaticScreenProvider(),
            clock: clock
        )

        visibility.onStateDidChange = {
            secondaryBar.syncFromVisibility()
        }

        secondaryBar.setSettingsPreviewPinned(true)
        #expect(secondaryBar.isSettingsPreviewPinned)
        #expect(secondaryBar.isPanelVisible)

        // Outside clicks must NOT dismiss the floating bar while pinned in Settings preview mode.
        secondaryBar.handleOutsideClick()
        #expect(secondaryBar.isPanelVisible)

        // Unpinning conceals cleanly.
        secondaryBar.setSettingsPreviewPinned(false)
        #expect(!secondaryBar.isSettingsPreviewPinned)
        #expect(!secondaryBar.isPanelVisible)
    }

    @Test("SecondaryBarCoordinator unpins preview and notifies observer on Presentation Mode, Pause, and Esc")
    @MainActor
    func secondaryBarPreviewUnpinsOnModeSuppressionAndEscape() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("barwise-pin-unpin-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = MockClock()
        let visibility = VisibilityCoordinator(
            core: CoreBridge(),
            backend: SettingsNoopVisibilityBackend(),
            accessibility: SettingsNoopAccessibility(),
            clock: clock,
            configPath: dir.appendingPathComponent("layout.json").path,
            journalPath: dir.appendingPathComponent("journal.json").path
        )
        visibility.start()

        let secondaryBar = SecondaryBarCoordinator(
            visibility: visibility,
            accessibility: SettingsNoopAccessibility(),
            screens: SettingsStaticScreenProvider(),
            clock: clock
        )
        var pinnedEvents: [Bool] = []
        secondaryBar.onSettingsPreviewPinnedChanged = { pinnedEvents.append($0) }
        visibility.onStateDidChange = { secondaryBar.syncFromVisibility() }

        // 1. Entering Presentation Mode unpins and conceals.
        secondaryBar.setSettingsPreviewPinned(true)
        #expect(secondaryBar.isSettingsPreviewPinned)
        #expect(secondaryBar.isPanelVisible)

        visibility.dispatch(.setManualPresentation(enabled: true))
        #expect(!secondaryBar.isSettingsPreviewPinned)
        #expect(!secondaryBar.isPanelVisible)
        #expect(pinnedEvents == [true, false])

        // Exiting Presentation Mode must NOT pop the bar back open unexpectedly.
        visibility.dispatch(.setManualPresentation(enabled: false))
        #expect(!secondaryBar.isSettingsPreviewPinned)
        #expect(!secondaryBar.isPanelVisible)

        // 2. Entering Pause unpins and conceals.
        secondaryBar.setSettingsPreviewPinned(true)
        visibility.dispatch(.setPaused(paused: true))
        #expect(!secondaryBar.isSettingsPreviewPinned)
        #expect(!secondaryBar.isPanelVisible)
        visibility.dispatch(.setPaused(paused: false))

        // 3. Pressing Esc unpins and notifies Settings toggle.
        secondaryBar.setSettingsPreviewPinned(true)
        secondaryBar.handleEscape()
        #expect(!secondaryBar.isSettingsPreviewPinned)
        #expect(!secondaryBar.isPanelVisible)
        #expect(pinnedEvents.last == false)
    }

    @Test("CoreBridge.setHotkey rejects duplicate enabled shortcuts across actions")
    func duplicateEnabledHotkeyIsRejected() {
        let core = CoreBridge()
        let config = core.defaultLayoutConfig()
        // ToggleReveal default is ⌃⌥B (keyCode 11, modifiers ctrl|opt = 6).
        let conflictingQuickSearch = HotkeyBinding(
            action: .quickSearch,
            keyCode: 11,
            modifiers: (1 << 1) | (1 << 2),
            enabled: true,
            displayLabel: "⌃⌥B"
        )
        #expect(throws: CoreBridgeError.self) {
            _ = try core.setHotkey(config: config, binding: conflictingQuickSearch)
        }
    }

    @MainActor
    @Test("Hide Barwise menu bar icon defaults to false, persists across launches, and updates search & diagnostics")
    func hideMenuBarIconDefaultsPersistsAndIntegrates() throws {
        let core = CoreBridge()
        #expect(core.defaultLayoutConfig().hideMenuBarIcon == false)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("barwise-hide-icon-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configPath = dir.appendingPathComponent("layout-state.json").path
        let journalPath = dir.appendingPathComponent("recovery-journal.json").path

        let coordinator = VisibilityCoordinator(
            core: core,
            backend: SettingsNoopVisibilityBackend(),
            accessibility: SettingsNoopAccessibility(),
            clock: MockClock(),
            configPath: configPath,
            journalPath: journalPath
        )
        coordinator.start()
        #expect(coordinator.config.hideMenuBarIcon == false)

        var stateChangeCount = 0
        coordinator.onStateDidChange = { stateChangeCount += 1 }

        try coordinator.updateHideMenuBarIcon(true)
        #expect(coordinator.config.hideMenuBarIcon == true)
        #expect(stateChangeCount == 1)

        // Fresh coordinator instance loads the persisted hidden-icon preference cleanly.
        let reloaded = VisibilityCoordinator(
            core: core,
            backend: SettingsNoopVisibilityBackend(),
            accessibility: SettingsNoopAccessibility(),
            clock: MockClock(),
            configPath: configPath,
            journalPath: journalPath
        )
        reloaded.start()
        #expect(reloaded.config.hideMenuBarIcon == true)

        try reloaded.updateHideMenuBarIcon(false)
        #expect(reloaded.config.hideMenuBarIcon == false)

        // Settings search catalog discovers the General setting cleanly.
        let searchHits = SettingsSearchCatalog.search("hide barwise icon")
        #expect(searchHits.first?.id == "general.menubaricon")
        #expect(searchHits.first?.pane == .general)

        // Diagnostic report reflects both visible and hidden states.
        var hiddenConfig = core.defaultLayoutConfig()
        hiddenConfig.hideMenuBarIcon = true
        let reportInput = DiagnosticReportInput(
            appVersion: "1.0.0",
            buildNumber: "100",
            coreVersion: core.version(),
            targetArch: "aarch64",
            osVersion: "macOS 27.3",
            generatedAtISO8601: "2026-12-15T20:00:00Z",
            permissionSnapshot: PermissionHealthSnapshot(
                isAccessibilityGranted: true,
                hasControlCenterPlistAccess: true,
                hasMenuBarLayoutPlistAccess: true,
                hasCompletedOnboarding: true
            ),
            loginItemStatus: .enabled,
            isPaused: false,
            isPresentationActive: false,
            isDarkMode: true,
            isReduceTransparencyEnabled: false,
            displays: [],
            activeOverlaySummary: "0/1",
            journalSnapshot: nil,
            layoutConfig: hiddenConfig,
            appearanceConfig: core.defaultAppearanceConfig(),
            discoveredAppCount: 0,
            preferredPositionCount: 0,
            lastErrorMessage: nil,
            recoveryNotice: nil,
            unifiedLogs: "",
            logSourceDescription: "test",
            homeDirectoryPath: "/Users/test"
        )
        let report = DiagnosticReportBuilder.buildReport(reportInput)
        #expect(report.contains("Barwise Icon:         Hidden"))
    }

    @MainActor
    @Test("Hiding Barwise icon lets empty-space right-click fire at prior anchor spot and aligns Barwise Bar cleanly")
    func hiddenAnchorSupportsEmptySpaceContextMenuAndRightEdgeFallback() {
        let core = CoreBridge()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("barwise-hidden-anchor-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let visibility = VisibilityCoordinator(
            core: core,
            backend: SettingsNoopVisibilityBackend(),
            accessibility: SettingsNoopAccessibility(),
            clock: MockClock(),
            configPath: dir.appendingPathComponent("layout.json").path,
            journalPath: dir.appendingPathComponent("journal.json").path
        )
        visibility.start()

        // When Barwise's icon is hidden, anchorStatusItemFrame() returns nil.
        let screens = SettingsStaticScreenProvider(anchorFrame: nil)
        let hoverClick = HoverClickController(
            visibility: visibility,
            accessibility: SettingsNoopAccessibility(),
            screens: screens,
            clock: MockClock()
        )
        var emittedRequests: [EmptySpaceContextMenuRequest] = []
        hoverClick.onRequestContextMenu = { emittedRequests.append($0) }

        let rightDownAtPriorAnchor = GlobalPointerEvent(
            kind: .rightMouseDown,
            location: BarwisePoint(x: 1190, y: 15)
        )
        let handledDown = hoverClick.handlePointerEvent(rightDownAtPriorAnchor)
        #expect(handledDown == true)
        #expect(emittedRequests.isEmpty)

        let rightUpAtPriorAnchor = GlobalPointerEvent(
            kind: .rightMouseUp,
            location: BarwisePoint(x: 1190, y: 15)
        )
        let handledUp = hoverClick.handlePointerEvent(rightUpAtPriorAnchor)
        #expect(handledUp == true)
        #expect(emittedRequests.count == 1)
        #expect(emittedRequests.first?.clickLocation == BarwisePoint(x: 1190, y: 15))

        // SecondaryBarCoordinator with .underIcon falls back cleanly to right edge within display bounds.
        let secondaryBar = SecondaryBarCoordinator(
            visibility: visibility,
            accessibility: SettingsNoopAccessibility(),
            screens: screens,
            clock: MockClock()
        )
        let frame = secondaryBar.computePanelFrame(forItemCount: 3)
        #expect(frame.x >= 8.0)
        #expect(frame.x + frame.width <= 1512.0 - 8.0 + 0.01)
    }

    @Test("LayoutBoardModel merges live AX apps, running MenuBar slots, and Battery system control")
    func layoutBoardMergesLiveAXAndBatteryControl() {
        let core = CoreBridge()
        let config = core.defaultLayoutConfig()
        let axItems = [
            AXMenuBarItemInfo(
                bundleID: "com.tunabellysoftware.tgpro",
                pid: 3163,
                title: nil,
                itemIndex: 0,
                helpText: "Performance Core 1: 60°C",
                liveText: "60°C",
                frame: BarwiseRect(x: 1232, y: 4, width: 43, height: 24),
                isVisibleOnBar: true
            ),
            AXMenuBarItemInfo(
                bundleID: "com.apple.MenuBarAgent",
                pid: 58550,
                frame: BarwiseRect(x: 1290, y: 0, width: 26, height: 33),
                isVisibleOnBar: true
            ),
        ]
        let positions = [
            PositionEntry(key: "status:eu.exelban.Stats::Network_speed", position: 320.0),
            PositionEntry(key: "status:eu.exelban.Stats::Disk_speed", position: 380.0),
            PositionEntry(key: "module:Battery", position: 210.0),
            PositionEntry(key: "module:Clock", position: 0.0),
        ]

        let board = LayoutBoardModel.build(
            discoveredApps: [],
            systemControls: core.allSystemControls(),
            preferredPositions: positions,
            config: config,
            core: core,
            axExtraItems: axItems,
            runningAppBundleIDs: ["eu.exelban.Stats", "com.tunabellysoftware.tgpro"]
        )

        #expect(board.visible.contains(where: { $0.bundleID == "com.tunabellysoftware.tgpro" }))
        #expect(board.visible.contains(where: { $0.bundleID == "eu.exelban.Stats" }))
        #expect(!board.visible.contains(where: { $0.bundleID == "com.apple.MenuBarAgent" }))
        #expect(board.visible.contains(where: { $0.target == .systemControl(control: .battery) }))
        let statsChip = board.visible.first(where: { $0.bundleID == "eu.exelban.Stats" })
        #expect(statsChip?.slotCount == 2)
    }

    @Test("BarwiseBarLayoutMetrics widens tiles for captured widgets and live AX metrics")
    func barwiseBarMetricsSupportsWideWidgetsAndLiveText() {
        let cfg = CoreBridge().defaultBarwiseBarConfig()
        let plainItem = BarwiseBarItem(
            id: "app:com.example.plain::0",
            target: .app(id: "com.example.plain"),
            title: "Plain",
            subtitle: "com.example.plain",
            section: .hidden
        )
        let liveMetricItem = BarwiseBarItem(
            id: "app:com.tunabellysoftware.tgpro::0",
            target: .app(id: "com.tunabellysoftware.tgpro"),
            title: "TG Pro",
            subtitle: "com.tunabellysoftware.tgpro",
            section: .hidden,
            liveText: "60°C"
        )
        let plainW = BarwiseBarLayoutMetrics.tileWidth(for: plainItem, config: cfg)
        let capturedWideW = BarwiseBarLayoutMetrics.tileWidth(
            for: plainItem,
            config: cfg,
            capturedContentWidthPt: 55.0
        )
        let liveMetricW = BarwiseBarLayoutMetrics.tileWidth(for: liveMetricItem, config: cfg)

        #expect(capturedWideW > plainW + 20.0)
        #expect(liveMetricW > plainW + 15.0)
    }

    @Test("Barwise Bar in At Cursor mode locks initial cursor X while open and resets after close")
    @MainActor
    func atCursorLocksInitialPositionWhileOpen() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("barwise-atcursor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        final class MutableCursorScreenProvider: ScreenProviding, @unchecked Sendable {
            var mouseLocation: BarwisePoint = BarwisePoint(x: 420, y: 15)
            func activeDisplayGeometry() -> DisplayMenuBarGeometry {
                DisplayMenuBarGeometry(
                    displayId: "main",
                    screenBounds: BarwiseRect(x: 0, y: 0, width: 1512, height: 982),
                    menuBarHeight: 33,
                    notchRect: nil,
                    isFullscreenHidden: false
                )
            }
            func displayGeometry(containing point: BarwisePoint) -> DisplayMenuBarGeometry {
                activeDisplayGeometry()
            }
            func allDisplayGeometries() -> [DisplayMenuBarGeometry] {
                [activeDisplayGeometry()]
            }
            func anchorStatusItemFrame() -> BarwiseRect? { nil }
            func currentMouseLocation() -> BarwisePoint { mouseLocation }
        }

        let visibility = VisibilityCoordinator(
            backend: SettingsNoopVisibilityBackend(),
            accessibility: SettingsNoopAccessibility(),
            clock: MockClock(),
            configPath: dir.appendingPathComponent("layout.json").path,
            journalPath: dir.appendingPathComponent("journal.json").path
        )
        visibility.start()
        var barCfg = visibility.config.barwiseBar
        barCfg.position = BarwiseBarPosition.atCursor
        try visibility.updateBarwiseBarConfig(barCfg)

        let screens = MutableCursorScreenProvider()
        let coordinator = SecondaryBarCoordinator(
            visibility: visibility,
            accessibility: SettingsNoopAccessibility(),
            screens: screens,
            clock: MockClock()
        )

        // Open at x = 420
        screens.mouseLocation = BarwisePoint(x: 420, y: 15)
        visibility.dispatch(.clickReveal(includeAlwaysHidden: false))
        coordinator.syncFromVisibility()
        let initialFrame = try #require(coordinator.panelFrame)

        // Move mouse across the screen to x = 1100 and re-sync (simulating 1.5s live refresh).
        // The floating bar MUST NOT follow/chase the cursor while already open.
        screens.mouseLocation = BarwisePoint(x: 1100, y: 200)
        coordinator.syncFromVisibility()
        let afterMoveFrame = try #require(coordinator.panelFrame)
        #expect(abs(afterMoveFrame.x - initialFrame.x) < 0.01)

        // Close and reopen at x = 1100 -> NOW it opens cleanly at the new cursor position.
        visibility.dispatch(.conceal)
        coordinator.syncFromVisibility()
        #expect(!coordinator.isPanelVisible)

        visibility.dispatch(.clickReveal(includeAlwaysHidden: false))
        coordinator.syncFromVisibility()
        let reopenedFrame = try #require(coordinator.panelFrame)
        #expect(reopenedFrame.x > initialFrame.x + 300.0)
    }
}
