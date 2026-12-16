import AppKit
import BarwiseKit
import Foundation
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "com.barwise.app", category: "lifecycle")
    private let coreBridge = CoreBridge()
    private let fileAccessManager = FileAccessManager()
    private let accessibilityBridge = AccessibilityBridge()
    private let workspaceObserver = SystemWorkspaceObserver()
    private let presentationSignalProvider = SystemPresentationSignalProvider()
    private let globalEventMonitor = GlobalEventTapMonitor()
    private let hotkeyManager = CarbonHotkeyManager()
    private let signalHandler = TerminationSignalHandler()
    private let appearanceObserver = SystemAppearanceObserver()
    private let loginItemManager = SystemLoginItemManager()
    private let onboardingStore = UserDefaultsOnboardingStore()
    private let powerSessionObserver = SystemPowerSessionObserver()
    private let menuBarImageCapture = MenuBarImageCaptureService()

    private let plistProbeController = PlistProbeController()
    private let overlayProbeController = OverlayProbeController()

    private var screenProvider: ScreenGeometryProvider?
    private var permissionHealthCoordinator: PermissionHealthCoordinator?
    private var visibilityCoordinator: VisibilityCoordinator?
    private var frontmostCoordinator: FrontmostAppCoordinator?
    private var presentationCoordinator: PresentationCoordinator?
    private var overlayCoordinator: OverlayCoordinator?
    private var menuBarSpacingCoordinator: MenuBarSpacingCoordinator?

    private var secondaryBarCoordinator: SecondaryBarCoordinator?
    private var itemInvocationCoordinator: ItemInvocationCoordinator?
    private var hoverClickController: HoverClickController?
    private var dragDropCoordinator: DragDropCoordinator?
    private var searchCoordinator: SearchCoordinator?

    private var secondaryBarPanelController: SecondaryBarPanelController?
    private var dragDropOverlayController: DragDropOverlayController?
    private var searchPaletteController: SearchPaletteController?
    private var menuBarOverlayController: MenuBarOverlayController?
    private var menuBarSeparatorController: MenuBarSeparatorController?
    private var settingsWindowController: BarwiseSettingsWindowController?
    private var onboardingWindowController: GuidedOnboardingWindowController?
    private var updateController: SparkleUpdaterController?

    private var statusItem: NSStatusItem?
    private var lastStatusIconKey: String = ""
    private var wasHoveringAnchorIcon = false
    private var wasSecondaryBarVisible = false
    private var wasSearchPaletteVisible = false
    private var previousFrontmostBundleID: String?
    private var isPresentingEmptySpaceMenu = false
    private var emptySpaceMenuAnchorPanel: NSPanel?
    private var workspaceLifecycleObservers: [NSObjectProtocol] = []
    private var hasPerformedCleanShutdown = false
    private var wakeRecoveryTask: Task<Void, Never>?
    private var startupCaptureTask: Task<Void, Never>?
    private var liveVisualRefreshTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installStandardMainMenu()
        let health = coreBridge.health()
        logger.info("Barwise v\(health.version, privacy: .public) launched (macOS 27 — Onboarding, Visual Layout Editor, Styling & Hardening)")

        let supportDir = Self.applicationSupportDirectory()
        let configPath = supportDir.appendingPathComponent("layout-state.json").path
        let journalPath = supportDir.appendingPathComponent("recovery-journal.json").path
        let appearancePath = supportDir.appendingPathComponent("appearance-state.json").path
        let spacingBaselinePath = supportDir.appendingPathComponent("spacing-baseline.json").path

        let screens = ScreenGeometryProvider(anchorFrameProvider: { [weak self] in
            if Thread.isMainThread {
                return MainActor.assumeIsolated { self?.currentAnchorFrameTopLeft() }
            }
            return DispatchQueue.main.sync {
                MainActor.assumeIsolated { self?.currentAnchorFrameTopLeft() }
            }
        })
        screenProvider = screens

        let backend = SystemSwitchVisibilityBackend(
            core: coreBridge,
            fileAccess: fileAccessManager
        )
        let visibility = VisibilityCoordinator(
            core: coreBridge,
            backend: backend,
            accessibility: accessibilityBridge,
            clock: SystemClock(),
            configPath: configPath,
            journalPath: journalPath
        )
        let frontmost = FrontmostAppCoordinator(
            workspace: workspaceObserver,
            visibility: visibility,
            clock: SystemClock()
        )
        let presentation = PresentationCoordinator(
            signalProvider: presentationSignalProvider,
            visibility: visibility
        )
        let overlay = OverlayCoordinator(
            core: coreBridge,
            visibility: visibility,
            accessibility: accessibilityBridge,
            screens: screens,
            appearanceObserver: appearanceObserver,
            appearancePath: appearancePath
        )
        let spacingBackend = SystemMenuBarSpacingBackend()
        let spacing = MenuBarSpacingCoordinator(
            core: coreBridge,
            visibility: visibility,
            backend: spacingBackend,
            baselinePath: spacingBaselinePath
        )

        let nameResolver: (String) -> String = { appID in
            AppMetadataResolver.displayName(forAppID: appID)
        }
        let secondaryBar = SecondaryBarCoordinator(
            visibility: visibility,
            accessibility: accessibilityBridge,
            screens: screens,
            clock: SystemClock(),
            appDisplayNameProvider: nameResolver
        )
        let invocation = ItemInvocationCoordinator(
            visibility: visibility,
            accessibility: accessibilityBridge,
            windowList: screens,
            screens: screens,
            clock: SystemClock()
        )
        let hoverClick = HoverClickController(
            visibility: visibility,
            accessibility: accessibilityBridge,
            screens: screens,
            clock: SystemClock()
        )
        let dragDrop = DragDropCoordinator(
            visibility: visibility,
            accessibility: accessibilityBridge,
            windowList: screens,
            screens: screens,
            clock: SystemClock(),
            appDisplayNameProvider: nameResolver
        )
        let search = SearchCoordinator(
            visibility: visibility,
            accessibility: accessibilityBridge,
            invocation: invocation,
            appDisplayNameProvider: nameResolver
        )

        let barPanel = SecondaryBarPanelController(
            coordinator: secondaryBar,
            invocation: invocation,
            visibility: visibility,
            dragDrop: dragDrop,
            imageCapture: menuBarImageCapture
        )
        let dragOverlay = DragDropOverlayController(
            coordinator: dragDrop,
            screens: screens
        )
        let searchPalette = SearchPaletteController(
            coordinator: search,
            screens: screens
        )
        let menuBarOverlays = MenuBarOverlayController(coordinator: overlay)
        let menuBarSeparators = MenuBarSeparatorController(core: coreBridge)
        let permissionHealth = PermissionHealthCoordinator(
            accessibility: accessibilityBridge,
            fileAccess: fileAccessManager,
            onboardingStore: onboardingStore,
            macOSVersion: MacOSVersion.current
        )
        let updater = SparkleUpdaterController(fallbackVersion: health.version)
        let settingsWindow = BarwiseSettingsWindowController(
            visibility: visibility,
            presentation: presentation,
            overlay: overlay,
            spacing: spacing,
            permissionHealth: permissionHealth,
            loginItemManager: loginItemManager,
            updateChecker: updater,
            screenProvider: screens,
            fileAccess: fileAccessManager,
            accessibility: accessibilityBridge
        )
        let onboardingWindow = GuidedOnboardingWindowController(
            permissionHealth: permissionHealth,
            accessibility: accessibilityBridge,
            core: coreBridge
        )

        permissionHealthCoordinator = permissionHealth
        visibilityCoordinator = visibility
        frontmostCoordinator = frontmost
        presentationCoordinator = presentation
        overlayCoordinator = overlay
        menuBarSpacingCoordinator = spacing
        secondaryBarCoordinator = secondaryBar
        itemInvocationCoordinator = invocation
        hoverClickController = hoverClick
        dragDropCoordinator = dragDrop
        searchCoordinator = search
        secondaryBarPanelController = barPanel
        dragDropOverlayController = dragOverlay
        searchPaletteController = searchPalette
        menuBarOverlayController = menuBarOverlays
        menuBarSeparatorController = menuBarSeparators
        settingsWindowController = settingsWindow
        onboardingWindowController = onboardingWindow
        updateController = updater

        updater.onWillRelaunchForUpdate = { [weak self] in
            self?.performCleanShutdown()
        }
        updater.isPresentationModeActive = { [weak self] in
            self?.presentationCoordinator?.isPresentationActive ?? false
        }

        // Wire reactive bridges cleanly
        secondaryBar.itemContentWidthProvider = { [weak self] item in
            guard let self, let iconSize = self.visibilityCoordinator?.config.barwiseBar.iconSizePt else {
                return nil
            }
            return self.menuBarImageCapture.displayWidthPt(for: item, iconSizePt: iconSize)
        }
        secondaryBar.runningBundleIDsProvider = {
            Self.currentRunningBundleIDs()
        }
        search.runningBundleIDsProvider = {
            Self.currentRunningBundleIDs()
        }
        menuBarImageCapture.onVisualsUpdated = { [weak self] in
            guard let self else { return }
            if self.secondaryBarCoordinator?.isPanelVisible == true {
                self.secondaryBarCoordinator?.syncFromVisibility()
            }
        }
        settingsWindow.onVisibilityChanged = { [weak self] isOpening in
            if isOpening {
                self?.syncActivationPolicy(expectingVisibleWindow: true)
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.syncActivationPolicy(expectingVisibleWindow: false)
                }
            }
        }
        onboardingWindow.onVisibilityChanged = { [weak self] isOpening in
            if isOpening {
                self?.syncActivationPolicy(expectingVisibleWindow: true)
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.syncActivationPolicy(expectingVisibleWindow: false)
                }
            }
        }
        secondaryBar.onPresentationChanged = { [weak self] in
            guard let self else { return }
            let nowVisible = self.secondaryBarCoordinator?.isPanelVisible == true
            if nowVisible {
                self.cancelStartupCaptureIfActive()
            }
            self.secondaryBarPanelController?.syncPanel()
            self.syncGlobalEventTapDemand()
            self.syncEscapeDismissHotkey()
            if nowVisible && !self.wasSecondaryBarVisible {
                self.startOpenBarFreshnessRefreshLoop()
            } else if !nowVisible && self.wasSecondaryBarVisible {
                self.cancelLiveVisualRefreshIfActive()
            }
            self.wasSecondaryBarVisible = nowVisible
        }
        secondaryBar.onSettingsPreviewPinnedChanged = { [weak self] pinned in
            self?.settingsWindowController?.model.syncBarwiseBarPreviewPinned(pinned)
        }
        invocation.onPresentMirroredMenu = { [weak self, weak barPanel] barItem, entries, anchorPoint in
            self?.cancelLiveVisualRefreshIfActive()
            barPanel?.presentMirroredMenu(for: barItem, entries: entries, at: anchorPoint)
        }
        let invocationLogger = Logger(subsystem: "com.barwise.app", category: "invocation")
        invocation.onDiagnosticLog = { message in
            invocationLogger.info("\(message, privacy: .public)")
        }
        invocation.onBeforeTransientClick = { [weak self] barItem, axItem in
            guard let self else { return }
            self.cancelLiveVisualRefreshIfActive()
            await self.captureAuthoritativeMenuBarAgentItem(barItem: barItem, axItem: axItem)
        }
        invocation.onBeforeTransientRehide = { [weak self] barItem, axItem in
            guard let self else { return }
            await self.captureAuthoritativeMenuBarAgentItem(barItem: barItem, axItem: axItem)
        }
        invocation.onAfterMirroredMenuAction = { [weak self] barItem in
            guard let self, case .app = barItem.target else { return }
            self.scheduleTargetedHiddenAppRefresh(for: barItem.target, delayMs: 280)
        }
        hoverClick.isPointerOverBarwiseBar = { [weak barPanel, weak screens] in
            guard let barPanel, let screens else { return false }
            return barPanel.containsTopLeftPoint(screens.currentMouseLocation())
        }
        hoverClick.onRequestContextMenu = { [weak self] request in
            self?.presentManagementMenuAtEmptySpace(request)
        }
        hoverClick.onCancelActiveTransientReveal = { [weak self] in
            self?.itemInvocationCoordinator?.cancelActiveTransientReveal()
        }
        dragDrop.barwiseBarFrameProvider = { [weak barPanel] in
            barPanel?.currentTopLeftFrame
        }
        dragDrop.barwiseBarItemsProvider = { [weak secondaryBar] in
            secondaryBar?.items ?? []
        }
        dragDrop.barwiseBarEntriesProvider = { [weak secondaryBar] in
            secondaryBar?.entries ?? []
        }
        dragDrop.onDragStateChanged = { [weak self] in
            self?.dragDropOverlayController?.syncOverlays()
            self?.secondaryBarPanelController?.syncDragFeedback()
            self?.syncGlobalEventTapDemand()
            self?.syncEscapeDismissHotkey()
        }
        search.onStateChanged = { [weak self] in
            guard let self else { return }
            self.searchPaletteController?.syncPalette()
            let nowVisible = self.searchCoordinator?.isVisible ?? false
            if nowVisible && !self.wasSearchPaletteVisible {
                self.accessibilityBridge.scheduleBackgroundSnapshotRefresh()
            }
            self.wasSearchPaletteVisible = nowVisible
        }
        settingsWindow.model.onOpenSetupAssistant = { [weak self] step in
            self?.onboardingWindowController?.show(initialStep: step)
        }
        settingsWindow.model.onExportDiagnosticReport = { [weak self] in
            self?.exportDiagnosticReport(nil)
        }
        settingsWindow.model.onOpenQuickSearch = { [weak search] in
            search?.open()
        }
        settingsWindow.model.onRebuildBoundsCache = { [weak self] in
            self?.accessibilityBridge.scheduleBackgroundSnapshotRefresh()
        }
        settingsWindow.model.onHotkeysChanged = { [weak self] in
            self?.registerConfiguredHotkeys()
        }
        settingsWindow.model.onOpenOverlayProbeHUD = { [weak self] in
            self?.overlayProbeController.toggleHUD()
        }
        settingsWindow.model.onExportSanitizedPlists = { [weak self] in
            self?.plistProbeController.runProbe()
        }
        settingsWindow.model.onRunUniFFIRoundTrip = { [weak self] in
            self?.runRoundTripCheck(nil)
        }
        settingsWindow.model.onCopyLogCommand = { [weak self] in
            self?.copyLogCommand(nil)
        }
        settingsWindow.model.onRelaunchBarwise = { [weak self] in
            self?.relaunchApplicationCleanly()
        }
        settingsWindow.model.onPreviewLiveBarwiseBarSpacing = { [weak self] preview in
            self?.secondaryBarCoordinator?.setLiveSpacingPreview(preview)
        }
        settingsWindow.model.onSetBarwiseBarPreviewPinned = { [weak self] pinned in
            self?.secondaryBarCoordinator?.setSettingsPreviewPinned(pinned)
        }
        settingsWindow.model.onRequestScreenRecording = { [weak self] in
            guard let self else { return false }
            let granted = self.menuBarImageCapture.requestScreenRecordingAccess()
            if granted {
                self.captureVisibleMenuBarItems(force: true)
            } else {
                SystemSettingsOpener.openScreenRecordingSettings()
            }
            return granted
        }
        settingsWindow.model.onCaptureVisibleWidgetsNow = { [weak self] onResult in
            guard let self else {
                onResult(0)
                return
            }
            self.menuBarImageCapture.clearEmptyProbeCooldowns()
            self.captureVisibleMenuBarItems(force: true) { visibleCount in
                onResult(visibleCount)
                self.refreshAllHiddenAppVisualsInBackground(staleThresholdSeconds: 0)
            }
        }
        settingsWindow.model.onCaptureBeforeHide = { [weak self] proceed in
            guard let self else {
                proceed()
                return
            }
            self.captureVisibleMenuBarItems(force: true) { _ in
                proceed()
            }
        }
        hotkeyManager.setOnRegistrationStatusChanged { [weak self] statuses in
            Task { @MainActor [weak self] in
                self?.settingsWindowController?.model.updateHotkeyRegistrationStatuses(statuses)
            }
        }

        onboardingWindow.model.onRequestAccessibility = { [weak self] in
            guard let self else { return }
            let trusted = self.accessibilityBridge.isTrusted(prompt: true)
            self.syncGlobalEventTapDemand()
            if trusted {
                self.hoverClickController?.rebuildBoundsCache()
                self.dragDropCoordinator?.rebuildVisibleItemCache()
            }
            self.refreshPermissionHealthAndUI()
        }
        onboardingWindow.model.onOpenAccessibilitySettings = {
            SystemSettingsOpener.openProtectionOverrideOrAccessibilitySettings()
        }
        onboardingWindow.model.onGrantPlistTarget = { [weak self] target in
            guard let self else { return }
            _ = self.fileAccessManager.grantInteractive(for: target)
            self.visibilityCoordinator?.refreshAndReconcile()
            self.refreshPermissionHealthAndUI()
        }
        onboardingWindow.model.onRefreshState = { [weak self] in
            self?.accessibilityBridge.recheckTrustAndAttachIfNeeded()
            self?.visibilityCoordinator?.refreshAndReconcile()
            self?.refreshPermissionHealthAndUI()
        }
        onboardingWindow.model.onFinishAndOpenSettings = { [weak self] in
            self?.onboardingWindowController?.close(markCompleted: true)
            self?.settingsWindowController?.showOrFocus(pane: .general)
        }
        onboardingWindow.model.onClose = { [weak self] markCompleted in
            guard let self else { return }
            if markCompleted {
                self.permissionHealthCoordinator?.markOnboardingCompleted()
            }
            self.refreshPermissionHealthAndUI()
        }

        permissionHealth.onHealthChanged = { [weak self] snapshot in
            guard let self else { return }
            self.logger.info("Permission health updated: \(snapshot.isHealthy ? "Healthy (3/3)" : snapshot.degradedBannerTitle, privacy: .public)")
            self.refreshStatusIcon()
            self.settingsWindowController?.scheduleSyncFromCoordinators(refreshSystemHealth: true)
            if self.onboardingWindowController?.isVisible == true {
                self.onboardingWindowController?.model.refreshLiveChecks()
            }
        }

        accessibilityBridge.setOnTrustStateChanged { [weak self] trusted in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncGlobalEventTapDemand()
                if trusted {
                    self.hoverClickController?.rebuildBoundsCache()
                    self.dragDropCoordinator?.rebuildVisibleItemCache()
                }
                self.refreshPermissionHealthAndUI()
            }
        }

        powerSessionObserver.startObserving(
            onWillSleepOrLock: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleWillSleepOrLock()
                }
            },
            onDidWakeOrUnlock: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleDidWakeOrUnlock()
                }
            }
        )

        overlay.onOverlaysChanged = { [weak menuBarOverlays] in
            menuBarOverlays?.syncOverlays()
        }
        overlay.onBarwiseBarThemeChanged = { [weak barPanel, weak overlay] in
            guard let overlay else { return }
            barPanel?.applyResolvedTheme(overlay.resolvedBarwiseBarStyle)
        }
        overlay.onAppearanceStateChanged = { [weak self] in
            self?.settingsWindowController?.scheduleSyncFromCoordinators(refreshSystemHealth: false)
        }
        spacing.onStateChanged = { [weak self] in
            self?.settingsWindowController?.scheduleSyncFromCoordinators(refreshSystemHealth: false)
        }
        frontmost.onFrontmostAppChanged = { [weak self] newBundleID in
            guard let self else { return }
            let departedBundleID = self.previousFrontmostBundleID
            self.previousFrontmostBundleID = newBundleID
            if let departed = departedBundleID,
               departed != newBundleID,
               departed != "com.barwise.app",
               let visibility = self.visibilityCoordinator,
               visibility.effectiveSection(for: .app(id: departed)) != .visible
            {
                // User just switched away from a hidden app's main/settings window (e.g., Windscribe,
                // AlDente, Stats, Amphetamine) — silently refresh its menu bar icon/widget!
                self.scheduleTargetedHiddenAppRefresh(for: .app(id: departed), delayMs: 260)
            }
            var needsAXRefresh = false
            if self.overlayCoordinator?.config.menuBarStylingEnabled == true {
                // Re-evaluate full-screen space state and refresh AX menu frames for Split Pills.
                self.overlayCoordinator?.scheduleSpaceTransitionRecompute()
                if self.overlayCoordinator?.activeMenuBarStyle.shape == .split {
                    needsAXRefresh = true
                }
            }
            let isSuppressed = self.visibilityCoordinator?.engineState.isPaused == true
                || self.presentationCoordinator?.isPresentationActive == true
            if !isSuppressed && self.accessibilityBridge.isTrusted(prompt: false) {
                // Keep cached frontmost app menu frames fresh for always-on empty-space right-click
                // and any enabled empty-space click/hover triggers.
                needsAXRefresh = true
            }
            if needsAXRefresh {
                self.accessibilityBridge.scheduleBackgroundSnapshotRefresh()
            }
        }

        // Background AX snapshot updates refresh UI & cached bounds instantaneously on @MainActor (M-017).
        accessibilityBridge.setOnSnapshotUpdated { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.hoverClickController?.rebuildBoundsCache()
                self.dragDropCoordinator?.rebuildVisibleItemCache()
                self.captureVisibleMenuBarItems(force: false)
                if self.secondaryBarCoordinator?.isPanelVisible == true {
                    self.secondaryBarCoordinator?.syncFromVisibility()
                }
                if self.searchCoordinator?.isVisible == true {
                    self.searchCoordinator?.rebuildIndexAndSearch()
                }
                if self.settingsWindowController?.isVisible == true {
                    self.settingsWindowController?.scheduleSyncFromCoordinators(refreshSystemHealth: false)
                }
                if self.overlayCoordinator?.config.menuBarStylingEnabled == true,
                   self.overlayCoordinator?.activeMenuBarStyle.shape == .split
                {
                    self.overlayCoordinator?.recompute()
                }
            }
        }

        visibility.onExternalLayoutChanged = { [weak self] in
            self?.accessibilityBridge.scheduleBackgroundSnapshotRefresh()
        }

        visibility.onVisibilityMutated = { [weak self] in
            // Refresh background AX snapshot ~350ms after patching switches so the 1.5s stall check
            // inspects fresh post-hide coordinates rather than stale pre-hide cache.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.accessibilityBridge.scheduleBackgroundSnapshotRefresh()
            }
        }

        visibility.onStateDidChange = { [weak self] in
            guard let self else { return }
            let isSuppressed = self.visibilityCoordinator?.engineState.isPaused == true
                || self.presentationCoordinator?.isPresentationActive == true
            if isSuppressed {
                self.wasHoveringAnchorIcon = false
                self.searchCoordinator?.dismiss()
            }
            self.syncStatusItemVisibility()
            self.refreshStatusIcon()
            self.syncTopMenuBarSeparators()
            self.syncPriorityBundleIDs()
            self.hoverClickController?.rebuildBoundsCache()
            self.secondaryBarCoordinator?.syncFromVisibility()
            self.overlayCoordinator?.recompute()
            self.syncGlobalEventTapDemand()
            self.settingsWindowController?.scheduleSyncFromCoordinators(refreshSystemHealth: false)
            if self.visibilityCoordinator?.transientRevealTarget != nil {
                // During transient reveal, refresh background AX snapshot so the newly revealed frame is found fast.
                self.accessibilityBridge.scheduleBackgroundSnapshotRefresh()
            }
        }

        // Install SIGTERM/SIGINT clean-restore handlers before starting mutations (P1-12)
        signalHandler.install { [weak self] in
            self?.performCleanShutdown()
        }

        overlayProbeController.onProbeActiveChange = { [weak self] _ in
            self?.refreshStatusIcon()
        }

        let isScreenRecordingGrantedAtLaunch = menuBarImageCapture.isScreenRecordingGranted
        let isAXTrustedAtLaunch = accessibilityBridge.isTrusted(prompt: false)
        let shouldPreCaptureBeforeInitialHide = isScreenRecordingGrantedAtLaunch && isAXTrustedAtLaunch
        logger.info(
            "Launch widget pre-capture check: screenRecording=\(isScreenRecordingGrantedAtLaunch, privacy: .public), axTrusted=\(isAXTrustedAtLaunch, privacy: .public), bundle=\(Bundle.main.bundleURL.path, privacy: .public)"
        )

        visibility.start(deferInitialReconcile: shouldPreCaptureBeforeInitialHide)
        syncStatusItemVisibility()
        frontmost.start()
        presentation.start()
        overlay.start()
        spacing.start()
        barPanel.applyResolvedTheme(overlay.resolvedBarwiseBarStyle)
        syncTopMenuBarSeparators()
        syncPriorityBundleIDs()

        if shouldPreCaptureBeforeInitialHide {
            startStartupWidgetPreCaptureSequence()
        } else {
            accessibilityBridge.scheduleBackgroundSnapshotRefresh()
        }
        registerConfiguredHotkeys()
        startGlobalPointerMonitoring()
        startObservingAppLaunchAndTerminate()
        syncGlobalEventTapDemand()
        syncEscapeDismissHotkey()

        let launchHealth = permissionHealth.refresh()
        refreshStatusIcon()
        if launchHealth.shouldAutoPresentOnboardingOnLaunch {
            logger.info("First launch with missing permissions detected; presenting Guided Setup Assistant")
            onboardingWindow.show(initialStep: .welcome)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindowController?.showOrFocus()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        logger.info("Barwise terminating cleanly")
        performCleanShutdown()
    }

    private func performCleanShutdown() {
        guard !hasPerformedCleanShutdown else { return }
        hasPerformedCleanShutdown = true
        stopObservingAppLaunchAndTerminate()
        emptySpaceMenuAnchorPanel?.orderOut(nil)
        emptySpaceMenuAnchorPanel = nil
        startupCaptureTask?.cancel()
        startupCaptureTask = nil
        liveVisualRefreshTask?.cancel()
        liveVisualRefreshTask = nil
        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = nil
        onboardingWindowController?.close(markCompleted: false)
        settingsWindowController?.close()
        powerSessionObserver.stopObserving()
        hotkeyManager.unregisterAllHotkeys()
        globalEventMonitor.stopMonitoring()
        itemInvocationCoordinator?.cancelActiveTransientReveal()
        secondaryBarCoordinator?.stop()
        hoverClickController?.stop()
        dragDropCoordinator?.cancelAllDrags()
        secondaryBarPanelController?.closePanel()
        dragDropOverlayController?.closeAll()
        searchPaletteController?.closePalette()
        menuBarOverlayController?.closeAllOverlays()
        menuBarSeparatorController?.removeAll()
        overlayCoordinator?.stop()
        overlayProbeController.closeAllOverlays()
        presentationCoordinator?.stop()
        frontmostCoordinator?.stop()
        visibilityCoordinator?.handleCleanQuit()
    }

    // MARK: - Sleep/Wake, Lock/Unlock & Live Permission Self-Healing (4.1 / 4.3)

    private func refreshPermissionHealthAndUI() {
        _ = permissionHealthCoordinator?.refresh()
        refreshStatusIcon()
        settingsWindowController?.scheduleSyncFromCoordinators(refreshSystemHealth: true)
        if onboardingWindowController?.isVisible == true {
            onboardingWindowController?.model.refreshLiveChecks()
        }
    }

    private func syncTopMenuBarSeparators() {
        guard let visibility = visibilityCoordinator,
              let controller = menuBarSeparatorController
        else {
            return
        }
        let presentationActive = coreBridge.isPresentationActive(
            state: visibility.engineState,
            config: visibility.config
        )
        let shouldHideAll = visibility.engineState.isPaused || presentationActive
        let didMutateMembership = controller.sync(
            separators: visibility.config.separators,
            shouldHideAll: shouldHideAll
        )
        if didMutateMembership {
            // Allow MenuBarAgent to persist the new `barwise-sep-*` slot in TrailingItemPreferredPositions,
            // then refresh positions + AX snapshot so the Layout Editor sees the draggable slot right away.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.visibilityCoordinator?.refreshAndReconcile()
                self?.accessibilityBridge.scheduleBackgroundSnapshotRefresh()
            }
        }
    }

    private func handleWillSleepOrLock() {
        cancelStartupCaptureIfActive()
        cancelLiveVisualRefreshIfActive()
        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = nil
        dragDropCoordinator?.cancelAllDrags()
        searchCoordinator?.dismiss()
        secondaryBarCoordinator?.handleEscape()
    }

    private func handleDidWakeOrUnlock() {
        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.logger.info("Running wake/unlock self-healing pass")
            self.accessibilityBridge.recheckTrustAndAttachIfNeeded()
            self.syncGlobalEventTapDemand()
            self.globalEventMonitor.ensureTapActive()
            self.refreshPermissionHealthAndUI()
            self.accessibilityBridge.scheduleBackgroundSnapshotRefresh()
            self.visibilityCoordinator?.refreshAndReconcile()
            self.overlayCoordinator?.scheduleSpaceTransitionRecompute()
        }
    }

    // MARK: - Global Hotkeys & Passive Pointer Monitoring

    private func registerConfiguredHotkeys() {
        guard let visibility = visibilityCoordinator else { return }
        hotkeyManager.registerHotkeys(visibility.config.hotkeys) { [weak self] action in
            Task { @MainActor [weak self] in
                self?.handleHotkeyAction(action)
            }
        }
    }

    private func handleHotkeyAction(_ action: HotkeyAction) {
        cancelStartupCaptureIfActive()
        cancelLiveVisualRefreshIfActive()
        itemInvocationCoordinator?.cancelActiveTransientReveal()
        switch action {
        case .toggleReveal:
            visibilityCoordinator?.dispatch(.hotkeyReveal(includeAlwaysHidden: false))
        case .toggleRevealAlwaysHidden:
            visibilityCoordinator?.dispatch(.hotkeyReveal(includeAlwaysHidden: true))
        case .quickSearch:
            guard visibilityCoordinator?.engineState.isPaused != true,
                  presentationCoordinator?.isPresentationActive != true
            else {
                return
            }
            searchCoordinator?.toggle()
        case .togglePresentationMode:
            presentationCoordinator?.toggleManualPresentation()
        }
    }

    private func startGlobalPointerMonitoring() {
        globalEventMonitor.startMonitoring { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleGlobalPointerEvent(event)
            }
        }
    }

    private func cancelLiveVisualRefreshIfActive() {
        guard liveVisualRefreshTask != nil else { return }
        liveVisualRefreshTask?.cancel()
        liveVisualRefreshTask = nil
        if let visibility = visibilityCoordinator, !visibility.startupCaptureRevealTargets.isEmpty {
            visibility.setStartupCaptureRevealTargets([])
        }
    }

    private func captureAuthoritativeMenuBarAgentItem(barItem: BarwiseBarItem, axItem: AXMenuBarItemInfo) async {
        guard menuBarImageCapture.isScreenRecordingGranted else { return }
        let drawn = accessibilityBridge.liveMenuBarAgentDrawnItems()
        let authoritative: AXMenuBarItemInfo? = drawn
            .filter { $0.bundleID == axItem.bundleID }
            .min { a, b in
                guard let targetFrame = axItem.frame, let fa = a.frame, let fb = b.frame else {
                    return a.itemIndex < b.itemIndex
                }
                return abs(fa.x - targetFrame.x) < abs(fb.x - targetFrame.x)
            }
        guard let itemToCapture = authoritative else { return }
        _ = await menuBarImageCapture.captureSingleItemNow(
            axItem: itemToCapture,
            positionKey: barItem.positionKey
        )
    }

    /// Silently refreshes a single hidden app's live menu bar icon/widget (e.g., right after toggling
    /// Amphetamine via mirrored menu, switching away from Windscribe's window, or launching an app).
    private func scheduleTargetedHiddenAppRefresh(for target: VisibilityTarget, delayMs: UInt64) {
        guard menuBarImageCapture.isScreenRecordingGranted,
              accessibilityBridge.isTrusted(prompt: false),
              case .app(let appID) = target,
              !coreBridge.isProtectedAppID(appID),
              startupCaptureTask == nil
        else {
            return
        }
        cancelLiveVisualRefreshIfActive()
        liveVisualRefreshTask = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(Int64(delayMs)))
            }
            guard !Task.isCancelled,
                  let self,
                  let visibility = self.visibilityCoordinator,
                  !visibility.engineState.isPaused,
                  self.presentationCoordinator?.isPresentationActive != true,
                  visibility.transientRevealTarget == nil,
                  visibility.effectiveSection(for: target) != .visible
            else {
                return
            }
            let running = Self.currentRunningBundleIDs()
            let bundleIDs = self.bundleIDs(forAppTargetID: appID, in: visibility.discoveredApps)
            guard bundleIDs.contains(where: { running.contains($0) }) else {
                self.liveVisualRefreshTask = nil
                return
            }
            defer {
                self.liveVisualRefreshTask = nil
                if !visibility.startupCaptureRevealTargets.isEmpty {
                    visibility.setStartupCaptureRevealTargets([])
                }
            }
            visibility.setStartupCaptureRevealTargets([target])
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            let bundleSet = Set(bundleIDs)
            let liveDrawn = self.accessibilityBridge
                .liveMenuBarAgentDrawnItems()
                .filter { bundleSet.contains($0.bundleID) }
            if liveDrawn.isEmpty {
                self.menuBarImageCapture.recordEmptyProbe(forBundleIDs: bundleIDs)
            } else {
                _ = await self.menuBarImageCapture.captureBatchItemsNow(
                    axItems: liveDrawn,
                    preferredPositions: visibility.preferredPositions
                )
            }
        }
    }

    /// Keeps open Barwise Bar visuals fresh in near real time (wide live-metric widgets prioritized
    /// first, adaptive notch-safe batches, 15s refresh cadence ONLY while Barwise Bar is open;
    /// zero background work or top-bar activity while Barwise Bar is closed).
    private func startOpenBarFreshnessRefreshLoop() {
        guard menuBarImageCapture.isScreenRecordingGranted,
              accessibilityBridge.isTrusted(prompt: false)
        else {
            return
        }
        cancelLiveVisualRefreshIfActive()
        liveVisualRefreshTask = Task { @MainActor [weak self] in
            // Let Barwise Bar finish opening instantaneously (<1ms) before any background refresh.
            try? await Task.sleep(for: .milliseconds(120))
            while !Task.isCancelled {
                guard let self,
                      self.secondaryBarCoordinator?.isPanelVisible == true
                else {
                    break
                }
                await self.runHiddenVisualFreshnessPass(staleThresholdSeconds: 15.0, onlyWhileBarOpen: true)
                guard !Task.isCancelled, self.secondaryBarCoordinator?.isPanelVisible == true else {
                    break
                }
                try? await Task.sleep(for: .seconds(15))
            }
            self?.liveVisualRefreshTask = nil
        }
    }

    private func refreshAllHiddenAppVisualsInBackground(staleThresholdSeconds: TimeInterval) {
        guard menuBarImageCapture.isScreenRecordingGranted,
              accessibilityBridge.isTrusted(prompt: false)
        else {
            return
        }
        cancelLiveVisualRefreshIfActive()
        liveVisualRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runHiddenVisualFreshnessPass(
                staleThresholdSeconds: staleThresholdSeconds,
                onlyWhileBarOpen: false
            )
            self.liveVisualRefreshTask = nil
        }
    }

    private func runHiddenVisualFreshnessPass(
        staleThresholdSeconds: TimeInterval,
        onlyWhileBarOpen: Bool
    ) async {
        guard let visibility = visibilityCoordinator,
              !visibility.engineState.isPaused,
              presentationCoordinator?.isPresentationActive != true,
              visibility.transientRevealTarget == nil,
              !visibility.isInitialReconcileDeferred
        else {
            return
        }
        defer {
            if !visibility.startupCaptureRevealTargets.isEmpty {
                visibility.setStartupCaptureRevealTargets([])
            }
        }

        let runningBundleIDs = Self.currentRunningBundleIDs()
        let now = Date()
        struct RefreshCandidate {
            let targetID: String
            let bundleIDs: [String]
            let isWideMetric: Bool
            let ageSeconds: TimeInterval
        }

        var candidates: [RefreshCandidate] = []
        let includeAlwaysHidden = visibility.engineState.includeAlwaysHidden
        for entry in visibility.discoveredApps {
            guard let canonicalID = entry.key.canonicalID,
                  !coreBridge.isProtectedAppID(canonicalID)
            else {
                continue
            }
            let section = visibility.effectiveSection(for: .app(id: canonicalID))
            guard section == .hidden || (section == .alwaysHidden && (!onlyWhileBarOpen || includeAlwaysHidden)) else {
                continue
            }
            let allIDs = bundleIDs(forAppTargetID: canonicalID, in: [entry])
            guard allIDs.contains(where: { runningBundleIDs.contains($0) }) else { continue }
            if staleThresholdSeconds > 0, menuBarImageCapture.shouldSkipEmptyProbe(forBundleIDs: allIDs, now: now) {
                continue
            }
            let age = menuBarImageCapture.visualAgeSeconds(forBundleIDs: allIDs, now: now) ?? .infinity
            guard age >= staleThresholdSeconds else { continue }
            candidates.append(
                RefreshCandidate(
                    targetID: canonicalID,
                    bundleIDs: allIDs,
                    isWideMetric: menuBarImageCapture.isWideMetricVisual(forBundleIDs: allIDs),
                    ageSeconds: age
                )
            )
        }

        guard !candidates.isEmpty else { return }

        // Prioritize wide live-metric widgets (AlDente, Stats, TG Pro) first, then stalest items.
        candidates.sort { lhs, rhs in
            if lhs.isWideMetric != rhs.isWideMetric {
                return lhs.isWideMetric
            }
            return lhs.ageSeconds > rhs.ageSeconds
        }

        let currentDrawn = accessibilityBridge.liveMenuBarAgentDrawnItems()
        let leftmostDrawnX = currentDrawn.compactMap(\.frame?.x).min() ?? 1200.0
        let notchRightX: Double = {
            if let auxRight = NSScreen.main?.auxiliaryTopRightArea {
                return Double(auxRight.minX)
            }
            return 0.0
        }()
        let freeWidthPt = max(0.0, leftmostDrawnX - notchRightX)
        let batchSize: Int = freeWidthPt >= 190.0 ? 4 : (freeWidthPt >= 115.0 ? 2 : 1)

        var idx = 0
        while idx < candidates.count {
            guard !Task.isCancelled,
                  !visibility.engineState.isPaused,
                  presentationCoordinator?.isPresentationActive != true,
                  visibility.transientRevealTarget == nil,
                  (!onlyWhileBarOpen || secondaryBarCoordinator?.isPanelVisible == true)
            else {
                break
            }
            let end = min(idx + batchSize, candidates.count)
            let slice = candidates[idx..<end]
            idx = end

            let targets = Set(slice.map { VisibilityTarget.app(id: $0.targetID) })
            let batchBundles = Set(slice.flatMap(\.bundleIDs))

            visibility.setStartupCaptureRevealTargets(targets)
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { break }

            let liveDrawn = accessibilityBridge
                .liveMenuBarAgentDrawnItems()
                .filter { batchBundles.contains($0.bundleID) }
            let drawnBundleSet = Set(liveDrawn.map(\.bundleID))
            for item in slice where !item.bundleIDs.contains(where: { drawnBundleSet.contains($0) }) {
                menuBarImageCapture.recordEmptyProbe(forBundleIDs: item.bundleIDs)
            }
            if !liveDrawn.isEmpty {
                _ = await menuBarImageCapture.captureBatchItemsNow(
                    axItems: liveDrawn,
                    preferredPositions: visibility.preferredPositions
                )
            }
        }
        visibility.setStartupCaptureRevealTargets([])
    }

    private func bundleIDs(forAppTargetID appID: String, in apps: [TrackedAppEntry]) -> [String] {
        var result: [String] = [appID]
        if let entry = apps.first(where: { $0.key.canonicalID == appID }) {
            if let locID = entry.location?.canonicalID, !result.contains(locID) {
                result.append(locID)
            }
            for loc in entry.menuItemLocations {
                if let helper = loc.canonicalID, !result.contains(helper) {
                    result.append(helper)
                }
            }
        }
        return result
    }

    private func cancelStartupCaptureIfActive() {
        guard startupCaptureTask != nil else { return }
        startupCaptureTask?.cancel()
        startupCaptureTask = nil
        if let visibility = visibilityCoordinator {
            if visibility.isInitialReconcileDeferred {
                visibility.completeDeferredInitialReconcile()
            } else if !visibility.startupCaptureRevealTargets.isEmpty {
                visibility.setStartupCaptureRevealTargets([])
            }
        }
    }

    /// Runs a fast, bounded two-pass startup capture (strictly when Screen Recording + AX are already granted):
    /// 1. Pass 1 (before initial hide): captures all items already visible beside the notch (e.g., AlDente,
    ///    Amphetamine, WireGuard, Balance Lock, Stats, TG Pro) using a targeted high-priority AX scan.
    /// 2. Completes initial hiding so empty space opens beside the notch.
    /// 3. Pass 2 (only for running hidden apps that overflowed behind the notch in Pass 1): briefly reveals
    ///    tiny batches of up to 4 apps (~180ms each), captures their clean unselected widgets, and re-hides.
    private func startStartupWidgetPreCaptureSequence() {
        startupCaptureTask?.cancel()
        startupCaptureTask = Task { @MainActor [weak self] in
            guard let self, let visibility = self.visibilityCoordinator else { return }
            defer {
                self.startupCaptureTask = nil
                if visibility.isInitialReconcileDeferred {
                    visibility.completeDeferredInitialReconcile()
                } else if !visibility.startupCaptureRevealTargets.isEmpty {
                    visibility.setStartupCaptureRevealTargets([])
                }
            }

            // Pass 1: Read authoritative MenuBarAgent AXWindows drawn items (< 3ms, zero stale frames!)
            // BEFORE hiding configured hidden apps.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }

            let pass1Items = self.accessibilityBridge.liveMenuBarAgentDrawnItems()
            let pass1Captured = await self.menuBarImageCapture.captureBatchItemsNow(
                axItems: pass1Items,
                preferredPositions: visibility.preferredPositions
            )
            self.logger.info("Startup Pass 1 captured \(pass1Captured)/\(pass1Items.count) MenuBarAgent-drawn widgets before initial hide")

            // Apply initial hiding now — freeing up empty menu bar space beside the notch.
            visibility.completeDeferredInitialReconcile()
            guard !Task.isCancelled,
                  !visibility.engineState.isPaused,
                  self.presentationCoordinator?.isPresentationActive != true,
                  self.secondaryBarCoordinator?.isPanelVisible != true
            else {
                return
            }

            // Pass 2: Identify running hidden apps that still have no cached widget (because they
            // overflowed behind the notch during Pass 1) AND have a known menu bar slot.
            let runningBundleIDs = Set(
                NSWorkspace.shared.runningApplications.compactMap { app -> String? in
                    guard !app.isTerminated else { return nil }
                    return app.bundleIdentifier
                }
            )
            let positionBundleIDs = Set(
                visibility.preferredPositions.compactMap {
                    VisibilityCoordinator.extractBundleID(fromPositionKey: $0.key)
                }
            )

            struct OverflowCandidate {
                let targetID: String
                let bundleIDs: [String]
            }
            var overflowCandidates: [OverflowCandidate] = []
            for entry in visibility.discoveredApps {
                guard let canonicalID = entry.key.canonicalID,
                      !self.coreBridge.isProtectedAppID(canonicalID),
                      visibility.effectiveSection(for: .app(id: canonicalID)) != .visible
                else {
                    continue
                }
                var allIDs: [String] = [canonicalID]
                for loc in entry.menuItemLocations {
                    if let helper = loc.canonicalID, !allIDs.contains(helper) {
                        allIDs.append(helper)
                    }
                }
                guard !self.menuBarImageCapture.hasCachedVisual(forBundleIDs: allIDs) else {
                    continue
                }
                let isRunning = allIDs.contains(where: { runningBundleIDs.contains($0) })
                let hasMenuBarSlot = allIDs.contains(where: { positionBundleIDs.contains($0) })
                guard isRunning && hasMenuBarSlot else { continue }
                overflowCandidates.append(OverflowCandidate(targetID: canonicalID, bundleIDs: allIDs))
            }

            guard !overflowCandidates.isEmpty else {
                self.accessibilityBridge.scheduleBackgroundSnapshotRefresh()
                return
            }

            // Wait briefly for MenuBarAgent to finish hiding Pass 1 items so notch space is clear.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }

            // Measure actual free width right of the camera notch (from MenuBarAgent's live drawn items)
            // so we choose a batch size that NEVER overflows the notch!
            let postHideDrawn = self.accessibilityBridge.liveMenuBarAgentDrawnItems()
            let leftmostDrawnX = postHideDrawn.compactMap(\.frame?.x).min() ?? 1200.0
            let notchRightX: Double = {
                if let auxRight = NSScreen.main?.auxiliaryTopRightArea {
                    return Double(auxRight.minX)
                }
                return 0.0
            }()
            let freeWidthPt = max(0.0, leftmostDrawnX - notchRightX)
            let batchSize: Int = freeWidthPt >= 190.0 ? 4 : (freeWidthPt >= 115.0 ? 2 : 1)
            let cappedCandidates = Array(overflowCandidates.prefix(12))

            self.logger.info(
                "Startup Pass 2 starting: candidates=\(cappedCandidates.count), freeWidth=\(Int(freeWidthPt))pt, batchSize=\(batchSize)"
            )

            var totalPass2Captured = 0
            var index = 0
            while index < cappedCandidates.count {
                guard !Task.isCancelled,
                      !visibility.engineState.isPaused,
                      self.presentationCoordinator?.isPresentationActive != true,
                      self.secondaryBarCoordinator?.isPanelVisible != true,
                      visibility.transientRevealTarget == nil
                else {
                    break
                }
                let end = min(index + batchSize, cappedCandidates.count)
                let slice = cappedCandidates[index..<end]
                index = end

                let targets = Set(slice.map { VisibilityTarget.app(id: $0.targetID) })
                let batchBundleSet = Set(slice.flatMap(\.bundleIDs))

                visibility.setStartupCaptureRevealTargets(targets)
                try? await Task.sleep(for: .milliseconds(240))
                guard !Task.isCancelled else { break }

                // Read ONLY authoritative MenuBarAgent-drawn items belonging to this batch!
                let liveDrawn = self.accessibilityBridge
                    .liveMenuBarAgentDrawnItems()
                    .filter { batchBundleSet.contains($0.bundleID) }
                let count = await self.menuBarImageCapture.captureBatchItemsNow(
                    axItems: liveDrawn,
                    preferredPositions: visibility.preferredPositions
                )
                totalPass2Captured += count
            }

            visibility.setStartupCaptureRevealTargets([])
            self.logger.info(
                "Startup Pass 2 finished: captured \(totalPass2Captured) overflowed widgets across \(cappedCandidates.count) candidates"
            )
            self.accessibilityBridge.scheduleBackgroundSnapshotRefresh()
        }
    }

    private func syncPriorityBundleIDs() {
        guard let visibility = visibilityCoordinator else { return }
        var ids = Set<String>()
        for entry in visibility.discoveredApps {
            if let canonical = entry.key.canonicalID {
                ids.insert(canonical)
            }
            for loc in entry.menuItemLocations {
                if let helper = loc.canonicalID {
                    ids.insert(helper)
                }
            }
        }
        for pos in visibility.preferredPositions {
            if let bundleID = VisibilityCoordinator.extractBundleID(fromPositionKey: pos.key) {
                ids.insert(bundleID)
            }
        }
        accessibilityBridge.updatePriorityBundleIDs(ids)
    }

    private func captureVisibleMenuBarItems(
        force: Bool,
        onComplete: (@MainActor (Int) -> Void)? = nil
    ) {
        guard let visibility = visibilityCoordinator else {
            onComplete?(0)
            return
        }
        // Never capture while a transient reveal or startup capture batch is active —
        // transient reveals render selection highlight boxes and startup batches manage their own capture.
        if visibility.transientRevealTarget != nil || !visibility.startupCaptureRevealTargets.isEmpty {
            onComplete?(0)
            return
        }
        var hiddenAppIDs = Set<String>()
        for entry in visibility.discoveredApps where !entry.isAllowed {
            if let canonical = entry.key.canonicalID {
                hiddenAppIDs.insert(canonical)
            }
            for loc in entry.menuItemLocations {
                if let helper = loc.canonicalID {
                    hiddenAppIDs.insert(helper)
                }
            }
        }
        menuBarImageCapture.captureVisibleItemsIfPermitted(
            axItems: accessibilityBridge.liveMenuBarAgentDrawnItems(),
            hiddenAppIDs: hiddenAppIDs,
            preferredPositions: visibility.preferredPositions,
            force: force,
            onComplete: onComplete
        )
    }

    /// Shows Barwise in Command+Tab & Dock whenever Settings or Setup Assistant is open,
    /// and returns cleanly to `.accessory` once all standard windows close.
    private func syncActivationPolicy(expectingVisibleWindow: Bool = false) {
        let hasStandardWindow = expectingVisibleWindow
            || (settingsWindowController?.isVisible == true)
            || (onboardingWindowController?.isVisible == true)
        let targetPolicy: NSApplication.ActivationPolicy = hasStandardWindow ? .regular : .accessory
        if NSApp.activationPolicy() != targetPolicy {
            NSApp.setActivationPolicy(targetPolicy)
        }
        if hasStandardWindow {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func syncGlobalEventTapDemand() {
        let isPaused = visibilityCoordinator?.engineState.isPaused ?? false
        let isPresentationActive = presentationCoordinator?.isPresentationActive ?? false
        let config = visibilityCoordinator?.config
        let isBarVisible = secondaryBarCoordinator?.isPanelVisible ?? false
        let isDragActive = (dragDropCoordinator?.dragInSession != nil)
            || (dragDropCoordinator?.dragOutSession != nil)
        let isAnchorIconVisible = !(config?.hideMenuBarIcon ?? false)
        let input = EventTapPolicyInput(
            isAccessibilityTrusted: accessibilityBridge.isTrusted(prompt: false),
            isPaused: isPaused,
            isPresentationModeActive: isPresentationActive,
            emptySpaceClickEnabled: config?.emptySpaceTriggers.clickEnabled ?? false,
            emptySpaceHoverEnabled: config?.emptySpaceTriggers.hoverEnabled ?? false,
            hoverAnchorToReveal: isAnchorIconVisible && (config?.barwiseBar.hoverAnchorToReveal ?? false),
            commandDragToDrawerEnabled: config?.commandDragToDrawerEnabled ?? true,
            isBarwiseBarVisible: isBarVisible,
            barwiseBarAutoHideOnPointerLeave: config?.barwiseBar.autoHide == .pointerLeave,
            isDragSessionActive: isDragActive
        )
        globalEventMonitor.setDemand(EventTapPolicy.demand(for: input))
    }

    private func syncEscapeDismissHotkey() {
        let barOpen = secondaryBarCoordinator?.isPanelVisible ?? false
        let dragActive = (dragDropCoordinator?.dragInSession != nil)
            || (dragDropCoordinator?.dragOutSession != nil)
        let shouldCaptureEscape = EventTapPolicy.needsLocalEscapeMonitor(
            isBarwiseBarVisible: barOpen,
            isDragSessionActive: dragActive
        )

        globalEventMonitor.setLocalEscapeMonitorEnabled(shouldCaptureEscape)
        hotkeyManager.setEscapeDismissEnabled(shouldCaptureEscape) { [weak self] in
            Task { @MainActor [weak self] in
                self?.dragDropCoordinator?.cancelAllDrags()
                self?.secondaryBarCoordinator?.handleEscape()
            }
        }
    }

    private func handleGlobalPointerEvent(_ event: GlobalPointerEvent) {
        let handledEmptySpaceClick = hoverClickController?.handlePointerEvent(event) ?? false
        dragDropCoordinator?.handleGlobalEvent(event)

        switch event.kind {
        case .mouseMoved:
            if visibilityCoordinator?.config.barwiseBar.hoverAnchorToReveal == true,
               let anchor = currentAnchorFrameTopLeft()
            {
                let insideAnchor = event.location.x >= anchor.x
                    && event.location.x <= anchor.x + anchor.width
                    && event.location.y >= anchor.y
                    && event.location.y <= anchor.y + anchor.height
                if insideAnchor != wasHoveringAnchorIcon {
                    wasHoveringAnchorIcon = insideAnchor
                    secondaryBarCoordinator?.handleAnchorHoverChanged(isHovering: insideAnchor)
                }
            }

        case .leftMouseDown:
            if handledEmptySpaceClick {
                if !event.controlPressed {
                    let revealed = visibilityCoordinator?.engineState.isRevealed ?? false
                    logger.info(
                        "Empty menu bar space click at (\(Int(event.location.x.rounded()), privacy: .public),\(Int(event.location.y.rounded()), privacy: .public)) -> revealed=\(revealed, privacy: .public)"
                    )
                }
                return
            }
            if let barPanel = secondaryBarPanelController, barPanel.isPanelVisible {
                let overBar = barPanel.containsTopLeftPoint(event.location)
                let overAnchor = currentAnchorFrameTopLeft().map { rect in
                    event.location.x >= rect.x
                        && event.location.x <= rect.x + rect.width
                        && event.location.y >= rect.y
                        && event.location.y <= rect.y + rect.height
                } ?? false
                if !overBar && !overAnchor {
                    secondaryBarCoordinator?.handleOutsideClick()
                }
            }

        case .rightMouseDown:
            if handledEmptySpaceClick {
                return
            }
            if let barPanel = secondaryBarPanelController, barPanel.isPanelVisible {
                let overBar = barPanel.containsTopLeftPoint(event.location)
                let overAnchor = currentAnchorFrameTopLeft().map { rect in
                    event.location.x >= rect.x
                        && event.location.x <= rect.x + rect.width
                        && event.location.y >= rect.y
                        && event.location.y <= rect.y + rect.height
                } ?? false
                if !overBar && !overAnchor {
                    secondaryBarCoordinator?.handleOutsideClick()
                }
            }

        case .rightMouseUp:
            break

        case .escapePressed:
            secondaryBarCoordinator?.handleEscape()
            searchCoordinator?.dismiss()

        case .leftMouseDragged, .leftMouseUp:
            break
        }
    }

    private func currentAnchorFrameTopLeft() -> BarwiseRect? {
        guard let item = statusItem,
              item.isVisible,
              let window = item.button?.window
        else {
            return nil
        }
        return ScreenGeometryProvider.cocoaToTopLeft(window.frame)
    }

    // MARK: - Anchor Icon & Management Menu (Decision 1, M-007 Safe)

    private func ensureStatusItem() -> NSStatusItem {
        if let existing = statusItem {
            return existing
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        lastStatusIconKey = ""
        return item
    }

    private func syncStatusItemVisibility() {
        let shouldHide = visibilityCoordinator?.config.hideMenuBarIcon ?? false
        if shouldHide {
            if wasHoveringAnchorIcon {
                wasHoveringAnchorIcon = false
                secondaryBarCoordinator?.handleAnchorHoverChanged(isHovering: false)
            }
            if let item = statusItem, item.isVisible {
                item.isVisible = false
                logger.info("Hid Barwise menu bar icon (right-click empty menu bar space or reopen Barwise for Settings)")
            }
        } else {
            let wasAbsentOrHidden = (statusItem == nil) || (statusItem?.isVisible == false)
            let item = ensureStatusItem()
            if !item.isVisible {
                item.isVisible = true
            }
            if wasAbsentOrHidden {
                logger.info("Showing Barwise menu bar icon")
                refreshStatusIcon()
            }
        }
    }

    private func refreshStatusIcon() {
        guard let item = statusItem, item.isVisible else { return }
        let isDegraded = permissionHealthCoordinator?.snapshot.isDegraded ?? false
        let isPresentation = presentationCoordinator?.isPresentationActive ?? false
        let isPaused = visibilityCoordinator?.engineState.isPaused ?? false
        let isRevealed = visibilityCoordinator?.engineState.isRevealed ?? false
        let hasStall = !(visibilityCoordinator?.stallDetectedTargets.isEmpty ?? true)

        let symbolName: String
        let description: String
        if isDegraded {
            symbolName = "exclamationmark.triangle"
            description = "Barwise — Permissions Needed"
        } else if hasStall {
            symbolName = "exclamationmark.triangle"
            description = "Barwise — MenuBarAgent Stall Detected"
        } else if isPresentation {
            symbolName = "eye.slash"
            description = "Barwise — Presentation Mode"
        } else if isPaused {
            symbolName = "pause.circle"
            description = "Barwise — Paused"
        } else if isRevealed {
            symbolName = "menubar.dock.rectangle"
            description = "Barwise — Revealed"
        } else {
            symbolName = "menubar.rectangle"
            description = "Barwise"
        }

        let iconKey = "\(symbolName)|\(description)"
        guard iconKey != lastStatusIconKey else { return }
        lastStatusIconKey = iconKey

        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: description)
        statusItem?.button?.image = image
        statusItem?.button?.toolTip = "\(description) (Right-click for Menu)"
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        cancelStartupCaptureIfActive()
        cancelLiveVisualRefreshIfActive()
        itemInvocationCoordinator?.cancelActiveTransientReveal()
        let currentEvent = NSApp.currentEvent
        let modifiers = NSEvent.modifierFlags
        let isSecondaryClick =
            currentEvent?.type == .rightMouseUp
            || currentEvent?.type == .rightMouseDown
            || modifiers.contains(.control)

        // Decision 1: Right-click or Control-click opens the Barwise management menu.
        if isSecondaryClick {
            presentManagementMenu(from: sender)
            return
        }

        // Decision 1: Left-click toggles reveal (Barwise Bar or Inline Expand per active display);
        // Option+Left-click includes Always Hidden items.
        let includeAlwaysHidden = modifiers.contains(.option)
        visibilityCoordinator?.dispatch(.clickReveal(includeAlwaysHidden: includeAlwaysHidden))
    }

    private func presentManagementMenu(from button: NSStatusBarButton) {
        let menu = buildMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 2), in: button)
    }

    private static func currentRunningBundleIDs() -> Set<String> {
        Set(
            NSWorkspace.shared.runningApplications.compactMap { app -> String? in
                guard !app.isTerminated else { return nil }
                return app.bundleIdentifier
            }
        )
    }

    private func startObservingAppLaunchAndTerminate() {
        stopObservingAppLaunchAndTerminate()
        let center = NSWorkspace.shared.notificationCenter
        let launchObserver = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let launchedBundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            // Allow newly launched menu bar apps ~450ms to register their status item before syncing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self else { return }
                self.visibilityCoordinator?.refreshAndReconcile()
                self.secondaryBarCoordinator?.syncFromVisibility()
                self.accessibilityBridge.scheduleBackgroundSnapshotRefresh()
                if self.settingsWindowController?.isVisible == true {
                    self.settingsWindowController?.scheduleSyncFromCoordinators(refreshSystemHealth: false)
                }
                if let bid = launchedBundleID,
                   let visibility = self.visibilityCoordinator,
                   visibility.effectiveSection(for: .app(id: bid)) != .visible
                {
                    self.scheduleTargetedHiddenAppRefresh(for: .app(id: bid), delayMs: 250)
                }
            }
        }
        let terminateObserver = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.secondaryBarCoordinator?.syncFromVisibility()
                self.accessibilityBridge.scheduleBackgroundSnapshotRefresh()
                if self.searchCoordinator?.isVisible == true {
                    self.searchCoordinator?.rebuildIndexAndSearch()
                }
                if self.settingsWindowController?.isVisible == true {
                    self.settingsWindowController?.scheduleSyncFromCoordinators(refreshSystemHealth: false)
                }
            }
        }
        workspaceLifecycleObservers = [launchObserver, terminateObserver]
    }

    private func stopObservingAppLaunchAndTerminate() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceLifecycleObservers {
            center.removeObserver(observer)
        }
        workspaceLifecycleObservers.removeAll()
    }

    private func ensureEmptySpaceMenuAnchorPanel() -> NSPanel {
        if let existing = emptySpaceMenuAnchorPanel {
            return existing
        }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        emptySpaceMenuAnchorPanel = panel
        return panel
    }

    private func presentManagementMenuAtEmptySpace(_ request: EmptySpaceContextMenuRequest) {
        guard !isPresentingEmptySpaceMenu else { return }
        isPresentingEmptySpaceMenu = true

        visibilityCoordinator?.activeDisplayID = request.displayID
        if secondaryBarCoordinator?.isPanelVisible == true {
            secondaryBarCoordinator?.handleOutsideClick()
        }

        logger.info(
            "Empty menu bar space secondary click at (\(Int(request.clickLocation.x.rounded()), privacy: .public),\(Int(request.clickLocation.y.rounded()), privacy: .public)) -> presenting Barwise menu"
        )

        // Wait 40ms so WindowServer finishes propagating the triggering rightMouseUp event
        // before NSMenu starts its modal tracking loop, then activate this .accessory app and
        // anchor the menu to a 1x1 transparent .popUpMenu panel so macOS 27 keeps the menu open.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self else { return }
            let anchorPanel = self.ensureEmptySpaceMenuAnchorPanel()
            defer {
                anchorPanel.orderOut(nil)
                self.isPresentingEmptySpaceMenu = false
            }
            let menu = self.buildMenu(refreshHealthSynchronously: false)
            let cocoaPoint = ScreenGeometryProvider.topLeftToCocoa(request.menuAnchorPoint)
            anchorPanel.setFrame(
                NSRect(x: cocoaPoint.x, y: cocoaPoint.y - 1.0, width: 1.0, height: 1.0),
                display: false
            )
            anchorPanel.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: anchorPanel.contentView)
            // Refresh permission health asynchronously after menu closes so menu open stays instant.
            self.accessibilityBridge.recheckTrustAndAttachIfNeeded()
        }
    }

    private func buildMenu(refreshHealthSynchronously: Bool = true) -> NSMenu {
        let permSnapshot: PermissionHealthSnapshot?
        if refreshHealthSynchronously {
            accessibilityBridge.recheckTrustAndAttachIfNeeded()
            permSnapshot = permissionHealthCoordinator?.refresh()
        } else {
            permSnapshot = permissionHealthCoordinator?.snapshot
        }

        let menu = NSMenu(title: "Barwise")

        let health = coreBridge.health()
        let statusLine: String
        if let permSnapshot, permSnapshot.isDegraded {
            statusLine = "Barwise v\(health.version) — Degraded (\(permSnapshot.grantedCount)/3 Permissions)"
        } else if presentationCoordinator?.isPresentationActive == true {
            statusLine = "Barwise v\(health.version) — Presentation Mode"
        } else if visibilityCoordinator?.engineState.isPaused == true {
            statusLine = "Barwise v\(health.version) — Paused"
        } else {
            statusLine = "Barwise v\(health.version) (\(health.targetArch)) — Active"
        }
        let header = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        if let permSnapshot, permSnapshot.isDegraded {
            let setupAlert = NSMenuItem(
                title: permSnapshot.menuActionTitle,
                action: #selector(openSetupAssistantForMissingPermissions(_:)),
                keyEquivalent: ""
            )
            setupAlert.target = self
            menu.addItem(setupAlert)
        }
        menu.addItem(.separator())

        let isSuppressedByMode = (visibilityCoordinator?.engineState.isPaused == true)
            || (presentationCoordinator?.isPresentationActive == true)

        let quickSearch = NSMenuItem(
            title: "Quick Keyboard Search...",
            action: isSuppressedByMode ? nil : #selector(openQuickSearch(_:)),
            keyEquivalent: ""
        )
        quickSearch.isEnabled = !isSuppressedByMode
        quickSearch.target = self
        menu.addItem(quickSearch)

        let openSettings = NSMenuItem(
            title: "Barwise Settings...",
            action: #selector(openSettingsWindow(_:)),
            keyEquivalent: ","
        )
        openSettings.target = self
        menu.addItem(openSettings)

        let checkForUpdates = NSMenuItem(
            title: "Check for Updates…",
            action: (updateController?.snapshot.canCheckForUpdates == true) ? #selector(checkForUpdates(_:)) : nil,
            keyEquivalent: ""
        )
        checkForUpdates.isEnabled = updateController?.snapshot.canCheckForUpdates == true
        checkForUpdates.target = self
        menu.addItem(checkForUpdates)

        // Compact 1-click Theme Preset switcher (C6 / 3.2)
        let themeItem = NSMenuItem(title: "Menu Bar Theme", action: nil, keyEquivalent: "")
        let themeMenu = NSMenu(title: "Menu Bar Theme")

        let stylingEnabled = overlayCoordinator?.config.menuBarStylingEnabled ?? false
        let activeThemeID = overlayCoordinator?.config.activeThemeId

        if overlayCoordinator?.isReduceTransparencyEnabled == true {
            let warnItem = NSMenuItem(
                title: "⚠ Reduce Transparency is ON (hides overlays)",
                action: #selector(openDisplayAccessibilitySettings(_:)),
                keyEquivalent: ""
            )
            warnItem.target = self
            themeMenu.addItem(warnItem)
            themeMenu.addItem(.separator())
        }

        let offItem = NSMenuItem(
            title: "Off (Native macOS)",
            action: #selector(disableMenuBarTheme(_:)),
            keyEquivalent: ""
        )
        offItem.state = stylingEnabled ? .off : .on
        offItem.target = self
        themeMenu.addItem(offItem)
        themeMenu.addItem(.separator())

        if let presets = overlayCoordinator?.builtinPresets {
            for preset in presets {
                let item = NSMenuItem(
                    title: preset.name,
                    action: #selector(selectThemePreset(_:)),
                    keyEquivalent: ""
                )
                item.representedObject = preset.id
                item.state = (stylingEnabled && activeThemeID == preset.id) ? .on : .off
                item.target = self
                themeMenu.addItem(item)
            }
        }

        if let customThemes = overlayCoordinator?.config.customThemes, !customThemes.isEmpty {
            themeMenu.addItem(.separator())
            for custom in customThemes {
                let item = NSMenuItem(
                    title: custom.name,
                    action: #selector(selectThemePreset(_:)),
                    keyEquivalent: ""
                )
                item.representedObject = custom.id
                item.state = (stylingEnabled && activeThemeID == custom.id) ? .on : .off
                item.target = self
                themeMenu.addItem(item)
            }
        }

        themeMenu.addItem(.separator())
        let customizeItem = NSMenuItem(
            title: "Customize Appearance...",
            action: #selector(openAppearanceSettings(_:)),
            keyEquivalent: ""
        )
        customizeItem.target = self
        themeMenu.addItem(customizeItem)

        themeItem.submenu = themeMenu
        menu.addItem(themeItem)

        let isRevealed = visibilityCoordinator?.engineState.isRevealed ?? false
        let revealModeLabel = (visibilityCoordinator?.activeDisplayRevealMode() == .inlineExpand)
            ? "Inline Expand"
            : "Barwise Bar"
        let toggleReveal = NSMenuItem(
            title: isRevealed ? "Conceal Revealed Items" : "Show \(revealModeLabel)",
            action: isSuppressedByMode ? nil : #selector(toggleRevealAction(_:)),
            keyEquivalent: ""
        )
        toggleReveal.isEnabled = !isSuppressedByMode
        toggleReveal.target = self
        menu.addItem(toggleReveal)

        let revealAlways = NSMenuItem(
            title: "Reveal + Always Hidden (⌥)",
            action: isSuppressedByMode ? nil : #selector(toggleRevealAlwaysHiddenAction(_:)),
            keyEquivalent: ""
        )
        revealAlways.isEnabled = !isSuppressedByMode
        revealAlways.target = self
        menu.addItem(revealAlways)

        if menuBarImageCapture.isScreenRecordingGranted {
            let refreshVisuals = NSMenuItem(
                title: "Refresh Live Visuals",
                action: isSuppressedByMode ? nil : #selector(refreshLiveVisualsAction(_:)),
                keyEquivalent: ""
            )
            refreshVisuals.isEnabled = !isSuppressedByMode
            refreshVisuals.target = self
            menu.addItem(refreshVisuals)
        }

        menu.addItem(.separator())

        let presActive = presentationCoordinator?.isManualPresentationEnabled ?? false
        let togglePres = NSMenuItem(
            title: presActive ? "Exit Presentation Mode" : "Enter Presentation Mode",
            action: #selector(togglePresentationMode(_:)),
            keyEquivalent: ""
        )
        togglePres.state = presActive ? .on : .off
        togglePres.target = self
        menu.addItem(togglePres)

        let paused = visibilityCoordinator?.engineState.isPaused ?? false
        let togglePause = NSMenuItem(
            title: paused ? "Resume Barwise" : "Pause Barwise",
            action: #selector(togglePauseBarwise(_:)),
            keyEquivalent: ""
        )
        togglePause.state = paused ? .on : .off
        togglePause.target = self
        menu.addItem(togglePause)

        if let stalled = visibilityCoordinator?.stallDetectedTargets, !stalled.isEmpty {
            let resync = NSMenuItem(
                title: "Re-sync Menu Bar (\(stalled.count) stalled)",
                action: #selector(resyncMenuBar(_:)),
                keyEquivalent: ""
            )
            resync.target = self
            menu.addItem(resync)
        }

        let restoreAll = NSMenuItem(
            title: "Restore All Menu Bar Items",
            action: #selector(restoreAllItems(_:)),
            keyEquivalent: ""
        )
        restoreAll.target = self
        menu.addItem(restoreAll)

        menu.addItem(.separator())

        // Diagnostics submenu keeping support & developer probes cleanly scoped
        let diagItem = NSMenuItem(title: "Diagnostics", action: nil, keyEquivalent: "")
        let diagMenu = NSMenu(title: "Diagnostics")

        let setupAssistant = NSMenuItem(
            title: "Setup Assistant...",
            action: #selector(openSetupAssistant(_:)),
            keyEquivalent: ""
        )
        setupAssistant.target = self
        diagMenu.addItem(setupAssistant)

        let exportDiag = NSMenuItem(
            title: "Export Diagnostic Report...",
            action: #selector(exportDiagnosticReport(_:)),
            keyEquivalent: ""
        )
        exportDiag.target = self
        diagMenu.addItem(exportDiag)

        let grantFiles = NSMenuItem(
            title: "Grant 2-File Plist Access...",
            action: #selector(grantTwoFileAccess(_:)),
            keyEquivalent: ""
        )
        grantFiles.target = self
        diagMenu.addItem(grantFiles)

        let grantAX = NSMenuItem(
            title: "Check / Request Accessibility Permission",
            action: #selector(requestAccessibility(_:)),
            keyEquivalent: ""
        )
        grantAX.target = self
        diagMenu.addItem(grantAX)

        let manualResync = NSMenuItem(
            title: "Manual Re-sync MenuBarAgent",
            action: #selector(resyncMenuBar(_:)),
            keyEquivalent: ""
        )
        manualResync.target = self
        diagMenu.addItem(manualResync)

        diagMenu.addItem(.separator())

        let roundTrip = NSMenuItem(
            title: "Run UniFFI Round-Trip Check",
            action: #selector(runRoundTripCheck(_:)),
            keyEquivalent: ""
        )
        roundTrip.target = self
        diagMenu.addItem(roundTrip)

        let plistProbe = NSMenuItem(
            title: "Export Sanitized Plist Fixtures...",
            action: #selector(runPlistProbe(_:)),
            keyEquivalent: ""
        )
        plistProbe.target = self
        diagMenu.addItem(plistProbe)

        let overlayProbe = NSMenuItem(
            title: "Overlay Level Probe HUD...",
            action: #selector(toggleOverlayProbeHUD(_:)),
            keyEquivalent: ""
        )
        overlayProbe.target = self
        diagMenu.addItem(overlayProbe)

        let copyLog = NSMenuItem(
            title: "Copy Unified Log Command",
            action: #selector(copyLogCommand(_:)),
            keyEquivalent: ""
        )
        copyLog.target = self
        diagMenu.addItem(copyLog)

        diagItem.submenu = diagMenu
        menu.addItem(diagItem)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Barwise", action: #selector(quitBarwise(_:)), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    // MARK: - Actions

    @objc private func openQuickSearch(_ sender: Any?) {
        guard visibilityCoordinator?.engineState.isPaused != true,
              presentationCoordinator?.isPresentationActive != true
        else {
            return
        }
        searchCoordinator?.open()
    }

    @objc private func openSettingsWindow(_ sender: Any?) {
        settingsWindowController?.showOrFocus()
    }

    @objc private func openAppearanceSettings(_ sender: Any?) {
        settingsWindowController?.showOrFocus(pane: .appearance)
    }

    @objc private func openSetupAssistant(_ sender: Any?) {
        onboardingWindowController?.show(initialStep: .welcome)
    }

    @objc private func openSetupAssistantForMissingPermissions(_ sender: Any?) {
        let snapshot = permissionHealthCoordinator?.refresh()
        let firstMissingStep: OnboardingStep = (snapshot?.isAccessibilityGranted == false)
            ? .accessibility
            : .menuBarFiles
        onboardingWindowController?.show(initialStep: firstMissingStep)
    }

    @objc private func exportDiagnosticReport(_ sender: Any?) {
        DiagnosticLogExporter.exportInteractive(
            inputBuilder: { [weak self] logs, logSource in
                guard let self,
                      let visibility = self.visibilityCoordinator,
                      let overlay = self.overlayCoordinator,
                      let permissionHealth = self.permissionHealthCoordinator
                else {
                    let health = CoreBridge().health()
                    return DiagnosticReportInput(
                        appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? health.version,
                        buildNumber: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "100",
                        coreVersion: health.version,
                        targetArch: health.targetArch,
                        osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                        generatedAtISO8601: ISO8601DateFormatter().string(from: Date()),
                        permissionSnapshot: PermissionHealthSnapshot(
                            isAccessibilityGranted: false,
                            hasControlCenterPlistAccess: false,
                            hasMenuBarLayoutPlistAccess: false,
                            hasCompletedOnboarding: false
                        ),
                        loginItemStatus: .notRegistered,
                        isPaused: false,
                        isPresentationActive: false,
                        isDarkMode: false,
                        isReduceTransparencyEnabled: false,
                        displays: [],
                        activeOverlaySummary: "Unavailable",
                        journalSnapshot: nil,
                        layoutConfig: CoreBridge().defaultLayoutConfig(),
                        appearanceConfig: CoreBridge().defaultAppearanceConfig(),
                        discoveredAppCount: 0,
                        preferredPositionCount: 0,
                        lastErrorMessage: nil,
                        recoveryNotice: nil,
                        unifiedLogs: logs,
                        logSourceDescription: logSource,
                        homeDirectoryPath: FileManager.default.homeDirectoryForCurrentUser.path
                    )
                }

                let health = self.coreBridge.health()
                let visibleOverlays = overlay.renderPlans.filter(\.isVisible).count
                let overlaySummary = "\(visibleOverlays) / \(overlay.renderPlans.count) display(s) styled — \(overlay.activeThemeDisplayName())"
                return DiagnosticReportInput(
                    appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? health.version,
                    buildNumber: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "100",
                    coreVersion: health.version,
                    targetArch: health.targetArch,
                    osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                    generatedAtISO8601: ISO8601DateFormatter().string(from: Date()),
                    permissionSnapshot: permissionHealth.refresh(),
                    loginItemStatus: self.loginItemManager.currentStatus(),
                    isPaused: visibility.engineState.isPaused,
                    isPresentationActive: self.presentationCoordinator?.isPresentationActive ?? false,
                    isDarkMode: overlay.isDarkMode,
                    isReduceTransparencyEnabled: overlay.isReduceTransparencyEnabled,
                    displays: self.screenProvider?.connectedDisplayInfos() ?? [],
                    activeOverlaySummary: overlaySummary,
                    journalSnapshot: visibility.journalSnapshot,
                    layoutConfig: visibility.config,
                    appearanceConfig: overlay.config,
                    discoveredAppCount: visibility.discoveredApps.count,
                    preferredPositionCount: visibility.preferredPositions.count,
                    lastErrorMessage: overlay.lastErrorMessage ?? visibility.lastErrorMessage,
                    recoveryNotice: visibility.recoveryNotice,
                    unifiedLogs: logs,
                    logSourceDescription: logSource,
                    homeDirectoryPath: FileManager.default.homeDirectoryForCurrentUser.path,
                    menuBarSpacingSnapshot: self.menuBarSpacingCoordinator?.systemSnapshot,
                    menuBarSpacingStatus: self.menuBarSpacingCoordinator?.statusSummary,
                    macOSVersion: MacOSVersion.current,
                    accessibilityDiagnostics: self.accessibilityBridge.accessibilityDiagnostics(),
                    eventTapDemandSummary: self.globalEventMonitor.currentDemandSummary
                )
            },
            onComplete: { [weak self] result in
                switch result {
                case .success(let outcome):
                    self?.settingsWindowController?.model.postToast(
                        key: "diag.export",
                        severity: .success,
                        title: "Exported diagnostic report to \(outcome.savedFileName)",
                        detail: "Collected logs via \(outcome.logSource)."
                    )
                case .failure(let error):
                    self?.settingsWindowController?.model.reportActionError(
                        key: "diag.export",
                        title: "Failed to export diagnostic report",
                        error: error
                    )
                }
            }
        )
    }

    @objc private func openDisplayAccessibilitySettings(_ sender: Any?) {
        SystemSettingsOpener.openDisplayAccessibilitySettings()
    }

    @objc private func disableMenuBarTheme(_ sender: Any?) {
        try? overlayCoordinator?.setStylingEnabled(false)
    }

    private func relaunchApplicationCleanly() {
        let bundlePath = Bundle.main.bundleURL.path
        guard bundlePath.hasSuffix(".app") else {
            logger.warning("Skipping relaunch: not running from an .app bundle (\(bundlePath, privacy: .public))")
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.6; /usr/bin/open -n \"$1\"", "--", bundlePath]
        do {
            try process.run()
            logger.info("Scheduled clean relaunch of \(bundlePath, privacy: .public)")
            NSApp.terminate(nil)
        } catch {
            logger.error("Failed to schedule Barwise relaunch: \(error.localizedDescription, privacy: .public)")
            settingsWindowController?.model.reportActionError(
                key: "app.relaunch",
                title: "Could not relaunch Barwise automatically",
                error: error
            )
        }
    }

    @objc private func selectThemePreset(_ sender: NSMenuItem) {
        guard let themeID = sender.representedObject as? String else { return }
        try? overlayCoordinator?.selectTheme(id: themeID, enableStyling: true)
    }

    @objc private func toggleRevealAction(_ sender: Any?) {
        visibilityCoordinator?.dispatch(.clickReveal(includeAlwaysHidden: false))
    }

    @objc private func toggleRevealAlwaysHiddenAction(_ sender: Any?) {
        visibilityCoordinator?.dispatch(.clickReveal(includeAlwaysHidden: true))
    }

    @objc private func refreshLiveVisualsAction(_ sender: Any?) {
        menuBarImageCapture.clearEmptyProbeCooldowns()
        captureVisibleMenuBarItems(force: true) { [weak self] _ in
            self?.refreshAllHiddenAppVisualsInBackground(staleThresholdSeconds: 0)
        }
    }

    @objc private func togglePresentationMode(_ sender: Any?) {
        presentationCoordinator?.toggleManualPresentation()
    }

    @objc private func togglePauseBarwise(_ sender: Any?) {
        guard let visibility = visibilityCoordinator else { return }
        visibility.dispatch(.setPaused(paused: !visibility.engineState.isPaused))
    }

    @objc private func restoreAllItems(_ sender: Any?) {
        _ = visibilityCoordinator?.restoreAllAndCloseJournal(pauseAfter: true)
    }

    @objc private func resyncMenuBar(_ sender: Any?) {
        _ = visibilityCoordinator?.triggerMenuBarResync(forceManual: true)
    }

    @objc private func grantTwoFileAccess(_ sender: Any?) {
        _ = fileAccessManager.grantAllMissingInteractive()
        visibilityCoordinator?.refreshAndReconcile()
        refreshPermissionHealthAndUI()
    }

    @objc private func requestAccessibility(_ sender: Any?) {
        let trusted = accessibilityBridge.isTrusted(prompt: true)
        syncGlobalEventTapDemand()
        if trusted {
            hoverClickController?.rebuildBoundsCache()
            dragDropCoordinator?.rebuildVisibleItemCache()
        }
        refreshPermissionHealthAndUI()
        let is27_3 = MacOSVersion.current.isMacOS27_3OrLater
        let title = is27_3 ? "System & App Protection Override" : "Accessibility Permission"
        let message: String
        if trusted {
            message = is27_3
                ? "System & App Protection Override is active. Barwise can observe MenuBarAgent, mirror hidden menus, and track enabled pointer triggers."
                : "Accessibility is granted. Barwise can observe MenuBarAgent, mirror hidden menus, and track empty-space / ⌘-drag interactions."
        } else {
            message = is27_3
                ? "Not granted yet. Open System Settings → Privacy & Security → System & App Protection Override, click + → Recently Requested → Barwise, and choose 'Override System Protections' (not 'Choose Apps')."
                : "Accessibility is not granted yet. Enable Barwise in System Settings -> Privacy & Security -> Accessibility."
        }
        showAlert(title: title, message: message)
    }

    @objc private func runRoundTripCheck(_ sender: Any?) {
        do {
            let valid = try coreBridge.echoChecked(message: "  hello  ")
            var emptyResult = "no error reported"
            do {
                _ = try coreBridge.echoChecked(message: "   ")
            } catch let error as CoreBridgeError {
                emptyResult = error.localizedDescription
            } catch {
                emptyResult = "rejected: \(error.localizedDescription)"
            }

            let text = "Valid input returned: \"\(valid)\"\nEmpty input: \(emptyResult)"
            logger.info("UniFFI round-trip check passed: \(valid, privacy: .public)")
            showAlert(title: "UniFFI Round-Trip OK", message: text)
        } catch {
            logger.error("UniFFI round-trip check failed: \(error.localizedDescription, privacy: .public)")
            showAlert(title: "UniFFI Round-Trip Failed", message: error.localizedDescription)
        }
    }

    @objc private func runPlistProbe(_ sender: Any?) {
        plistProbeController.runProbe()
    }

    @objc private func toggleOverlayProbeHUD(_ sender: Any?) {
        overlayProbeController.toggleHUD()
    }

    @objc private func copyLogCommand(_ sender: Any?) {
        let command = "log show --last 5m --info --predicate 'subsystem == \"com.barwise.app\"'"
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)
        logger.info("Copied unified log command to pasteboard")
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        updateController?.checkForUpdates()
    }

    @objc private func quitBarwise(_ sender: Any?) {
        NSApplication.shared.terminate(self)
    }

    /// Installs a minimal standard macOS menu bar (`App`, `Edit`, `Window`) so `⌘C`, `⌘V`, `⌘X`, `⌘A`,
    /// `⌘Z`, `⌘W`, and `⌘,` work cleanly in Settings & Search text fields while staying `.accessory`.
    private func installStandardMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Barwise")
        let updatesItem = NSMenuItem(
            title: "Check for Updates…",
            action: #selector(checkForUpdates(_:)),
            keyEquivalent: ""
        )
        updatesItem.target = self
        appMenu.addItem(updatesItem)
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettingsWindow(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(
            title: "Quit Barwise",
            action: #selector(quitBarwise(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func showAlert(title: String, message: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.runModal()
    }

    private static func applicationSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let dir = base.appendingPathComponent("Barwise", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
