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

    private var statusItem: NSStatusItem?
    private var lastStatusIconKey: String = ""
    private var wasHoveringAnchorIcon = false
    private var wasSearchPaletteVisible = false
    private var wakeRecoveryTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let health = coreBridge.health()
        logger.info("Barwise v\(health.version, privacy: .public) launched (macOS 27 — Onboarding, Visual Layout Editor, Styling & Hardening)")

        let supportDir = Self.applicationSupportDirectory()
        let configPath = supportDir.appendingPathComponent("layout-state.json").path
        let journalPath = supportDir.appendingPathComponent("recovery-journal.json").path
        let appearancePath = supportDir.appendingPathComponent("appearance-state.json").path
        let spacingBaselinePath = supportDir.appendingPathComponent("spacing-baseline.json").path

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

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
            dragDrop: dragDrop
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
            onboardingStore: onboardingStore
        )
        let settingsWindow = BarwiseSettingsWindowController(
            visibility: visibility,
            presentation: presentation,
            overlay: overlay,
            spacing: spacing,
            permissionHealth: permissionHealth,
            loginItemManager: loginItemManager,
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

        // Wire reactive bridges cleanly
        secondaryBar.onPresentationChanged = { [weak self] in
            self?.secondaryBarPanelController?.syncPanel()
            self?.syncEscapeDismissHotkey()
        }
        invocation.onPresentMirroredMenu = { [weak barPanel] barItem, entries, anchorPoint in
            barPanel?.presentMirroredMenu(for: barItem, entries: entries, at: anchorPoint)
        }
        barPanel.onOpenManagementMenu = { [weak self] sourceView in
            self?.presentManagementMenu(from: sourceView)
        }
        hoverClick.isPointerOverBarwiseBar = { [weak barPanel, weak screens] in
            guard let barPanel, let screens else { return false }
            return barPanel.containsTopLeftPoint(screens.currentMouseLocation())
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
            self?.updateMouseMovedTracking()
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

        onboardingWindow.model.onRequestAccessibility = { [weak self] in
            guard let self else { return }
            let trusted = self.accessibilityBridge.isTrusted(prompt: true)
            if trusted {
                self.globalEventMonitor.ensureTapActive()
                self.hoverClickController?.rebuildBoundsCache()
                self.dragDropCoordinator?.rebuildVisibleItemCache()
            }
            self.refreshPermissionHealthAndUI()
        }
        onboardingWindow.model.onOpenAccessibilitySettings = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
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
            self?.settingsWindowController?.showOrFocus(tab: .generalAndBackup)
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
                self.globalEventMonitor.ensureTapActive()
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
        frontmost.onFrontmostAppChanged = { [weak self] _ in
            guard let self else { return }
            var needsAXRefresh = false
            if self.overlayCoordinator?.config.menuBarStylingEnabled == true {
                // Re-evaluate full-screen space state and refresh AX menu frames for Split Pills.
                self.overlayCoordinator?.scheduleSpaceTransitionRecompute()
                if self.overlayCoordinator?.activeMenuBarStyle.shape == .split {
                    needsAXRefresh = true
                }
            }
            if let triggers = self.visibilityCoordinator?.config.emptySpaceTriggers,
               triggers.clickEnabled || triggers.hoverEnabled
            {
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
                if self.secondaryBarCoordinator?.isPanelVisible == true {
                    self.secondaryBarCoordinator?.syncFromVisibility()
                }
                if self.searchCoordinator?.isVisible == true {
                    self.searchCoordinator?.rebuildIndexAndSearch()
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
            self.refreshStatusIcon()
            self.syncTopMenuBarSeparators()
            self.syncPriorityBundleIDs()
            self.hoverClickController?.rebuildBoundsCache()
            self.secondaryBarCoordinator?.syncFromVisibility()
            self.overlayCoordinator?.recompute()
            self.updateMouseMovedTracking()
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

        visibility.start()
        frontmost.start()
        presentation.start()
        overlay.start()
        spacing.start()
        barPanel.applyResolvedTheme(overlay.resolvedBarwiseBarStyle)
        syncTopMenuBarSeparators()
        syncPriorityBundleIDs()
        accessibilityBridge.scheduleBackgroundSnapshotRefresh()
        registerConfiguredHotkeys()
        startGlobalPointerMonitoring()
        updateMouseMovedTracking()

        let launchHealth = permissionHealth.refresh()
        refreshStatusIcon()
        if launchHealth.shouldAutoPresentOnboardingOnLaunch {
            logger.info("First launch with missing permissions detected; presenting Guided Setup Assistant")
            onboardingWindow.show(initialStep: .welcome)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        logger.info("Barwise terminating cleanly")
        performCleanShutdown()
    }

    private func performCleanShutdown() {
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
        switch action {
        case .toggleReveal:
            visibilityCoordinator?.dispatch(.hotkeyReveal(includeAlwaysHidden: false))
        case .toggleRevealAlwaysHidden:
            visibilityCoordinator?.dispatch(.hotkeyReveal(includeAlwaysHidden: true))
        case .quickSearch:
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
        accessibilityBridge.updatePriorityBundleIDs(ids)
    }

    private func updateMouseMovedTracking() {
        let hoverEmpty = visibilityCoordinator?.config.emptySpaceTriggers.hoverEnabled ?? false
        let hoverAnchor = visibilityCoordinator?.config.barwiseBar.hoverAnchorToReveal ?? false
        let dragActive = (dragDropCoordinator?.dragInSession != nil)
            || (dragDropCoordinator?.dragOutSession != nil)
        globalEventMonitor.setTrackMouseMoved(hoverEmpty || hoverAnchor || dragActive)
    }

    private func syncEscapeDismissHotkey() {
        let barOpen = secondaryBarCoordinator?.isPanelVisible ?? false
        let dragActive = (dragDropCoordinator?.dragInSession != nil)
            || (dragDropCoordinator?.dragOutSession != nil)
        let shouldCaptureEscape = barOpen || dragActive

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
                let revealed = visibilityCoordinator?.engineState.isRevealed ?? false
                logger.info(
                    "Empty menu bar space click at (\(Int(event.location.x.rounded()), privacy: .public),\(Int(event.location.y.rounded()), privacy: .public)) -> revealed=\(revealed, privacy: .public)"
                )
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

        case .escapePressed:
            secondaryBarCoordinator?.handleEscape()
            searchCoordinator?.dismiss()

        case .leftMouseDragged, .leftMouseUp:
            break
        }
    }

    private func currentAnchorFrameTopLeft() -> BarwiseRect? {
        guard let window = statusItem?.button?.window else { return nil }
        return ScreenGeometryProvider.cocoaToTopLeft(window.frame)
    }

    // MARK: - Anchor Icon & Management Menu (Decision 1, M-007 Safe)

    private func refreshStatusIcon() {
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
        statusItem?.button?.toolTip = description
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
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

    private func presentManagementMenu(from sourceView: NSView?) {
        let menu = buildMenu()
        if let button = statusItem?.button, sourceView == nil || sourceView === button {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 2), in: button)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    private func buildMenu() -> NSMenu {
        // Re-check live permission health on menu open so revocation/recovery is reflected immediately.
        accessibilityBridge.recheckTrustAndAttachIfNeeded()
        let permSnapshot = permissionHealthCoordinator?.refresh()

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

        let quickSearch = NSMenuItem(
            title: "Quick Keyboard Search...",
            action: #selector(openQuickSearch(_:)),
            keyEquivalent: ""
        )
        quickSearch.target = self
        menu.addItem(quickSearch)

        let openSettings = NSMenuItem(
            title: "Barwise Settings...",
            action: #selector(openSettingsWindow(_:)),
            keyEquivalent: ","
        )
        openSettings.target = self
        menu.addItem(openSettings)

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
            action: #selector(toggleRevealAction(_:)),
            keyEquivalent: ""
        )
        toggleReveal.target = self
        menu.addItem(toggleReveal)

        let revealAlways = NSMenuItem(
            title: "Reveal + Always Hidden (⌥)",
            action: #selector(toggleRevealAlwaysHiddenAction(_:)),
            keyEquivalent: ""
        )
        revealAlways.target = self
        menu.addItem(revealAlways)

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
        searchCoordinator?.open()
    }

    @objc private func openSettingsWindow(_ sender: Any?) {
        settingsWindowController?.showOrFocus()
    }

    @objc private func openAppearanceSettings(_ sender: Any?) {
        settingsWindowController?.showOrFocus(tab: .appearance)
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
                    menuBarSpacingStatus: self.menuBarSpacingCoordinator?.statusSummary
                )
            },
            onComplete: { [weak self] result in
                switch result {
                case .success(let outcome):
                    self?.settingsWindowController?.model.backupNotice =
                        "Exported diagnostic report to \(outcome.savedFileName) (\(outcome.logSource))."
                    self?.settingsWindowController?.model.lastErrorMessage = nil
                case .failure(let error):
                    self?.settingsWindowController?.model.lastErrorMessage =
                        "Failed to export diagnostic report: \(error.localizedDescription)"
                }
            }
        )
    }

    @objc private func openDisplayAccessibilitySettings(_ sender: Any?) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Seeing_Display") {
            NSWorkspace.shared.open(url)
        }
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
            settingsWindowController?.model.lastErrorMessage =
                "Could not relaunch Barwise automatically: \(error.localizedDescription)"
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
        if trusted {
            globalEventMonitor.ensureTapActive()
            hoverClickController?.rebuildBoundsCache()
            dragDropCoordinator?.rebuildVisibleItemCache()
        }
        refreshPermissionHealthAndUI()
        showAlert(
            title: "Accessibility Permission",
            message: trusted
                ? "Accessibility is granted. Barwise can observe MenuBarAgent, mirror hidden menus, and track empty-space / ⌘-drag interactions."
                : "Accessibility is not granted yet. Enable Barwise in System Settings -> Privacy & Security -> Accessibility."
        )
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

    @objc private func quitBarwise(_ sender: Any?) {
        NSApplication.shared.terminate(self)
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
