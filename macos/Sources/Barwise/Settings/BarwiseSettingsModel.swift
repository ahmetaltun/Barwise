import AppKit
import BarwiseKit
import SwiftUI
import UniformTypeIdentifiers

/// Pending `.barwise.json` import waiting for explicit user preview & confirmation.
struct PendingConfigImport: Identifiable, Equatable {
    let id = UUID()
    let fileName: String
    let rawJSON: String
    let preview: BundleImportPreview
    var mode: ImportMode = .fullConfig
    var applyImportedSpacingToSystem: Bool = true
}

/// Observable SwiftUI bridge powering the 6-pane native macOS 27 Barwise Settings window.
///
/// Strictly enforces `M-025`:
/// - Every `@Published` assignment is diff-guarded via `assignIfChanged`.
/// - Background coordinator syncs never call side-effecting AX scans and never overwrite
///   explicit user-action toasts/errors in `feedbackQueue`.
@MainActor
final class BarwiseSettingsModel: ObservableObject {
    @Published var selectedPane: BarwiseSettingsPane = .general
    @Published var searchQuery: String = ""

    @Published var permissionSnapshot: PermissionHealthSnapshot
    @Published var loginItemStatus: LoginItemStatus = .notRegistered
    @Published var updateSnapshot: UpdateStatusSnapshot
    @Published var hideMenuBarIcon = false
    @Published var isPaused = false
    @Published var isPresentationActive = false
    @Published var isManualPresentation = false
    @Published var isAutoPresentationEnabled = false
    @Published var isInlineRevealed = false
    @Published var includeAlwaysHidden = false
    @Published var newAppDefault: NewAppDefault = .visible
    @Published var defaultRevealMode: RevealMode = .barwiseBar
    @Published var connectedDisplays: [ConnectedDisplayInfo] = []
    @Published var discoveredApps: [TrackedAppEntry] = []
    @Published var preferredPositions: [PositionEntry] = []
    @Published var separators: [MenuBarSeparator] = []
    @Published var barwiseBarOrder: [String] = []
    @Published var systemControls: [SystemControlDescriptor] = []
    /// Memoized 3-zone Layout Editor board (recomputed ONLY when inputs change, never per-hover/scroll render).
    @Published private(set) var layoutBoard = LayoutBoardSnapshot(visible: [], hidden: [], alwaysHidden: [], fineTuneSlots: [])
    @Published var layoutSearchQuery: String = "" {
        didSet {
            if oldValue != layoutSearchQuery {
                rebuildLayoutBoardIfNeeded()
            }
        }
    }
    @Published var layoutFilterKind: LayoutBoardFilterKind = .all {
        didSet {
            if oldValue != layoutFilterKind {
                rebuildLayoutBoardIfNeeded()
            }
        }
    }
    @Published var isScreenRecordingGranted: Bool = CGPreflightScreenCaptureAccess()
    @Published var journalSnapshot: JournalSnapshot?
    @Published var stallDetectedTargets: [String] = []
    @Published var recoveryNotice: String?

    // Dismissible user-facing feedback & error queue (never silently wiped by coordinator syncs)
    @Published var feedbackQueue = SettingsFeedbackQueue(maxVisible: 3)

    // Phase 2 live settings, triggers & live hotkey registration diagnostics
    @Published var barwiseBarConfig: BarwiseBarConfig = CoreBridge().defaultBarwiseBarConfig()
    @Published var resolvedBarwiseBarSpacing: ResolvedBarwiseBarSpacing = BarwiseBarLayoutMetrics.defaultResolvedSpacing(
        for: CoreBridge().defaultBarwiseBarConfig()
    )
    @Published var emptySpaceTriggers: EmptySpaceTriggerConfig = CoreBridge().defaultEmptySpaceTriggerConfig()
    @Published var commandDragToDrawerEnabled: Bool = true
    @Published var hotkeys: [HotkeyBinding] = []
    @Published var hotkeyRegistrationStatuses: [HotkeyAction: HotkeyRegistrationStatus] = [:]
    @Published var isBarwiseBarPreviewPinned: Bool = false

    // Phase 3 appearance & overlay diagnostics
    @Published var appearanceConfig: AppearanceConfig
    @Published var builtinPresets: [MenuBarTheme] = []
    @Published var isSystemDarkMode: Bool = false
    @Published var isReduceTransparencyEnabled: Bool = false
    @Published var activeThemeDisplayName: String = "Off (Native macOS)"
    @Published var activeOverlaySummary: String = "0 active overlays"
    @Published var hasUnsavedStyleOverride: Bool = false

    // Top menu bar horizontal item spacing
    @Published var menuBarSpacingConfig: MenuBarSpacingConfig
    @Published var menuBarSpacingPlan: SpacingWritePlan
    @Published var menuBarSpacingStatus: SpacingStatusSummary
    @Published var hasUnappliedSpacingChanges: Bool = false
    @Published var menuBarSpacingBaselineLabel: String?
    @Published var menuBarSpacingBaselineMatchesDefault: Bool = false

    // Preview-before-import modal state
    @Published var pendingConfigImport: PendingConfigImport?

    var onOpenSetupAssistant: ((OnboardingStep) -> Void)?
    var onExportDiagnosticReport: (() -> Void)?
    var onOpenQuickSearch: (() -> Void)?
    var onRebuildBoundsCache: (() -> Void)?
    var onHotkeysChanged: (() -> Void)?
    var onOpenOverlayProbeHUD: (() -> Void)?
    var onExportSanitizedPlists: (() -> Void)?
    var onRunUniFFIRoundTrip: (() -> Void)?
    var onCopyLogCommand: (() -> Void)?
    var onRelaunchBarwise: (() -> Void)?
    var onPreviewLiveBarwiseBarSpacing: ((ResolvedBarwiseBarSpacing?) -> Void)?
    var onSetBarwiseBarPreviewPinned: ((Bool) -> Void)?
    var onRequestScreenRecording: (() -> Bool)?
    var onCaptureVisibleWidgetsNow: ((@escaping @MainActor (Int) -> Void) -> Void)?
    var onCaptureBeforeHide: ((@escaping @MainActor () -> Void) -> Void)?

    private let visibility: VisibilityCoordinator
    private let presentation: PresentationCoordinator
    private let overlay: OverlayCoordinator
    private let spacing: MenuBarSpacingCoordinator
    private let permissionHealth: PermissionHealthCoordinator
    private let loginItemManager: any LoginItemManaging
    private let updateChecker: any UpdateChecking
    private let screenProvider: ScreenGeometryProvider
    private let fileAccess: FileAccessManager
    private let accessibility: AccessibilityBridge

    private var syncCoalesceTask: Task<Void, Never>?
    private var pendingRefreshSystemHealth = false
    private var lastSyncedCoordinatorError: String?

    init(
        visibility: VisibilityCoordinator,
        presentation: PresentationCoordinator,
        overlay: OverlayCoordinator,
        spacing: MenuBarSpacingCoordinator,
        permissionHealth: PermissionHealthCoordinator,
        loginItemManager: any LoginItemManaging,
        updateChecker: any UpdateChecking,
        screenProvider: ScreenGeometryProvider,
        fileAccess: FileAccessManager,
        accessibility: AccessibilityBridge
    ) {
        self.visibility = visibility
        self.presentation = presentation
        self.overlay = overlay
        self.spacing = spacing
        self.permissionHealth = permissionHealth
        self.loginItemManager = loginItemManager
        self.updateChecker = updateChecker
        self.screenProvider = screenProvider
        self.fileAccess = fileAccess
        self.accessibility = accessibility
        self.permissionSnapshot = permissionHealth.snapshot
        self.updateSnapshot = updateChecker.snapshot
        self.systemControls = visibility.core.allSystemControls()
        self.appearanceConfig = overlay.config
        self.builtinPresets = overlay.builtinPresets
        self.menuBarSpacingConfig = spacing.config
        self.menuBarSpacingPlan = spacing.writePlan
        self.menuBarSpacingStatus = spacing.statusSummary
        self.hasUnappliedSpacingChanges = spacing.hasUnappliedSessionChanges
        self.menuBarSpacingBaselineLabel = spacing.baselineDisplayLabel
        self.menuBarSpacingBaselineMatchesDefault = spacing.baselineMatchesMacOSDefault
        self.resolvedBarwiseBarSpacing = visibility.core.resolveBarwiseBarSpacing(config: visibility.config)
        updateChecker.onSnapshotChanged = { [weak self] snapshot in
            self?.assignIfChanged(\.updateSnapshot, snapshot)
        }
        syncFromCoordinators()
    }

    var coreBridge: CoreBridge { visibility.core }
    var currentLayoutConfig: LayoutConfig { visibility.config }

    var isAccessibilityTrusted: Bool { permissionSnapshot.isAccessibilityGranted }
    var isAccessibilityPartiallyScoped: Bool { permissionSnapshot.isPartiallyScopedAccessibility }
    var isMacOS27_3OrLater: Bool { permissionSnapshot.macOSVersion.isMacOS27_3OrLater }
    var accessibilityPermissionDisplayName: String {
        MissingPermission.accessibility.displayName(for: permissionSnapshot.macOSVersion)
    }
    var hasControlCenterGrant: Bool { permissionSnapshot.hasControlCenterPlistAccess }
    var hasMenuBarLayoutGrant: Bool { permissionSnapshot.hasMenuBarLayoutPlistAccess }

    var activeCustomTheme: MenuBarTheme? { overlay.activeCustomTheme }

    var offlineDisplayOverrides: [DisplayRevealSetting] {
        let connectedIDs = Set(connectedDisplays.map(\.displayID))
        return visibility.config.perDisplayRevealModes.filter { !connectedIDs.contains($0.displayId) }
    }

    var appVersionDisplay: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        return "v\(short ?? coreBridge.version())"
    }

    // MARK: - Sidebar Status Badges

    var hasGeneralWarning: Bool {
        permissionSnapshot.isDegraded || loginItemStatus == .requiresApproval
    }

    var hasAppearanceWarning: Bool {
        (appearanceConfig.menuBarStylingEnabled && isReduceTransparencyEnabled)
            || menuBarSpacingStatus.kind == .outOfSync
            || menuBarSpacingStatus.kind == .globalShadowWarning
    }

    var hasTriggersWarning: Bool {
        hotkeyRegistrationStatuses.values.contains(where: \.hasProblem)
            || (!isAccessibilityTrusted && (emptySpaceTriggers.clickEnabled || emptySpaceTriggers.hoverEnabled || (!hideMenuBarIcon && barwiseBarConfig.hoverAnchorToReveal)))
    }

    var hasLayoutWarning: Bool {
        !hasControlCenterGrant || !hasMenuBarLayoutGrant
    }

    func hasWarningBadge(for pane: BarwiseSettingsPane) -> Bool {
        switch pane {
        case .general: return hasGeneralWarning
        case .menuBarLayout: return hasLayoutWarning
        case .barwiseBar: return false
        case .appearance: return hasAppearanceWarning
        case .triggersAndShortcuts: return hasTriggersWarning
        case .backupAndTroubleshooting: return !stallDetectedTargets.isEmpty
        }
    }

    // MARK: - Search Navigation

    var searchResults: [SettingsSearchItem] {
        SettingsSearchCatalog.search(searchQuery)
    }

    func navigate(to result: SettingsSearchItem) {
        selectedPane = result.pane
        searchQuery = ""
    }

    // MARK: - Feedback / Toast Queue

    func postToast(
        key: String,
        severity: SettingsToastSeverity,
        title: String,
        detail: String? = nil,
        technicalDetail: String? = nil,
        actionTitle: String? = nil,
        action: SettingsToastAction? = nil
    ) {
        feedbackQueue.post(
            SettingsToast(
                key: key,
                severity: severity,
                title: title,
                detail: detail,
                technicalDetail: technicalDetail,
                actionTitle: actionTitle,
                action: action
            )
        )
    }

    func dismissToast(id: UUID) {
        feedbackQueue.dismiss(id: id)
    }

    func dismissRecoveryNotice() {
        recoveryNotice = nil
    }

    func handleToastAction(_ action: SettingsToastAction) {
        switch action {
        case .openSetupAssistant:
            let step: OnboardingStep = isAccessibilityTrusted ? .menuBarFiles : .accessibility
            openSetupAssistant(step: step)
        case .openAppearanceSettings:
            selectedPane = .appearance
        case .openDisplayAccessibilitySettings:
            openDisplayAccessibilitySettings()
        case .resumeBarwise:
            if isPaused { togglePaused() }
        case .retryRefresh:
            refresh()
        }
    }

    func reportActionError(key: String, title: String, error: Error) {
        let raw = error.localizedDescription
        let needsSetup = raw.localizedCaseInsensitiveContains("Missing file access")
            || raw.localizedCaseInsensitiveContains("bookmark")
        postToast(
            key: key,
            severity: .error,
            title: title,
            detail: needsSetup
                ? "Grant access to the required macOS 27 menu bar preference file to apply this change."
                : raw,
            technicalDetail: needsSetup ? raw : nil,
            actionTitle: needsSetup ? "Open Setup Assistant…" : nil,
            action: needsSetup ? .openSetupAssistant : nil
        )
    }

    // MARK: - Coordinator Synchronization (M-025 Diff-Guarded)

    func scheduleSyncFromCoordinators(refreshSystemHealth: Bool = false) {
        if refreshSystemHealth {
            pendingRefreshSystemHealth = true
        }
        guard syncCoalesceTask == nil else { return }
        syncCoalesceTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            let refreshHealth = self.pendingRefreshSystemHealth
            self.pendingRefreshSystemHealth = false
            self.syncCoalesceTask = nil
            self.syncFromCoordinators(refreshSystemHealth: refreshHealth)
        }
    }

    func cancelPendingSync() {
        syncCoalesceTask?.cancel()
        syncCoalesceTask = nil
        pendingRefreshSystemHealth = false
    }

    func updateHotkeyRegistrationStatuses(_ statuses: [HotkeyAction: HotkeyRegistrationStatus]) {
        assignIfChanged(\.hotkeyRegistrationStatuses, statuses)
    }

    func syncFromCoordinators(refreshSystemHealth: Bool = true) {
        let nextPermission = refreshSystemHealth ? permissionHealth.refresh() : permissionHealth.snapshot
        assignIfChanged(\.permissionSnapshot, nextPermission)
        if refreshSystemHealth {
            assignIfChanged(\.loginItemStatus, loginItemManager.currentStatus())
            assignIfChanged(\.updateSnapshot, updateChecker.snapshot)
            assignIfChanged(\.connectedDisplays, screenProvider.connectedDisplayInfos())
            assignIfChanged(\.isScreenRecordingGranted, CGPreflightScreenCaptureAccess())
            spacing.refreshSystemState()
        }
        assignIfChanged(\.hideMenuBarIcon, visibility.config.hideMenuBarIcon)
        assignIfChanged(\.isPaused, visibility.engineState.isPaused)
        assignIfChanged(\.isPresentationActive, presentation.isPresentationActive)
        assignIfChanged(\.isManualPresentation, presentation.isManualPresentationEnabled)
        assignIfChanged(\.isAutoPresentationEnabled, presentation.isAutoPresentationEnabled)
        assignIfChanged(\.isInlineRevealed, visibility.engineState.isRevealed)
        assignIfChanged(\.includeAlwaysHidden, visibility.engineState.includeAlwaysHidden)
        assignIfChanged(\.newAppDefault, visibility.config.newAppDefault)
        assignIfChanged(\.defaultRevealMode, visibility.config.defaultRevealMode)
        assignIfChanged(\.discoveredApps, visibility.discoveredApps)
        let sortedPositions = visibility.preferredPositions.sorted { $0.position < $1.position }
        assignIfChanged(\.preferredPositions, sortedPositions)
        assignIfChanged(\.separators, visibility.config.separators)
        assignIfChanged(\.barwiseBarOrder, visibility.config.barwiseBarOrder)
        assignIfChanged(\.journalSnapshot, visibility.journalSnapshot)
        assignIfChanged(\.stallDetectedTargets, visibility.stallDetectedTargets)

        // Surface new coordinator errors as dismissible toasts without clobbering unrelated user-action errors.
        let coordError = spacing.lastErrorMessage ?? overlay.lastErrorMessage ?? visibility.lastErrorMessage
        if coordError != lastSyncedCoordinatorError {
            lastSyncedCoordinatorError = coordError
            if let coordError {
                let isPermissionErr = coordError.localizedCaseInsensitiveContains("Missing file access")
                    || coordError.localizedCaseInsensitiveContains("bookmark")
                // Avoid spamming a duplicate error toast when the degraded permissions banner is already visible.
                if !(isPermissionErr && nextPermission.isDegraded) {
                    postToast(
                        key: "coordinator.error",
                        severity: .error,
                        title: "Menu bar sync error",
                        detail: coordError,
                        actionTitle: isPermissionErr ? "Open Setup Assistant…" : "Retry",
                        action: isPermissionErr ? .openSetupAssistant : .retryRefresh
                    )
                }
            } else {
                feedbackQueue.dismiss(key: "coordinator.error")
            }
        }

        if let nextRecovery = visibility.recoveryNotice, recoveryNotice != nextRecovery {
            recoveryNotice = nextRecovery
        }

        assignIfChanged(\.barwiseBarConfig, visibility.config.barwiseBar)
        assignIfChanged(\.emptySpaceTriggers, visibility.config.emptySpaceTriggers)
        assignIfChanged(\.commandDragToDrawerEnabled, visibility.config.commandDragToDrawerEnabled)
        assignIfChanged(\.hotkeys, visibility.config.hotkeys)

        assignIfChanged(\.appearanceConfig, overlay.config)
        assignIfChanged(\.builtinPresets, overlay.builtinPresets)
        assignIfChanged(\.isSystemDarkMode, overlay.isDarkMode)
        assignIfChanged(\.isReduceTransparencyEnabled, overlay.isReduceTransparencyEnabled)
        assignIfChanged(\.hasUnsavedStyleOverride, overlay.hasUnsavedStyleOverride)
        let nextThemeName = overlay.activeThemeDisplayName()
        assignIfChanged(\.activeThemeDisplayName, nextThemeName)

        let visibleOverlays = overlay.renderPlans.filter(\.isVisible).count
        let nextOverlaySummary = "\(visibleOverlays) / \(overlay.renderPlans.count) display(s) styled — \(nextThemeName)"
        assignIfChanged(\.activeOverlaySummary, nextOverlaySummary)

        assignIfChanged(\.menuBarSpacingConfig, spacing.config)
        assignIfChanged(\.menuBarSpacingPlan, spacing.writePlan)
        assignIfChanged(\.menuBarSpacingStatus, spacing.statusSummary)
        assignIfChanged(\.hasUnappliedSpacingChanges, spacing.hasUnappliedSessionChanges)
        assignIfChanged(\.menuBarSpacingBaselineLabel, spacing.baselineDisplayLabel)
        assignIfChanged(\.menuBarSpacingBaselineMatchesDefault, spacing.baselineMatchesMacOSDefault)
        assignIfChanged(
            \.resolvedBarwiseBarSpacing,
            visibility.core.resolveBarwiseBarSpacing(config: visibility.config)
        )
        rebuildLayoutBoardIfNeeded()
    }

    func rebuildLayoutBoardIfNeeded() {
        let runningBundleIDs = Set(
            NSWorkspace.shared.runningApplications.compactMap { app -> String? in
                guard !app.isTerminated else { return nil }
                return app.bundleIdentifier
            }
        )
        let nextBoard = LayoutBoardModel.build(
            discoveredApps: visibility.discoveredApps,
            systemControls: systemControls,
            preferredPositions: visibility.preferredPositions,
            config: visibility.config,
            core: visibility.core,
            searchQuery: layoutSearchQuery,
            filterKind: layoutFilterKind,
            axExtraItems: accessibility.allExtraMenuBarItems(),
            runningAppBundleIDs: runningBundleIDs,
            appDisplayNameProvider: { AppMetadataResolver.displayName(forAppID: $0) }
        )
        assignIfChanged(\.layoutBoard, nextBoard)
    }

    func requestScreenRecordingAccess() {
        let granted = onRequestScreenRecording?() ?? CGPreflightScreenCaptureAccess()
        assignIfChanged(\.isScreenRecordingGranted, granted)
        if granted {
            postToast(
                key: "bar.screenrec",
                severity: .success,
                title: "Live Menu Bar Visuals enabled",
                detail: "Capturing native menu bar widgets for the floating Barwise Bar."
            )
        } else {
            postToast(
                key: "bar.screenrec",
                severity: .info,
                title: "Enable Barwise in Screen & System Audio Recording",
                detail: "Toggle Barwise ON in System Settings → Privacy & Security → Screen & System Audio Recording, then click Quit & Reopen so macOS activates the permission."
            )
        }
    }

    func openScreenRecordingSettings() {
        SystemSettingsOpener.openScreenRecordingSettings()
    }

    func captureVisibleWidgetsNow() {
        onCaptureVisibleWidgetsNow? { [weak self] capturedCount in
            guard let self else { return }
            if capturedCount > 0 {
                self.postToast(
                    key: "bar.capture",
                    severity: .success,
                    title: "Captured \(capturedCount) live menu bar widget\(capturedCount == 1 ? "" : "s")",
                    detail: "Visible menu bar items were captured for the floating Barwise Bar."
                )
            } else {
                self.postToast(
                    key: "bar.capture",
                    severity: .info,
                    title: "No new visible widgets captured",
                    detail: "Currently hidden items are captured automatically on launch (before hiding), when moved to Hidden, or the first time you open them from Barwise Bar."
                )
            }
        }
    }

    private func assignIfChanged<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<BarwiseSettingsModel, Value>,
        _ newValue: Value
    ) {
        if self[keyPath: keyPath] != newValue {
            self[keyPath: keyPath] = newValue
        }
    }

    // MARK: - Startup, Permissions & Setup Assistant

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            loginItemStatus = try loginItemManager.setEnabled(enabled)
            feedbackQueue.dismiss(key: "login.item")
            if loginItemStatus == .requiresApproval {
                postToast(
                    key: "login.item",
                    severity: .warning,
                    title: "Approval needed in macOS Login Items",
                    detail: "Open System Settings → General → Login Items & Extensions and allow Barwise."
                )
            }
        } catch {
            loginItemStatus = loginItemManager.currentStatus()
            reportActionError(key: "login.item", title: "Could not update Launch at Login", error: error)
        }
    }

    // MARK: - Software Updates (Sparkle)

    func checkForUpdates() {
        updateChecker.checkForUpdates()
        assignIfChanged(\.updateSnapshot, updateChecker.snapshot)
    }

    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        updateChecker.setAutomaticallyChecksForUpdates(enabled)
        assignIfChanged(\.updateSnapshot, updateChecker.snapshot)
    }

    func setAutomaticallyDownloadsUpdates(_ enabled: Bool) {
        updateChecker.setAutomaticallyDownloadsUpdates(enabled)
        assignIfChanged(\.updateSnapshot, updateChecker.snapshot)
    }

    func setHideMenuBarIcon(_ hidden: Bool) {
        guard hidden != visibility.config.hideMenuBarIcon else { return }
        do {
            try visibility.updateHideMenuBarIcon(hidden)
            feedbackQueue.dismiss(key: "general.menubaricon")
        } catch {
            reportActionError(
                key: "general.menubaricon",
                title: "Could not update Barwise menu bar icon visibility",
                error: error
            )
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func openLoginItemsSettings() {
        loginItemManager.openLoginItemsSettings()
    }

    func openAccessibilitySystemSettings() {
        SystemSettingsOpener.openProtectionOverrideOrAccessibilitySettings()
    }

    func openDisplayAccessibilitySettings() {
        SystemSettingsOpener.openDisplayAccessibilitySettings()
    }

    func openMenuBarSystemSettings() {
        SystemSettingsOpener.openMenuBarSystemSettings()
    }

    func openSetupAssistant(step: OnboardingStep = .welcome) {
        onOpenSetupAssistant?(step)
    }

    func requestAccessibility() {
        let trusted = accessibility.isTrusted(prompt: true)
        syncFromCoordinators(refreshSystemHealth: true)
        if !trusted {
            if isMacOS27_3OrLater {
                openAccessibilitySystemSettings()
                postToast(
                    key: "perm.ax",
                    severity: .info,
                    title: "Enable Barwise in System & App Protection Override",
                    detail: "Click + → Recently Requested → Barwise, then choose 'Override System Protections' (not 'Choose Apps'). Barwise detects the grant automatically."
                )
            } else {
                postToast(
                    key: "perm.ax",
                    severity: .info,
                    title: "Enable Barwise in System Settings → Accessibility",
                    detail: "Toggle Barwise ON in Privacy & Security → Accessibility. Barwise detects the grant automatically."
                )
            }
        } else {
            feedbackQueue.dismiss(key: "perm.ax")
        }
    }

    func grantPlistAccess() {
        _ = fileAccess.grantAllMissingInteractive()
        visibility.refreshAndReconcile()
        syncFromCoordinators(refreshSystemHealth: true)
    }

    func grantSpecificPlist(_ target: MenuBarPlistTarget) {
        let granted = fileAccess.grantInteractive(for: target)
        visibility.refreshAndReconcile()
        syncFromCoordinators(refreshSystemHealth: true)
        if granted {
            postToast(
                key: "perm.\(target.rawValue)",
                severity: .success,
                title: "Connected \(target.fileName)",
                detail: "Security-scoped access saved."
            )
        }
    }

    func refresh() {
        visibility.refreshAndReconcile()
        overlay.recompute()
        syncFromCoordinators(refreshSystemHealth: true)
    }

    // MARK: - Layout, Rules & Per-Display Reveal Mode

    func section(for target: VisibilityTarget) -> MenuBarSection {
        visibility.effectiveSection(for: target)
    }

    func showWhileFrontmost(for target: VisibilityTarget) -> Bool {
        visibility.config.rules.first(where: { $0.target == target })?.showWhileFrontmost ?? false
    }

    func isProtected(_ appID: String) -> Bool {
        visibility.core.isProtectedAppID(appID)
    }

    func setSection(_ section: MenuBarSection, for target: VisibilityTarget) {
        let applyMove: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            do {
                try self.visibility.updateSection(target: target, section: section)
                self.feedbackQueue.dismiss(key: "layout.section")
            } catch {
                self.reportActionError(key: "layout.section", title: "Could not move item", error: error)
            }
            self.scheduleSyncFromCoordinators(refreshSystemHealth: false)
        }

        if section != .visible, let captureBeforeHide = onCaptureBeforeHide {
            // Capture the item's crisp unselected menu bar graphic BEFORE flipping isAllowed = false.
            captureBeforeHide(applyMove)
        } else {
            applyMove()
        }
    }

    func setShowWhileFrontmost(_ enabled: Bool, for target: VisibilityTarget) {
        do {
            try visibility.updateShowWhileFrontmost(target: target, enabled: enabled)
            feedbackQueue.dismiss(key: "layout.frontmost")
        } catch {
            reportActionError(key: "layout.frontmost", title: "Could not update Show While Frontmost", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func setNewAppDefault(_ rule: NewAppDefault) {
        do {
            try visibility.updateNewAppDefault(rule)
        } catch {
            reportActionError(key: "layout.newapp", title: "Could not update New App Default", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func setDefaultRevealMode(_ mode: RevealMode) {
        do {
            try visibility.updateDefaultRevealMode(mode)
        } catch {
            reportActionError(key: "layout.reveal", title: "Could not update Default Reveal Mode", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func explicitRevealModeOverride(forDisplayID displayID: String) -> RevealMode? {
        visibility.config.perDisplayRevealModes
            .first(where: { $0.displayId == displayID })?.mode
    }

    func revealMode(forDisplayID displayID: String) -> RevealMode {
        explicitRevealModeOverride(forDisplayID: displayID) ?? visibility.config.defaultRevealMode
    }

    func setRevealMode(_ mode: RevealMode, forDisplayID displayID: String) {
        do {
            try visibility.updateDisplayRevealMode(displayID: displayID, mode: mode)
        } catch {
            reportActionError(key: "layout.display", title: "Could not update display reveal mode", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func clearDisplayRevealMode(displayID: String) {
        do {
            try visibility.clearDisplayRevealMode(displayID: displayID)
        } catch {
            reportActionError(key: "layout.display", title: "Could not reset display override", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func resetLayoutRulesToDefault() {
        do {
            try visibility.resetLayoutRulesToDefault()
            postToast(
                key: "layout.reset",
                severity: .success,
                title: "Layout rules reset to defaults",
                detail: "All Barwise-hidden apps and system controls were restored to Visible. Separators, hotkeys, and themes were preserved."
            )
        } catch {
            reportActionError(key: "layout.reset", title: "Could not reset layout rules", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    var canAddMoreSeparators: Bool {
        separators.count < 12
    }

    func addSeparator(location: SeparatorLocation, style: SeparatorStyle = .hairline) {
        let existingIDs = Set(visibility.config.separators.map(\.id))
        var counter = 1
        while existingIDs.contains("s\(counter)") {
            counter += 1
        }
        let defaultSideSpace: UInt32 = (style == .blankSpacer) ? 0 : coreBridge.defaultSeparatorSideSpacePt()
        let separator = MenuBarSeparator(
            id: "s\(counter)",
            name: "Separator \(counter)",
            style: style,
            location: location,
            widthPt: coreBridge.defaultSeparatorWidthPt(for: style),
            opacityPercent: 40,
            leadingSpacePt: defaultSideSpace,
            trailingSpacePt: defaultSideSpace
        )
        do {
            try visibility.addSeparator(separator)
        } catch {
            reportActionError(key: "layout.sep", title: "Could not add separator", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func updateSeparator(_ separator: MenuBarSeparator) {
        do {
            try visibility.updateSeparator(separator)
        } catch {
            reportActionError(key: "layout.sep", title: "Could not update separator", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func removeSeparator(id: String) {
        do {
            try visibility.removeSeparator(id: id)
        } catch {
            reportActionError(key: "layout.sep", title: "Could not remove separator", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func updateBarwiseBarOrder(_ order: [String]) {
        do {
            try visibility.updateBarwiseBarOrder(order)
        } catch {
            reportActionError(key: "layout.order", title: "Could not reorder Barwise Bar", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func applySlotReorderSteps(_ steps: [LayoutSlotReorderStep]) {
        do {
            for step in steps {
                _ = try visibility.reorderSlot(
                    movedKey: step.movedKey,
                    rightNeighbor: step.rightNeighbor,
                    leftNeighbor: step.leftNeighbor
                )
            }
            feedbackQueue.dismiss(key: "layout.reorder")
        } catch {
            reportActionError(key: "layout.reorder", title: "Could not reorder menu bar slot", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func nudgeFineTuneSlotLeft(slotKey: String, in leftToRightSlots: [PositionEntry]) {
        guard let idx = leftToRightSlots.firstIndex(where: { $0.key == slotKey }), idx > 0 else { return }
        let rightNeighbor = leftToRightSlots[idx - 1].key
        let leftNeighbor = (idx >= 2) ? leftToRightSlots[idx - 2].key : nil
        applySlotReorderSteps([
            LayoutSlotReorderStep(movedKey: slotKey, rightNeighbor: rightNeighbor, leftNeighbor: leftNeighbor)
        ])
    }

    func nudgeFineTuneSlotRight(slotKey: String, in leftToRightSlots: [PositionEntry]) {
        guard let idx = leftToRightSlots.firstIndex(where: { $0.key == slotKey }),
              idx + 1 < leftToRightSlots.count,
              leftToRightSlots[idx + 1].key != "module:Clock"
        else {
            return
        }
        let leftNeighbor = leftToRightSlots[idx + 1].key
        let rightNeighbor = (idx + 2 < leftToRightSlots.count) ? leftToRightSlots[idx + 2].key : nil
        applySlotReorderSteps([
            LayoutSlotReorderStep(movedKey: slotKey, rightNeighbor: rightNeighbor, leftNeighbor: leftNeighbor)
        ])
    }

    // MARK: - Quick Controls & Safety

    func setAutoPresentation(_ enabled: Bool) {
        do {
            try presentation.setAutoPresentationEnabled(enabled)
        } catch {
            reportActionError(key: "general.pres", title: "Could not update Auto-Presentation", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func togglePresentation() {
        presentation.toggleManualPresentation()
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func togglePaused() {
        visibility.dispatch(.setPaused(paused: !visibility.engineState.isPaused))
        overlay.recompute()
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func restoreAll() {
        _ = visibility.restoreAllAndCloseJournal(pauseAfter: true)
        overlay.recompute()
        postToast(
            key: "safety.restore",
            severity: .success,
            title: "Restored all menu bar items and paused Barwise",
            detail: "Every app and system control Barwise hid is back to its original pre-Barwise state.",
            actionTitle: "Resume Barwise",
            action: .resumeBarwise
        )
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func resyncMenuBar() {
        let ok = visibility.triggerMenuBarResync(forceManual: true)
        if ok {
            postToast(
                key: "diag.resync",
                severity: .info,
                title: "Re-synced MenuBarAgent",
                detail: "macOS menu bar agent restarted cleanly."
            )
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    // MARK: - Barwise Bar & Triggers

    func setBarwiseBarPreviewPinned(_ pinned: Bool) {
        guard isBarwiseBarPreviewPinned != pinned else { return }
        isBarwiseBarPreviewPinned = pinned
        onSetBarwiseBarPreviewPinned?(pinned)
    }

    func syncBarwiseBarPreviewPinned(_ pinned: Bool) {
        assignIfChanged(\.isBarwiseBarPreviewPinned, pinned)
    }

    func updateBarwiseBar(_ mutate: (inout BarwiseBarConfig) -> Void) {
        var next = visibility.config.barwiseBar
        mutate(&next)
        guard next != visibility.config.barwiseBar else { return }
        do {
            try visibility.updateBarwiseBarConfig(next)
            feedbackQueue.dismiss(key: "barwise.bar")
        } catch {
            reportActionError(key: "barwise.bar", title: "Could not update Barwise Bar setting", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func updateEmptySpaceTriggers(_ mutate: (inout EmptySpaceTriggerConfig) -> Void) {
        var next = visibility.config.emptySpaceTriggers
        mutate(&next)
        guard next != visibility.config.emptySpaceTriggers else { return }
        do {
            try visibility.updateEmptySpaceTriggers(next)
            feedbackQueue.dismiss(key: "triggers.empty")
        } catch {
            reportActionError(key: "triggers.empty", title: "Could not update empty-space trigger", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func setCommandDragToDrawerEnabled(_ enabled: Bool) {
        guard enabled != visibility.config.commandDragToDrawerEnabled else { return }
        do {
            try visibility.updateCommandDragToDrawerEnabled(enabled)
            feedbackQueue.dismiss(key: "triggers.cmddrag")
        } catch {
            reportActionError(key: "triggers.cmddrag", title: "Could not update ⌘-drag setting", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func setHotkeyEnabled(_ action: HotkeyAction, enabled: Bool) {
        guard var binding = visibility.config.hotkeys.first(where: { $0.action == action }) else {
            return
        }
        binding.enabled = enabled
        do {
            try visibility.updateHotkey(binding)
            feedbackQueue.dismiss(key: "triggers.hotkey")
            onHotkeysChanged?()
        } catch {
            reportActionError(key: "triggers.hotkey", title: "Shortcut conflict", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func setHotkeyPreset(_ action: HotkeyAction, preset: HotkeyPresetOption) {
        let enabled = visibility.config.hotkeys.first(where: { $0.action == action })?.enabled ?? true
        let binding = HotkeyBinding(
            action: action,
            keyCode: preset.keyCode,
            modifiers: preset.modifiers,
            enabled: enabled,
            displayLabel: preset.label
        )
        do {
            try visibility.updateHotkey(binding)
            feedbackQueue.dismiss(key: "triggers.hotkey")
            onHotkeysChanged?()
        } catch {
            reportActionError(key: "triggers.hotkey", title: "Shortcut conflict", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func resetDefaultHotkeys() {
        do {
            try visibility.resetDefaultHotkeys()
            onHotkeysChanged?()
            postToast(
                key: "triggers.hotkey",
                severity: .success,
                title: "Restored default keyboard shortcuts",
                detail: "⌃⌥B, ⌃⌥⇧B, ⌃⌥⌘K, and ⌃⌥P are active."
            )
        } catch {
            reportActionError(key: "triggers.hotkey", title: "Could not reset shortcuts", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func openQuickSearch() { onOpenQuickSearch?() }
    func rebuildBoundsCache() {
        onRebuildBoundsCache?()
        postToast(
            key: "diag.cache",
            severity: .info,
            title: "Rebuilding Accessibility bounds cache",
            detail: "Refreshing frontmost app menu and visible status item frames in the background."
        )
    }
    func exportDiagnosticReport() { onExportDiagnosticReport?() }

    // MARK: - Appearance & Themes

    func setMenuBarStylingEnabled(_ enabled: Bool) {
        guard enabled != overlay.config.menuBarStylingEnabled else { return }
        do {
            try overlay.setStylingEnabled(enabled)
        } catch {
            reportActionError(key: "appearance.toggle", title: "Could not toggle menu bar styling", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func selectTheme(id: String) {
        do {
            try overlay.selectTheme(id: id, enableStyling: true)
            feedbackQueue.dismiss(key: "appearance.theme")
        } catch {
            reportActionError(key: "appearance.theme", title: "Could not apply theme", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func styleForEditing(darkMode: Bool) -> MenuBarStyle {
        overlay.styleForEditing(darkMode: darkMode)
    }

    func contrastForEditing(darkMode: Bool) -> ContrastEvaluation {
        overlay.contrastForEditing(darkMode: darkMode)
    }

    func relativeLuminance(_ style: MenuBarStyle) -> Double {
        let eval = overlay.core.evaluateMenuBarContrast(style: style, isDarkMode: isSystemDarkMode)
        return overlay.core.relativeLuminance(eval.effectiveBackground)
    }

    func previewLiveMenuBarStyle(darkMode: Bool, style: MenuBarStyle?) {
        overlay.setLiveMenuBarStylePreview(darkMode: darkMode, style: style)
    }

    func previewLiveBarwiseBarTheme(mode: BarwiseBarThemeMode, customTheme: CustomBarwiseBarTheme?) {
        overlay.setLiveBarwiseBarThemePreview(mode: mode, customTheme: customTheme)
    }

    func clearLiveAppearancePreviews() {
        overlay.clearLiveStylePreviews()
        onPreviewLiveBarwiseBarSpacing?(nil)
    }

    func updateActiveStyle(darkMode: Bool, style: MenuBarStyle) {
        guard style != overlay.styleForEditing(darkMode: darkMode) else { return }
        do {
            try overlay.updateActiveStyle(forDarkMode: darkMode, style: style)
        } catch {
            reportActionError(key: "appearance.style", title: "Could not update menu bar style", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func discardActiveStyleOverride() {
        do {
            try overlay.discardActiveStyleOverride()
            postToast(
                key: "appearance.override",
                severity: .info,
                title: "Reverted unsaved theme edits",
                detail: "Restored the active preset's original Light & Dark styles."
            )
        } catch {
            reportActionError(key: "appearance.override", title: "Could not revert theme edits", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func customThemeNameAlreadyExists(_ rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        return appearanceConfig.customThemes.contains { $0.name.lowercased() == trimmed }
            || builtinPresets.contains { $0.name.lowercased() == trimmed }
    }

    func saveCurrentAsCustomTheme(name: String) {
        do {
            try overlay.saveCurrentAsCustomTheme(name: name)
            postToast(
                key: "appearance.custom",
                severity: .success,
                title: "Saved custom theme \"\(name.trimmingCharacters(in: .whitespacesAndNewlines))\"",
                detail: "Available in Appearance and the right-click Menu Bar Theme submenu."
            )
        } catch {
            reportActionError(key: "appearance.custom", title: "Could not save custom theme", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func updateActiveCustomTheme(newName: String? = nil) {
        guard let custom = overlay.activeCustomTheme else { return }
        do {
            try overlay.updateExistingCustomTheme(id: custom.id, newName: newName)
            postToast(
                key: "appearance.custom",
                severity: .success,
                title: "Updated \"\(newName ?? custom.name)\""
            )
        } catch {
            reportActionError(key: "appearance.custom", title: "Could not update custom theme", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func deleteCustomTheme(id: String) {
        let deletedName = appearanceConfig.customThemes.first(where: { $0.id == id })?.name ?? "Custom theme"
        do {
            try overlay.deleteCustomTheme(id: id)
            postToast(
                key: "appearance.custom",
                severity: .info,
                title: "Deleted \"\(deletedName)\""
            )
        } catch {
            reportActionError(key: "appearance.custom", title: "Could not delete custom theme", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func updateBarwiseBarTheme(mode: BarwiseBarThemeMode, customTheme: CustomBarwiseBarTheme) {
        guard mode != overlay.config.barwiseBarThemeMode
            || customTheme != overlay.config.customBarwiseBarTheme
        else {
            return
        }
        do {
            try overlay.updateBarwiseBarTheme(mode: mode, customTheme: customTheme)
        } catch {
            reportActionError(key: "appearance.bar", title: "Could not update Barwise Bar theme", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func resetAppearanceToDefault(preserveCustomThemes: Bool) {
        do {
            try overlay.resetAppearanceToDefault(preserveCustomThemes: preserveCustomThemes)
            postToast(
                key: "appearance.reset",
                severity: .success,
                title: "Appearance reset to defaults",
                detail: preserveCustomThemes
                    ? "Menu bar styling returned to Native macOS. Your saved custom themes were kept."
                    : "Menu bar styling returned to Native macOS and custom themes were removed."
            )
        } catch {
            reportActionError(key: "appearance.reset", title: "Could not reset appearance", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    // MARK: - Top Menu Bar Horizontal Item Spacing

    func selectMenuBarSpacingPreset(_ preset: MenuBarSpacingPreset) {
        do {
            try spacing.selectPreset(preset)
        } catch {
            reportActionError(key: "spacing.menu", title: "Could not update Menu Bar Item Spacing", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func applyCustomMenuBarSpacing(
        spacingPt: UInt32,
        linkSelectionPadding: Bool,
        selectionPaddingPt: UInt32
    ) {
        do {
            try spacing.applyCustomSpacing(
                spacingPt: spacingPt,
                linkSelectionPadding: linkSelectionPadding,
                selectionPaddingPt: selectionPaddingPt
            )
        } catch {
            reportActionError(key: "spacing.menu", title: "Could not apply custom Menu Bar spacing", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func applyCurrentMenuBarSpacingToSystem() {
        do {
            try spacing.applyCurrentConfigToSystem()
            postToast(
                key: "spacing.sync",
                severity: .success,
                title: "Synced Menu Bar Item Spacing to macOS",
                detail: "Updated values take effect as apps relaunch or after Log Out & Log Back In."
            )
        } catch {
            reportActionError(key: "spacing.sync", title: "Could not sync Menu Bar spacing", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func restorePreBarwiseMenuBarSpacing() {
        let label = menuBarSpacingBaselineLabel ?? "original"
        do {
            try spacing.restorePreBarwiseBaseline()
            postToast(
                key: "spacing.restore",
                severity: .success,
                title: "Restored pre-Barwise spacing (\(label))",
                detail: "Takes effect as apps relaunch or after Log Out & Log Back In."
            )
        } catch {
            reportActionError(key: "spacing.restore", title: "Could not restore pre-Barwise spacing", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func resetMenuBarSpacingToNormal() {
        do {
            try spacing.resetToNormalDefault()
            postToast(
                key: "spacing.reset",
                severity: .success,
                title: "Reset Menu Bar spacing to macOS Default (~16 pt)",
                detail: "Takes effect as apps relaunch or after Log Out & Log Back In."
            )
        } catch {
            reportActionError(key: "spacing.reset", title: "Could not reset Menu Bar spacing", error: error)
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func relaunchBarwise() {
        onRelaunchBarwise?()
    }

    // MARK: - Floating Barwise Bar Horizontal Item Spacing

    var barwiseBarSpacingSummaryLabel: String {
        let resolved = resolvedBarwiseBarSpacing
        let pts = resolved.effectiveSpacingPt == resolved.effectiveHoverPaddingPt
            ? "\(resolved.effectiveSpacingPt) pt"
            : "\(resolved.effectiveSpacingPt) pt / \(resolved.effectiveHoverPaddingPt) pt"
        if resolved.matchesMenuBar {
            return "Match Menu Bar (\(pts))"
        }
        switch resolved.activePreset {
        case .tiny: return "Tiny (\(pts))"
        case .small: return "Small (\(pts))"
        case .normal: return "Normal (\(pts))"
        case .wide: return "Wide (\(pts))"
        case .custom: return "Custom (\(pts))"
        }
    }

    func setBarwiseBarSpacingMode(_ mode: BarwiseBarSpacingMode) {
        updateBarwiseBar { cfg in
            if mode == .independent && cfg.spacingMode == .matchMenuBar {
                cfg.independentSpacing = visibility.config.menuBarSpacing
            }
            cfg.spacingMode = mode
        }
    }

    func selectBarwiseBarSpacingPreset(_ preset: MenuBarSpacingPreset) {
        do {
            let nextSpacing = try visibility.core.spacingConfig(
                forPreset: preset,
                current: visibility.config.barwiseBar.independentSpacing
            )
            let plan = try visibility.core.computeSpacingWritePlan(config: nextSpacing)
            updateBarwiseBar { cfg in
                cfg.spacingMode = .independent
                cfg.independentSpacing = nextSpacing
                cfg.itemSpacingPt = plan.effectivePreviewSpacingPt
            }
        } catch {
            reportActionError(key: "spacing.bar", title: "Could not update Barwise Bar spacing", error: error)
            syncFromCoordinators(refreshSystemHealth: false)
        }
    }

    func applyCustomBarwiseBarSpacing(
        spacingPt: UInt32,
        linkHoverPadding: Bool,
        hoverPaddingPt: UInt32
    ) {
        do {
            let nextSpacing = try visibility.core.spacingConfigWithCustomValues(
                spacingPt: spacingPt,
                linkSelectionPadding: linkHoverPadding,
                selectionPaddingPt: hoverPaddingPt
            )
            updateBarwiseBar { cfg in
                cfg.spacingMode = .independent
                cfg.independentSpacing = nextSpacing
                cfg.itemSpacingPt = spacingPt
            }
        } catch {
            reportActionError(key: "spacing.bar", title: "Could not apply Barwise Bar spacing", error: error)
            syncFromCoordinators(refreshSystemHealth: false)
        }
    }

    func previewLiveBarwiseBarSpacing(_ preview: ResolvedBarwiseBarSpacing?) {
        onPreviewLiveBarwiseBarSpacing?(preview)
    }

    // MARK: - Backup Export & Preview-Before-Import (.barwise.json)

    func exportConfigBundleInteractive() {
        do {
            let json = try overlay.exportBundleJSON()
            let panel = NSSavePanel()
            panel.title = "Export Barwise Backup"
            panel.message = "Save layout rules, separators, triggers, shortcuts, spacing, and themes as a schema-versioned .barwise.json file."
            panel.nameFieldStringValue = "Barwise-Backup.barwise.json"
            panel.allowedContentTypes = [.json]
            panel.canCreateDirectories = true

            NSApp.activate()
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            try json.write(to: destination, atomically: true, encoding: .utf8)
            postToast(
                key: "backup.export",
                severity: .success,
                title: "Exported backup to \(destination.lastPathComponent)",
                detail: "Saved layout rules, shortcuts, spacing, and custom themes."
            )
        } catch {
            reportActionError(key: "backup.export", title: "Could not export backup", error: error)
        }
    }

    func beginImportConfigBundleInteractive(defaultMode: ImportMode = .fullConfig) {
        let panel = NSOpenPanel()
        panel.title = "Select Barwise Backup (.barwise.json)"
        panel.message = "Barwise will validate and preview the backup before changing any settings."
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let payload = try String(contentsOf: url, encoding: .utf8)
            let preview = try overlay.previewBundleJSON(payload)
            pendingConfigImport = PendingConfigImport(
                fileName: url.lastPathComponent,
                rawJSON: payload,
                preview: preview,
                mode: defaultMode,
                applyImportedSpacingToSystem: preview.willChangeSystemSpacing
            )
        } catch {
            reportActionError(
                key: "backup.import",
                title: "Could not read \"\(url.lastPathComponent)\"",
                error: error
            )
        }
    }

    func commitPendingImport() {
        guard let draft = pendingConfigImport else { return }
        pendingConfigImport = nil

        do {
            let result = try overlay.importBundleJSON(draft.rawJSON, mode: draft.mode)
            if draft.mode == .fullConfig {
                onHotkeysChanged?()
                if draft.applyImportedSpacingToSystem && draft.preview.willChangeSystemSpacing {
                    try spacing.applyCurrentConfigToSystem()
                } else {
                    spacing.refreshSystemState()
                }
            }
            postToast(
                key: "backup.import",
                severity: .success,
                title: "Imported \(draft.fileName)",
                detail: result.summary
            )
        } catch {
            reportActionError(
                key: "backup.import",
                title: "Import failed",
                error: error
            )
        }
        syncFromCoordinators(refreshSystemHealth: true)
    }

    func cancelPendingImport() {
        pendingConfigImport = nil
    }
}

struct HotkeyPresetOption: Equatable, Hashable {
    let label: String
    let keyCode: UInt32
    let modifiers: UInt32

    static func presets(for action: HotkeyAction) -> [HotkeyPresetOption] {
        let cmd: UInt32 = 1 << 0
        let opt: UInt32 = 1 << 1
        let ctrl: UInt32 = 1 << 2
        let shift: UInt32 = 1 << 3

        switch action {
        case .quickSearch:
            return [
                HotkeyPresetOption(label: "⌃⌥⌘K", keyCode: 40, modifiers: ctrl | opt | cmd),
                HotkeyPresetOption(label: "⌃⇧K", keyCode: 40, modifiers: ctrl | shift),
                HotkeyPresetOption(label: "⌥⇧K", keyCode: 40, modifiers: opt | shift),
                HotkeyPresetOption(label: "⌃⇧Space", keyCode: 49, modifiers: ctrl | shift),
                HotkeyPresetOption(label: "⌃⌥Space", keyCode: 49, modifiers: ctrl | opt),
            ]
        case .toggleReveal:
            return [
                HotkeyPresetOption(label: "⌃⌥B", keyCode: 11, modifiers: ctrl | opt),
                HotkeyPresetOption(label: "⌃⌥⌘B", keyCode: 11, modifiers: ctrl | opt | cmd),
                HotkeyPresetOption(label: "⌃⇧B", keyCode: 11, modifiers: ctrl | shift),
            ]
        case .toggleRevealAlwaysHidden:
            return [
                HotkeyPresetOption(label: "⌃⌥⇧B", keyCode: 11, modifiers: ctrl | opt | shift),
                HotkeyPresetOption(label: "⌃⌥⌘A", keyCode: 0, modifiers: ctrl | opt | cmd),
                HotkeyPresetOption(label: "⌃⇧A", keyCode: 0, modifiers: ctrl | shift),
            ]
        case .togglePresentationMode:
            return [
                HotkeyPresetOption(label: "⌃⌥P", keyCode: 35, modifiers: ctrl | opt),
                HotkeyPresetOption(label: "⌃⌥⌘P", keyCode: 35, modifiers: ctrl | opt | cmd),
                HotkeyPresetOption(label: "⌃⇧P", keyCode: 35, modifiers: ctrl | shift),
            ]
        }
    }
}
