import AppKit
import BarwiseKit
import SwiftUI
import UniformTypeIdentifiers

/// Sidebar navigation tabs for the native macOS Barwise Settings window.
enum BarwiseSettingsTab: String, CaseIterable, Identifiable, Hashable {
    case generalAndBackup
    case menuBarLayout
    case barwiseBarAndTriggers
    case appearance
    case diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .generalAndBackup: return "General & Backup"
        case .menuBarLayout: return "Menu Bar Layout"
        case .barwiseBarAndTriggers: return "Barwise Bar & Triggers"
        case .appearance: return "Appearance"
        case .diagnostics: return "Diagnostics"
        }
    }

    var symbolName: String {
        switch self {
        case .generalAndBackup: return "gearshape"
        case .menuBarLayout: return "menubar.rectangle"
        case .barwiseBarAndTriggers: return "rectangle.dock"
        case .appearance: return "paintbrush"
        case .diagnostics: return "wrench.and.screwdriver"
        }
    }
}

/// Observable SwiftUI bridge over `VisibilityCoordinator`, `PresentationCoordinator`,
/// `OverlayCoordinator`, `PermissionHealthCoordinator`, and `LoginItemManaging`
/// powering the vertical-sidebar Barwise Settings window.
@MainActor
final class BarwiseSettingsModel: ObservableObject {
    @Published var selectedTab: BarwiseSettingsTab = .generalAndBackup
    @Published var permissionSnapshot: PermissionHealthSnapshot
    @Published var loginItemStatus: LoginItemStatus = .notRegistered
    @Published var isPaused = false
    @Published var isPresentationActive = false
    @Published var isManualPresentation = false
    @Published var isAutoPresentationEnabled = false
    @Published var isAutoResyncEnabled = false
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
    @Published var journalSnapshot: JournalSnapshot?
    @Published var stallDetectedTargets: [String] = []
    @Published var lastErrorMessage: String?
    @Published var recoveryNotice: String?
    @Published var backupNotice: String?

    // Phase 2 live settings & trigger controls
    @Published var barwiseBarConfig: BarwiseBarConfig = CoreBridge().defaultBarwiseBarConfig()
    @Published var resolvedBarwiseBarSpacing: ResolvedBarwiseBarSpacing = BarwiseBarLayoutMetrics.defaultResolvedSpacing(
        for: CoreBridge().defaultBarwiseBarConfig()
    )
    @Published var emptySpaceTriggers: EmptySpaceTriggerConfig = EmptySpaceTriggerConfig(
        clickEnabled: false,
        hoverEnabled: false,
        hoverDelayMs: 200
    )
    @Published var hotkeys: [HotkeyBinding] = []

    // Phase 3 appearance & overlay diagnostics
    @Published var appearanceConfig: AppearanceConfig
    @Published var builtinPresets: [MenuBarTheme] = []
    @Published var isSystemDarkMode: Bool = false
    @Published var isReduceTransparencyEnabled: Bool = false
    @Published var activeThemeDisplayName: String = "Off (Native macOS)"
    @Published var activeOverlaySummary: String = "0 active overlays"

    // Top menu bar horizontal item spacing
    @Published var menuBarSpacingConfig: MenuBarSpacingConfig
    @Published var menuBarSpacingPlan: SpacingWritePlan
    @Published var menuBarSpacingStatus: SpacingStatusSummary
    @Published var hasUnappliedSpacingChanges: Bool = false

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

    private let visibility: VisibilityCoordinator
    private let presentation: PresentationCoordinator
    private let overlay: OverlayCoordinator
    private let spacing: MenuBarSpacingCoordinator
    private let permissionHealth: PermissionHealthCoordinator
    private let loginItemManager: any LoginItemManaging
    private let screenProvider: ScreenGeometryProvider
    private let fileAccess: FileAccessManager
    private let accessibility: AccessibilityBridge

    private var syncCoalesceTask: Task<Void, Never>?
    private var pendingRefreshSystemHealth = false

    init(
        visibility: VisibilityCoordinator,
        presentation: PresentationCoordinator,
        overlay: OverlayCoordinator,
        spacing: MenuBarSpacingCoordinator,
        permissionHealth: PermissionHealthCoordinator,
        loginItemManager: any LoginItemManaging,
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
        self.screenProvider = screenProvider
        self.fileAccess = fileAccess
        self.accessibility = accessibility
        self.permissionSnapshot = permissionHealth.snapshot
        self.systemControls = visibility.core.allSystemControls()
        self.appearanceConfig = overlay.config
        self.builtinPresets = overlay.builtinPresets
        self.menuBarSpacingConfig = spacing.config
        self.menuBarSpacingPlan = spacing.writePlan
        self.menuBarSpacingStatus = spacing.statusSummary
        self.hasUnappliedSpacingChanges = spacing.hasUnappliedSessionChanges
        self.resolvedBarwiseBarSpacing = visibility.core.resolveBarwiseBarSpacing(config: visibility.config)
        syncFromCoordinators()
    }

    var coreBridge: CoreBridge { visibility.core }
    var currentLayoutConfig: LayoutConfig { visibility.config }

    var isAccessibilityTrusted: Bool { permissionSnapshot.isAccessibilityGranted }
    var hasControlCenterGrant: Bool { permissionSnapshot.hasControlCenterPlistAccess }
    var hasMenuBarLayoutGrant: Bool { permissionSnapshot.hasMenuBarLayoutPlistAccess }

    var offlineDisplayOverrides: [DisplayRevealSetting] {
        let connectedIDs = Set(connectedDisplays.map(\.displayID))
        return visibility.config.perDisplayRevealModes.filter { !connectedIDs.contains($0.displayId) }
    }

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

    func syncFromCoordinators(refreshSystemHealth: Bool = true) {
        let nextPermission = refreshSystemHealth ? permissionHealth.refresh() : permissionHealth.snapshot
        assignIfChanged(\.permissionSnapshot, nextPermission)
        if refreshSystemHealth {
            assignIfChanged(\.loginItemStatus, loginItemManager.currentStatus())
            assignIfChanged(\.connectedDisplays, screenProvider.connectedDisplayInfos())
            spacing.refreshSystemState()
        }
        assignIfChanged(\.isPaused, visibility.engineState.isPaused)
        assignIfChanged(\.isPresentationActive, presentation.isPresentationActive)
        assignIfChanged(\.isManualPresentation, presentation.isManualPresentationEnabled)
        assignIfChanged(\.isAutoPresentationEnabled, presentation.isAutoPresentationEnabled)
        assignIfChanged(\.isAutoResyncEnabled, visibility.config.autoResyncOnStall)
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
        assignIfChanged(\.lastErrorMessage, spacing.lastErrorMessage ?? overlay.lastErrorMessage ?? visibility.lastErrorMessage)
        assignIfChanged(\.recoveryNotice, visibility.recoveryNotice)
        if let overlayNotice = overlay.lastBackupNotice {
            assignIfChanged(\.backupNotice, overlayNotice)
        }
        assignIfChanged(\.barwiseBarConfig, visibility.config.barwiseBar)
        assignIfChanged(\.emptySpaceTriggers, visibility.config.emptySpaceTriggers)
        assignIfChanged(\.hotkeys, visibility.config.hotkeys)

        assignIfChanged(\.appearanceConfig, overlay.config)
        assignIfChanged(\.builtinPresets, overlay.builtinPresets)
        assignIfChanged(\.isSystemDarkMode, overlay.isDarkMode)
        assignIfChanged(\.isReduceTransparencyEnabled, overlay.isReduceTransparencyEnabled)
        let nextThemeName = overlay.activeThemeDisplayName()
        assignIfChanged(\.activeThemeDisplayName, nextThemeName)

        let visibleOverlays = overlay.renderPlans.filter(\.isVisible).count
        let nextOverlaySummary = "\(visibleOverlays) / \(overlay.renderPlans.count) display(s) styled — \(nextThemeName)"
        assignIfChanged(\.activeOverlaySummary, nextOverlaySummary)

        assignIfChanged(\.menuBarSpacingConfig, spacing.config)
        assignIfChanged(\.menuBarSpacingPlan, spacing.writePlan)
        assignIfChanged(\.menuBarSpacingStatus, spacing.statusSummary)
        assignIfChanged(\.hasUnappliedSpacingChanges, spacing.hasUnappliedSessionChanges)
        assignIfChanged(
            \.resolvedBarwiseBarSpacing,
            visibility.core.resolveBarwiseBarSpacing(config: visibility.config)
        )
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
            lastErrorMessage = nil
        } catch {
            loginItemStatus = loginItemManager.currentStatus()
            lastErrorMessage = "Launch at Login could not be updated: \(error.localizedDescription)"
        }
    }

    func openLoginItemsSettings() {
        loginItemManager.openLoginItemsSettings()
    }

    func openSetupAssistant(step: OnboardingStep = .welcome) {
        onOpenSetupAssistant?(step)
    }

    func requestAccessibility() {
        _ = accessibility.isTrusted(prompt: true)
        syncFromCoordinators()
    }

    func grantPlistAccess() {
        _ = fileAccess.grantAllMissingInteractive()
        visibility.refreshAndReconcile()
        syncFromCoordinators()
    }

    func grantSpecificPlist(_ target: MenuBarPlistTarget) {
        _ = fileAccess.grantInteractive(for: target)
        visibility.refreshAndReconcile()
        syncFromCoordinators()
    }

    func refresh() {
        visibility.refreshAndReconcile()
        overlay.recompute()
        syncFromCoordinators()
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
        do {
            try visibility.updateSection(target: target, section: section)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func setShowWhileFrontmost(_ enabled: Bool, for target: VisibilityTarget) {
        do {
            try visibility.updateShowWhileFrontmost(target: target, enabled: enabled)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func setNewAppDefault(_ rule: NewAppDefault) {
        do {
            try visibility.updateNewAppDefault(rule)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func setDefaultRevealMode(_ mode: RevealMode) {
        do {
            try visibility.updateDefaultRevealMode(mode)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func revealMode(forDisplayID displayID: String) -> RevealMode {
        visibility.config.perDisplayRevealModes
            .first(where: { $0.displayId == displayID })?.mode
            ?? visibility.config.defaultRevealMode
    }

    func setRevealMode(_ mode: RevealMode, forDisplayID displayID: String) {
        do {
            try visibility.updateDisplayRevealMode(displayID: displayID, mode: mode)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func clearDisplayRevealMode(displayID: String) {
        do {
            try visibility.clearDisplayRevealMode(displayID: displayID)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func resetLayoutRulesToDefault() {
        do {
            try visibility.resetLayoutRulesToDefault()
            backupNotice = "Reset layout rules to defaults and restored all Barwise-hidden items."
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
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
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func updateSeparator(_ separator: MenuBarSeparator) {
        do {
            try visibility.updateSeparator(separator)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func removeSeparator(id: String) {
        do {
            try visibility.removeSeparator(id: id)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func updateBarwiseBarOrder(_ order: [String]) {
        do {
            try visibility.updateBarwiseBarOrder(order)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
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
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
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
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func setAutoResync(_ enabled: Bool) {
        do {
            try visibility.updateAutoResyncOnStall(enabled)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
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

    func toggleInlineReveal(includeAlwaysHidden: Bool) {
        visibility.dispatch(.clickReveal(includeAlwaysHidden: includeAlwaysHidden))
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func restoreAll() {
        _ = visibility.restoreAllAndCloseJournal(pauseAfter: true)
        overlay.recompute()
        backupNotice = "Restored all Barwise-hidden menu bar items and paused Barwise."
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func resyncMenuBar() {
        _ = visibility.triggerMenuBarResync(forceManual: true)
        syncFromCoordinators(refreshSystemHealth: false)
    }

    // MARK: - Barwise Bar & Triggers

    func updateBarwiseBar(_ mutate: (inout BarwiseBarConfig) -> Void) {
        var next = visibility.config.barwiseBar
        mutate(&next)
        guard next != visibility.config.barwiseBar else { return }
        do {
            try visibility.updateBarwiseBarConfig(next)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func updateEmptySpaceTriggers(_ mutate: (inout EmptySpaceTriggerConfig) -> Void) {
        var next = visibility.config.emptySpaceTriggers
        mutate(&next)
        guard next != visibility.config.emptySpaceTriggers else { return }
        do {
            try visibility.updateEmptySpaceTriggers(next)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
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
            lastErrorMessage = nil
            onHotkeysChanged?()
        } catch {
            lastErrorMessage = error.localizedDescription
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
            lastErrorMessage = nil
            onHotkeysChanged?()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func resetDefaultHotkeys() {
        do {
            try visibility.resetDefaultHotkeys()
            lastErrorMessage = nil
            onHotkeysChanged?()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func openQuickSearch() { onOpenQuickSearch?() }
    func rebuildBoundsCache() { onRebuildBoundsCache?() }
    func exportDiagnosticReport() { onExportDiagnosticReport?() }

    // MARK: - Appearance & Backup (.barwise.json)

    func setMenuBarStylingEnabled(_ enabled: Bool) {
        guard enabled != overlay.config.menuBarStylingEnabled else { return }
        do {
            try overlay.setStylingEnabled(enabled)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func selectTheme(id: String) {
        do {
            try overlay.selectTheme(id: id, enableStyling: true)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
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

    func updateActiveStyle(darkMode: Bool, style: MenuBarStyle) {
        guard style != overlay.styleForEditing(darkMode: darkMode) else { return }
        do {
            try overlay.updateActiveStyle(forDarkMode: darkMode, style: style)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func saveCurrentAsCustomTheme(name: String) {
        do {
            try overlay.saveCurrentAsCustomTheme(name: name)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func deleteCustomTheme(id: String) {
        do {
            try overlay.deleteCustomTheme(id: id)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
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
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func resetAppearanceToDefault(preserveCustomThemes: Bool) {
        do {
            try overlay.resetAppearanceToDefault(preserveCustomThemes: preserveCustomThemes)
            backupNotice = preserveCustomThemes
                ? "Reset appearance to defaults (kept custom themes)."
                : "Reset appearance to defaults and removed custom themes."
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    // MARK: - Top Menu Bar Horizontal Item Spacing

    func selectMenuBarSpacingPreset(_ preset: MenuBarSpacingPreset) {
        do {
            try spacing.selectPreset(preset)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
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
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func applyCurrentMenuBarSpacingToSystem() {
        do {
            try spacing.applyCurrentConfigToSystem()
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func restorePreBarwiseMenuBarSpacing() {
        do {
            try spacing.restorePreBarwiseBaseline()
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators(refreshSystemHealth: false)
    }

    func resetMenuBarSpacingToNormal() {
        do {
            try spacing.resetToNormalDefault()
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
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
                // Seed independent spacing from current top menu bar spacing so switching is seamless.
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
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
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
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
            syncFromCoordinators(refreshSystemHealth: false)
        }
    }

    func previewLiveBarwiseBarSpacing(_ preview: ResolvedBarwiseBarSpacing?) {
        onPreviewLiveBarwiseBarSpacing?(preview)
    }

    func exportConfigBundleInteractive() {
        do {
            let json = try overlay.exportBundleJSON()
            let panel = NSSavePanel()
            panel.title = "Export Barwise Configuration"
            panel.message = "Save layout rules, triggers, presets, and custom themes as a schema-versioned .barwise.json file."
            panel.nameFieldStringValue = "Barwise-Backup.barwise.json"
            panel.allowedContentTypes = [.json]
            panel.canCreateDirectories = true

            NSApp.activate()
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            try json.write(to: destination, atomically: true, encoding: .utf8)
            backupNotice = "Exported backup to \(destination.lastPathComponent)."
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func importConfigBundleInteractive(mode: ImportMode) {
        let panel = NSOpenPanel()
        panel.title = mode == .fullConfig ? "Import Full Barwise Config" : "Import Barwise Themes Only"
        panel.message = mode == .fullConfig
            ? "Select a .barwise.json file to restore layout rules, triggers, and appearance themes."
            : "Select a .barwise.json file to import appearance settings and custom themes without changing your layout rules."
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let payload = try String(contentsOf: url, encoding: .utf8)
            let result = try overlay.importBundleJSON(payload, mode: mode)
            if mode == .fullConfig {
                onHotkeysChanged?()
                spacing.refreshSystemState()
            }
            backupNotice = result.summary
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators()
    }
}

/// Hosts the native macOS vertical-sidebar Barwise Settings window.
@MainActor
final class BarwiseSettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    let model: BarwiseSettingsModel

    init(
        visibility: VisibilityCoordinator,
        presentation: PresentationCoordinator,
        overlay: OverlayCoordinator,
        spacing: MenuBarSpacingCoordinator,
        permissionHealth: PermissionHealthCoordinator,
        loginItemManager: any LoginItemManaging,
        screenProvider: ScreenGeometryProvider,
        fileAccess: FileAccessManager,
        accessibility: AccessibilityBridge
    ) {
        self.model = BarwiseSettingsModel(
            visibility: visibility,
            presentation: presentation,
            overlay: overlay,
            spacing: spacing,
            permissionHealth: permissionHealth,
            loginItemManager: loginItemManager,
            screenProvider: screenProvider,
            fileAccess: fileAccess,
            accessibility: accessibility
        )
        super.init()
    }

    var isVisible: Bool {
        window?.isVisible ?? false
    }

    func scheduleSyncFromCoordinators(refreshSystemHealth: Bool = false) {
        guard isVisible else { return }
        model.scheduleSyncFromCoordinators(refreshSystemHealth: refreshSystemHealth)
    }

    func close() {
        model.cancelPendingSync()
        window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.cancelPendingSync()
    }

    func showOrFocus(tab: BarwiseSettingsTab? = nil) {
        if let tab {
            model.selectedTab = tab
        }
        model.syncFromCoordinators(refreshSystemHealth: true)

        if let existing = window {
            NSApp.activate()
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let view = BarwiseSettingsRootView(model: model)
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "Barwise Settings"
        win.setContentSize(NSSize(width: 920, height: 670))
        win.minSize = NSSize(width: 780, height: 560)
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        window = win

        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Vertical-Sidebar Settings View

private struct BarwiseSettingsRootView: View {
    @ObservedObject var model: BarwiseSettingsModel
    @State private var confirmEmergencyRestore: Bool = false

    var body: some View {
        HStack(spacing: 0) {
            sidebarRail
            Divider()
            detailPane
        }
        .frame(minWidth: 780, minHeight: 560)
        .alert("Restore All Menu Bar Items?", isPresented: $confirmEmergencyRestore) {
            Button("Cancel", role: .cancel) {}
            Button("Restore All & Pause", role: .destructive) {
                model.restoreAll()
            }
        } message: {
            Text("Barwise will restore every menu bar app and system control it hid back to its original pre-Barwise state and pause itself.")
        }
    }

    private var sidebarRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: model.permissionSnapshot.isDegraded ? "exclamationmark.triangle.fill" : "menubar.rectangle")
                    .font(.title3)
                    .foregroundStyle(model.permissionSnapshot.isDegraded ? .orange : Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Barwise")
                        .font(.headline)
                    Text(sidebarStatusText)
                        .font(.caption2)
                        .foregroundStyle(sidebarStatusColor)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)

            List(BarwiseSettingsTab.allCases, selection: $model.selectedTab) { tab in
                Label(tab.title, systemImage: tab.symbolName)
                    .tag(tab)
                    .padding(.vertical, 3)
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
        .frame(width: 220)
        .background(.regularMaterial)
    }

    private var sidebarStatusText: String {
        if model.permissionSnapshot.isDegraded {
            return "Degraded (\(model.permissionSnapshot.grantedCount)/3)"
        }
        if model.isPaused { return "Paused" }
        if model.isPresentationActive { return "Presentation" }
        return "Active"
    }

    private var sidebarStatusColor: Color {
        if model.permissionSnapshot.isDegraded || model.isPaused {
            return .orange
        }
        return .secondary
    }

    private var detailPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.permissionSnapshot.isDegraded
                || model.lastErrorMessage != nil
                || model.recoveryNotice != nil
                || model.backupNotice != nil
                || !model.stallDetectedTargets.isEmpty
            {
                noticesHeader
                Divider()
            }

            Group {
                switch model.selectedTab {
                case .generalAndBackup:
                    generalAndBackupTab
                case .menuBarLayout:
                    VisualLayoutEditorView(model: model)
                case .barwiseBarAndTriggers:
                    barwiseBarAndTriggersTab
                case .appearance:
                    AppearanceSettingsView(model: model)
                case .diagnostics:
                    diagnosticsTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var noticesHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.permissionSnapshot.isDegraded {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.permissionSnapshot.degradedBannerTitle)
                            .font(.caption.bold())
                        Text(model.permissionSnapshot.degradedBannerDetail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open Setup Assistant...") {
                        let firstStep: OnboardingStep = model.permissionSnapshot.isAccessibilityGranted
                            ? .menuBarFiles
                            : .accessibility
                        model.openSetupAssistant(step: firstStep)
                    }
                    .font(.caption)
                }
                .padding(8)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if !model.stallDetectedTargets.isEmpty {
                HStack {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .foregroundStyle(.orange)
                    Text("MenuBarAgent stall detected for: \(model.stallDetectedTargets.joined(separator: ", "))")
                        .font(.caption)
                    Spacer()
                    Button("Re-sync Menu Bar") { model.resyncMenuBar() }
                }
            }
            if let backup = model.backupNotice {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(backup)
                        .font(.caption)
                }
            }
            if let notice = model.recoveryNotice {
                Text("Recovery: \(notice)")
                    .font(.caption)
                    .foregroundStyle(.blue)
            }
            if let err = model.lastErrorMessage {
                Text("Error: \(err)")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.secondary.opacity(0.06))
    }

    // MARK: - Tab 1: General & Backup

    private var generalAndBackupTab: some View {
        Form {
            SwiftUI.Section("Startup") {
                Toggle(
                    "Launch Barwise at Login",
                    isOn: Binding(
                        get: { model.loginItemStatus.isEnabled },
                        set: { model.setLaunchAtLogin($0) }
                    )
                )

                HStack {
                    Text("Login Item Status")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(model.loginItemStatus.displaySummary)
                        .font(.caption)
                        .foregroundStyle(model.loginItemStatus == .requiresApproval ? .orange : .secondary)
                    if model.loginItemStatus == .requiresApproval {
                        Button("Open Login Items...") {
                            model.openLoginItemsSettings()
                        }
                        .font(.caption)
                    }
                }
            }

            SwiftUI.Section("Permissions & Setup") {
                HStack(spacing: 10) {
                    permissionPill(title: "Accessibility", granted: model.isAccessibilityTrusted) {
                        model.requestAccessibility()
                    }
                    permissionPill(title: "controlcenter.plist", granted: model.hasControlCenterGrant) {
                        model.grantSpecificPlist(.controlCenter)
                    }
                    permissionPill(title: "MenuBar.plist", granted: model.hasMenuBarLayoutGrant) {
                        model.grantSpecificPlist(.menuBarLayout)
                    }
                    Spacer()
                    Button("Refresh") { model.refresh() }
                }

                HStack(spacing: 10) {
                    Button("Re-run Setup Assistant...") {
                        model.openSetupAssistant(step: .welcome)
                    }
                    if !model.hasControlCenterGrant || !model.hasMenuBarLayoutGrant {
                        Button("Grant Missing Files...") {
                            model.grantPlistAccess()
                        }
                    }
                }
            }

            SwiftUI.Section("Quick Controls & Modes") {
                HStack(spacing: 10) {
                    Button(model.isPaused ? "Resume Barwise" : "Pause Barwise") {
                        model.togglePaused()
                    }
                    Button(model.isManualPresentation ? "Exit Presentation Mode" : "Enter Presentation Mode") {
                        model.togglePresentation()
                    }
                    Button(model.isInlineRevealed ? "Conceal Revealed" : "Toggle Reveal") {
                        model.toggleInlineReveal(includeAlwaysHidden: false)
                    }
                    Button("Quick Search") {
                        model.openQuickSearch()
                    }
                }

                Toggle(
                    "Auto-Enable Presentation Mode on Display Mirroring or Screen Sharing",
                    isOn: Binding(
                        get: { model.isAutoPresentationEnabled },
                        set: { model.setAutoPresentation($0) }
                    )
                )

                Toggle(
                    "Auto Re-sync MenuBarAgent on Stall (rate-limited 1 / 30s)",
                    isOn: Binding(
                        get: { model.isAutoResyncEnabled },
                        set: { model.setAutoResync($0) }
                    )
                )
            }

            SwiftUI.Section("Backup, Restore & Diagnostics") {
                Text("Export or import a schema-versioned .barwise.json bundle. Importing preserves rules for apps that are not currently installed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button("Export .barwise.json...") {
                        model.exportConfigBundleInteractive()
                    }
                    Button("Import Full Config...") {
                        model.importConfigBundleInteractive(mode: .fullConfig)
                    }
                    Button("Import Themes Only...") {
                        model.importConfigBundleInteractive(mode: .themesOnly)
                    }
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Diagnostic Support Report")
                            .font(.subheadline.weight(.medium))
                        Text("Exports recent Barwise Unified Logs and a path-redacted state summary.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Export Diagnostic Report...") {
                        model.exportDiagnosticReport()
                    }
                }
            }

            SwiftUI.Section("Safety & Crash-Recovery Journal") {
                if let snap = model.journalSnapshot {
                    LabeledContent("Journal Status", value: snap.status == .open ? "Open (active mutations)" : "Cleanly Closed")
                    LabeledContent("Tracked Baseline Entries", value: "\(snap.entryCount)")
                    LabeledContent("Recent Crash Recoveries (60s)", value: "\(snap.recentCrashCount)")
                } else {
                    Text("No journal mutations recorded yet.")
                        .foregroundStyle(.secondary)
                }

                Button("Emergency: Restore All Menu Bar Items...") {
                    confirmEmergencyRestore = true
                }
                .tint(.red)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 3: Barwise Bar & Triggers

    private var barwiseBarAndTriggersTab: some View {
        Form {
            SwiftUI.Section("Barwise Bar Floating Panel") {
                Picker(
                    "Panel Position",
                    selection: Binding(
                        get: { model.barwiseBarConfig.position },
                        set: { newValue in model.updateBarwiseBar { $0.position = newValue } }
                    )
                ) {
                    Text("Under Barwise Icon").tag(BarwiseBarPosition.underIcon)
                    Text("Centered Under Notch").tag(BarwiseBarPosition.underNotch)
                    Text("Right Edge").tag(BarwiseBarPosition.rightEdge)
                    Text("At Cursor").tag(BarwiseBarPosition.atCursor)
                }

                Picker(
                    "Auto-Hide Behavior",
                    selection: Binding(
                        get: { model.barwiseBarConfig.autoHide },
                        set: { newValue in model.updateBarwiseBar { $0.autoHide = newValue } }
                    )
                ) {
                    Text("Outside Click or Esc").tag(AutoHideStrategy.outsideClickOrEscape)
                    Text("Pointer Leaves Panel").tag(AutoHideStrategy.pointerLeave)
                    Text("Delayed Timer").tag(AutoHideStrategy.delayedTimer)
                    Text("Manual Toggle Only").tag(AutoHideStrategy.manualToggle)
                }

                HStack {
                    Text("Icon Size: \(model.barwiseBarConfig.iconSizePt) pt")
                    Spacer()
                    Slider(
                        value: Binding(
                            get: { Double(model.barwiseBarConfig.iconSizePt) },
                            set: { val in model.updateBarwiseBar { $0.iconSizePt = UInt32(val.rounded()) } }
                        ),
                        in: 16...36,
                        step: 2
                    )
                    .frame(width: 210)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Item Spacing")
                        Text(model.barwiseBarSpacingSummaryLabel)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Customize in Appearance →") {
                        model.selectedTab = .appearance
                    }
                    .font(.caption)
                }

                HStack {
                    Text("Horizontal Padding: \(model.barwiseBarConfig.horizontalPaddingPt) pt")
                    Spacer()
                    Slider(
                        value: Binding(
                            get: { Double(model.barwiseBarConfig.horizontalPaddingPt) },
                            set: { val in model.updateBarwiseBar { $0.horizontalPaddingPt = UInt32(val.rounded()) } }
                        ),
                        in: 0...32,
                        step: 1
                    )
                    .frame(width: 210)
                }

                HStack {
                    Text("Vertical Padding: \(model.barwiseBarConfig.verticalPaddingPt) pt")
                    Spacer()
                    Slider(
                        value: Binding(
                            get: { Double(model.barwiseBarConfig.verticalPaddingPt) },
                            set: { val in model.updateBarwiseBar { $0.verticalPaddingPt = UInt32(val.rounded()) } }
                        ),
                        in: 0...24,
                        step: 1
                    )
                    .frame(width: 210)
                }

                Toggle(
                    "Show App / Item Labels Under Icons",
                    isOn: Binding(
                        get: { model.barwiseBarConfig.showLabels },
                        set: { val in model.updateBarwiseBar { $0.showLabels = val } }
                    )
                )

                Toggle(
                    "Hover Barwise Icon to Reveal",
                    isOn: Binding(
                        get: { model.barwiseBarConfig.hoverAnchorToReveal },
                        set: { val in model.updateBarwiseBar { $0.hoverAnchorToReveal = val } }
                    )
                )

                HStack {
                    Text("Auto-Hide Delay: \(model.barwiseBarConfig.autoHideDelayMs) ms")
                    Spacer()
                    Slider(
                        value: Binding(
                            get: { Double(model.barwiseBarConfig.autoHideDelayMs) },
                            set: { val in model.updateBarwiseBar { $0.autoHideDelayMs = UInt64(val.rounded()) } }
                        ),
                        in: 200...5000,
                        step: 100
                    )
                    .frame(width: 210)
                }
            }

            SwiftUI.Section("Empty Menu Bar Space Triggers") {
                Toggle(
                    "Click Empty Menu Bar Space to Reveal",
                    isOn: Binding(
                        get: { model.emptySpaceTriggers.clickEnabled },
                        set: { val in model.updateEmptySpaceTriggers { $0.clickEnabled = val } }
                    )
                )

                Toggle(
                    "Hover Empty Menu Bar Space to Reveal",
                    isOn: Binding(
                        get: { model.emptySpaceTriggers.hoverEnabled },
                        set: { val in model.updateEmptySpaceTriggers { $0.hoverEnabled = val } }
                    )
                )

                HStack {
                    Text("Hover Delay: \(model.emptySpaceTriggers.hoverDelayMs) ms")
                    Spacer()
                    Slider(
                        value: Binding(
                            get: { Double(model.emptySpaceTriggers.hoverDelayMs) },
                            set: { val in model.updateEmptySpaceTriggers { $0.hoverDelayMs = UInt64(val.rounded()) } }
                        ),
                        in: 50...1000,
                        step: 50
                    )
                    .frame(width: 210)
                }
            }

            SwiftUI.Section("Global Keyboard Shortcuts") {
                ForEach(model.hotkeys, id: \.action) { binding in
                    HStack {
                        Toggle(
                            hotkeyActionTitle(binding.action),
                            isOn: Binding(
                                get: { binding.enabled },
                                set: { model.setHotkeyEnabled(binding.action, enabled: $0) }
                            )
                        )
                        Spacer()
                        Picker(
                            "",
                            selection: Binding(
                                get: { binding.displayLabel },
                                set: { newLabel in
                                    if let preset = HotkeyPresetOption.presets(for: binding.action)
                                        .first(where: { $0.label == newLabel })
                                    {
                                        model.setHotkeyPreset(binding.action, preset: preset)
                                    }
                                }
                            )
                        ) {
                            let presets = HotkeyPresetOption.presets(for: binding.action)
                            if !presets.contains(where: { $0.label == binding.displayLabel }) {
                                Text(binding.displayLabel).tag(binding.displayLabel)
                            }
                            ForEach(presets, id: \.label) { preset in
                                Text(preset.label).tag(preset.label)
                            }
                        }
                        .frame(width: 110)
                    }
                }

                Button("Reset Default Shortcuts (⌃⌥B, ⌃⌥⇧B, ⌃⌥⌘K, ⌃⌥P)") {
                    model.resetDefaultHotkeys()
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 5: Diagnostics

    private var diagnosticsTab: some View {
        Form {
            SwiftUI.Section("System & Overlay Status") {
                LabeledContent("Permission Health", value: model.permissionSnapshot.isHealthy ? "Healthy (3/3)" : model.permissionSnapshot.degradedBannerTitle)
                LabeledContent("Active Overlays", value: model.activeOverlaySummary)
                LabeledContent("System Appearance", value: model.isSystemDarkMode ? "Dark Mode" : "Light Mode")
                LabeledContent("Reduce Transparency", value: model.isReduceTransparencyEnabled ? "Enabled" : "Off")
                LabeledContent("Connected Displays", value: "\(model.connectedDisplays.count)")
            }

            SwiftUI.Section("Support & Troubleshooting") {
                Button("Export Diagnostic Report...") {
                    model.exportDiagnosticReport()
                }
                Button("Rebuild AX Bounds Cache") {
                    model.rebuildBoundsCache()
                }
                Button("Manual Re-sync MenuBarAgent") {
                    model.resyncMenuBar()
                }
                Button("Copy Unified Log Command") {
                    model.onCopyLogCommand?()
                }
            }

            SwiftUI.Section("Developer & VM Verification Probes") {
                Button("Open Overlay Level Probe HUD...") {
                    model.onOpenOverlayProbeHUD?()
                }
                Button("Export Sanitized Plist Fixtures...") {
                    model.onExportSanitizedPlists?()
                }
                Button("Run UniFFI Round-Trip Check") {
                    model.onRunUniFFIRoundTrip?()
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Shared Helpers

    private func permissionPill(title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(granted ? .green : .orange)
                Text(title)
                    .font(.caption)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.5), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Click to grant or re-grant \(title)")
    }

    private func hotkeyActionTitle(_ action: HotkeyAction) -> String {
        switch action {
        case .toggleReveal: return "Toggle Barwise Bar / Reveal"
        case .toggleRevealAlwaysHidden: return "Reveal + Always Hidden"
        case .quickSearch: return "Open Quick Keyboard Search"
        case .togglePresentationMode: return "Toggle Presentation Mode"
        }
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
