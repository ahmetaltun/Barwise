@_exported import BarwiseCoreBindings
import Foundation

/// Disambiguated alias for Rust `Section` when importing `SwiftUI` (which also defines `Section`).
public typealias MenuBarSection = BarwiseCoreBindings.Section
/// Disambiguated aliases for Rust geometry primitives when importing `AppKit`/`CoreGraphics`.
public typealias BarwisePoint = BarwiseCoreBindings.Point
public typealias BarwiseSize = BarwiseCoreBindings.Size
public typealias BarwiseRect = BarwiseCoreBindings.Rect

/// Swift-side snapshot of the Rust core health report.
public struct CoreHealthSnapshot: Equatable, Hashable, Sendable {
    public var version: String
    public var targetArch: String
    public var status: String

    public init(version: String, targetArch: String, status: String) {
        self.version = version
        self.targetArch = targetArch
        self.status = status
    }

    public var summaryText: String {
        "v\(version) (\(targetArch)) — \(status)"
    }
}

/// Errors surfaced by `CoreBridge`, mapped exhaustively from UniFFI `BarwiseError`.
public enum CoreBridgeError: Error, LocalizedError, Equatable, Sendable {
    case invalidInput(String)
    case plistParse(String)
    case plistPatch(String)
    case entryNotFound(target: String, message: String)
    case protectedTarget(target: String, message: String)
    case moveBudgetExceeded(required: UInt32, budget: UInt32, message: String)
    case journalIO(String)
    case journalCorrupt(String)
    case statePersistence(String)
    case schemaVersionUnsupported(found: UInt32, supported: UInt32, message: String)
    case configImport(String)
    case internalError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let message):
            return "Invalid input: \(message)"
        case .plistParse(let message):
            return "Failed to parse macOS menu bar plist: \(message)"
        case .plistPatch(let message):
            return "Failed to patch macOS menu bar plist: \(message)"
        case .entryNotFound(let target, let message):
            return "Menu bar entry '\(target)' was not found: \(message)"
        case .protectedTarget(let target, let message):
            return "Protected menu bar item '\(target)' cannot be modified: \(message)"
        case .moveBudgetExceeded(let required, let budget, let message):
            return "Reorder exceeded move budget (\(required) > \(budget)): \(message)"
        case .journalIO(let message):
            return "Crash-recovery journal I/O error: \(message)"
        case .journalCorrupt(let message):
            return "Crash-recovery journal is corrupt: \(message)"
        case .statePersistence(let message):
            return "Failed to load or save Barwise layout settings: \(message)"
        case .schemaVersionUnsupported(let found, let supported, let message):
            return "Unsupported Barwise config schema v\(found) (supported: v\(supported)): \(message)"
        case .configImport(let message):
            return "Failed to import Barwise config: \(message)"
        case .internalError(let message):
            return "Internal core error: \(message)"
        }
    }
}

/// Thin, `Sendable` Swift wrapper around the generated UniFFI bindings for `barwise-core`.
public struct CoreBridge: Sendable {
    public static let defaultMoveBudget: UInt32 = 16
    public static let frontmostDwellMilliseconds: UInt64 = 500
    public static let stallCheckDelayMilliseconds: UInt64 = 1_500
    public static let resyncCooldownMilliseconds: UInt64 = 30_000

    public init() {}

    // MARK: - Health

    public func version() -> String {
        BarwiseCoreBindings.coreVersion()
    }

    public func coreVersion() -> String {
        version()
    }

    public func health() -> CoreHealthSnapshot {
        let health = BarwiseCoreBindings.coreHealth()
        return CoreHealthSnapshot(
            version: health.version,
            targetArch: health.targetArch,
            status: health.status
        )
    }

    public func coreHealth() -> CoreHealthSnapshot {
        health()
    }

    /// Trims and returns `message` via the Rust core, rejecting empty input.
    public func echoChecked(message: String) throws -> String {
        try mapError {
            try BarwiseCoreBindings.echoChecked(message: message)
        }
    }

    // MARK: - Plist Store (1.1)

    public func parseTrackedApplicationsBlob(_ blob: Data) throws -> [TrackedAppEntry] {
        try mapError {
            try BarwiseCoreBindings.parseTrackedApplicationsBlob(blob: blob)
        }
    }

    public func patchTrackedApplicationsBlob(
        _ blob: Data,
        patches: [TrackedAppPatch]
    ) throws -> TrackedPatchResult {
        try mapError {
            try BarwiseCoreBindings.patchTrackedApplicationsBlob(blob: blob, patches: patches)
        }
    }

    public func parseControlCenterPlist(_ plistBytes: Data) throws -> [TrackedAppEntry] {
        try mapError {
            try BarwiseCoreBindings.parseControlCenterPlist(plistBytes: plistBytes)
        }
    }

    public func patchControlCenterPlist(
        _ plistBytes: Data,
        patches: [TrackedAppPatch]
    ) throws -> TrackedPatchResult {
        try mapError {
            try BarwiseCoreBindings.patchControlCenterPlist(plistBytes: plistBytes, patches: patches)
        }
    }

    public func parsePreferredPositionsPlist(_ plistBytes: Data) throws -> [PositionEntry] {
        try mapError {
            try BarwiseCoreBindings.parsePreferredPositionsPlist(plistBytes: plistBytes)
        }
    }

    public func parsePreferredPositionsDictBlob(_ blob: Data) throws -> [PositionEntry] {
        try mapError {
            try BarwiseCoreBindings.parsePreferredPositionsDictBlob(blob: blob)
        }
    }

    public func patchPreferredPositionsPlist(
        _ plistBytes: Data,
        patches: [PositionEntry]
    ) throws -> Data {
        try mapError {
            try BarwiseCoreBindings.patchPreferredPositionsPlist(plistBytes: plistBytes, patches: patches)
        }
    }

    public func patchPreferredPositionsDictBlob(
        _ blob: Data,
        patches: [PositionEntry]
    ) throws -> Data {
        try mapError {
            try BarwiseCoreBindings.patchPreferredPositionsDictBlob(blob: blob, patches: patches)
        }
    }

    // MARK: - Layout & Midpoint Solver (1.2)

    public func allSystemControls() -> [SystemControlDescriptor] {
        BarwiseCoreBindings.allSystemControls()
    }

    public func isProtectedAppID(_ id: String) -> Bool {
        BarwiseCoreBindings.isProtectedAppId(id: id)
    }

    public func defaultLayoutConfig() -> LayoutConfig {
        BarwiseCoreBindings.defaultLayoutConfig()
    }

    public func setSection(
        config: LayoutConfig,
        target: VisibilityTarget,
        section: Section
    ) throws -> LayoutConfig {
        try mapError {
            try BarwiseCoreBindings.layoutSetSection(config: config, target: target, section: section)
        }
    }

    public func setShowWhileFrontmost(
        config: LayoutConfig,
        target: VisibilityTarget,
        enabled: Bool
    ) throws -> LayoutConfig {
        try mapError {
            try BarwiseCoreBindings.layoutSetShowWhileFrontmost(
                config: config,
                target: target,
                enabled: enabled
            )
        }
    }

    public func setDisplayRevealMode(
        config: LayoutConfig,
        displayID: String,
        mode: RevealMode
    ) throws -> LayoutConfig {
        try mapError {
            try BarwiseCoreBindings.layoutSetDisplayRevealMode(
                config: config,
                displayId: displayID,
                mode: mode
            )
        }
    }

    public func clearDisplayRevealMode(
        config: LayoutConfig,
        displayID: String
    ) -> LayoutConfig {
        BarwiseCoreBindings.layoutClearDisplayRevealMode(
            config: config,
            displayId: displayID
        )
    }

    public func resetLayoutRulesToDefault(config: LayoutConfig) -> LayoutConfig {
        BarwiseCoreBindings.layoutResetRulesToDefault(config: config)
    }

    public func defaultBarwiseBarConfig() -> BarwiseBarConfig {
        BarwiseCoreBindings.defaultBarwiseBarConfig()
    }

    public func defaultEmptySpaceTriggerConfig() -> EmptySpaceTriggerConfig {
        BarwiseCoreBindings.defaultEmptySpaceTriggerConfig()
    }

    public func defaultHotkeyBindings() -> [HotkeyBinding] {
        BarwiseCoreBindings.defaultHotkeyBindings()
    }

    // MARK: - Passive Visual Separators

    public func separatorAutosaveName(_ id: String) -> String {
        BarwiseCoreBindings.separatorAutosaveName(id: id)
    }

    public func separatorBarwiseBarItemID(_ id: String) -> String {
        BarwiseCoreBindings.separatorBarwiseBarItemId(id: id)
    }

    public func separatorShortBadge(_ id: String) -> String {
        BarwiseCoreBindings.separatorShortBadge(id: id)
    }

    public func separatorDisplayName(_ separator: MenuBarSeparator) -> String {
        BarwiseCoreBindings.separatorDisplayName(separator: separator)
    }

    public func defaultSeparatorWidthPt(for style: SeparatorStyle) -> UInt32 {
        BarwiseCoreBindings.defaultSeparatorWidthPt(style: style)
    }

    public func defaultSeparatorSideSpacePt() -> UInt32 {
        BarwiseCoreBindings.defaultSeparatorSideSpacePt()
    }

    public func minSeparatorSideSpacePt() -> UInt32 {
        BarwiseCoreBindings.minSeparatorSideSpacePt()
    }

    public func separatorCoreWidthPt(_ separator: MenuBarSeparator) -> UInt32 {
        BarwiseCoreBindings.separatorCoreWidthPt(separator: separator)
    }

    public func separatorTotalWidthPt(_ separator: MenuBarSeparator) -> UInt32 {
        BarwiseCoreBindings.separatorTotalWidthPt(separator: separator)
    }

    public func addSeparator(
        config: LayoutConfig,
        separator: MenuBarSeparator
    ) throws -> LayoutConfig {
        try mapError {
            try BarwiseCoreBindings.layoutAddSeparator(config: config, separator: separator)
        }
    }

    public func updateSeparator(
        config: LayoutConfig,
        separator: MenuBarSeparator
    ) throws -> LayoutConfig {
        try mapError {
            try BarwiseCoreBindings.layoutUpdateSeparator(config: config, separator: separator)
        }
    }

    public func removeSeparator(
        config: LayoutConfig,
        separatorID: String
    ) throws -> LayoutConfig {
        try mapError {
            try BarwiseCoreBindings.layoutRemoveSeparator(config: config, separatorId: separatorID)
        }
    }

    public func updateBarwiseBar(
        config: LayoutConfig,
        barwiseBar: BarwiseBarConfig
    ) throws -> LayoutConfig {
        try mapError {
            try BarwiseCoreBindings.layoutUpdateBarwiseBar(
                config: config,
                barwiseBar: barwiseBar
            )
        }
    }

    public func updateEmptySpaceTriggers(
        config: LayoutConfig,
        triggers: EmptySpaceTriggerConfig
    ) throws -> LayoutConfig {
        try mapError {
            try BarwiseCoreBindings.layoutUpdateEmptySpaceTriggers(
                config: config,
                triggers: triggers
            )
        }
    }

    public func setHotkey(
        config: LayoutConfig,
        binding: HotkeyBinding
    ) throws -> LayoutConfig {
        try mapError {
            try BarwiseCoreBindings.layoutSetHotkey(
                config: config,
                binding: binding
            )
        }
    }

    public func setBarwiseBarOrder(
        config: LayoutConfig,
        order: [String]
    ) throws -> LayoutConfig {
        try mapError {
            try BarwiseCoreBindings.layoutSetBarwiseBarOrder(
                config: config,
                order: order
            )
        }
    }

    // MARK: - Geometry & Window Classification (2.1, 2.2, 2.3, 2.4)

    public func isUtilityOverlayWindow(_ window: WindowSnapshot) -> Bool {
        BarwiseCoreBindings.isUtilityOverlayWindow(window: window)
    }

    public func detectOpenPopoverWindows(
        ownerPID: Int32,
        windows: [WindowSnapshot],
        menuBarBottomY: Double,
        screenBounds: BarwiseRect
    ) -> [ClassifiedPopoverWindow] {
        BarwiseCoreBindings.detectOpenPopoverWindows(
            ownerPid: ownerPID,
            windows: windows,
            menuBarBottomY: menuBarBottomY,
            screenBounds: screenBounds
        )
    }

    public func classifyMenuBarPoint(
        point: BarwisePoint,
        display: DisplayMenuBarGeometry,
        appMenuFrames: [BarwiseRect],
        statusItemFrames: [BarwiseRect]
    ) -> EmptySpaceHitResult {
        BarwiseCoreBindings.classifyMenuBarPoint(
            point: point,
            display: display,
            appMenuFrames: appMenuFrames,
            statusItemFrames: statusItemFrames
        )
    }

    public func computeBarwiseBarFrame(
        position: BarwiseBarPosition,
        panelSize: BarwiseSize,
        anchorFrame: BarwiseRect?,
        cursorPoint: BarwisePoint?,
        display: DisplayMenuBarGeometry,
        topGap: Double = 6.0,
        horizontalMargin: Double = 8.0
    ) -> BarwiseRect {
        BarwiseCoreBindings.computeBarwiseBarFrame(
            position: position,
            panelSize: panelSize,
            anchorFrame: anchorFrame,
            cursorPoint: cursorPoint,
            display: display,
            topGap: topGap,
            horizontalMargin: horizontalMargin
        )
    }

    public func computeDragInsertionSlot(
        cursorX: Double,
        visibleSlots: [MenuBarSlotFrame]
    ) -> DragInsertionSlot? {
        BarwiseCoreBindings.computeDragInsertionSlot(
            cursorX: cursorX,
            visibleSlots: visibleSlots
        )
    }

    public func isDisplayFullscreenOrMenuHidden(
        displayBounds: BarwiseRect,
        onscreenWindows: [WindowSnapshot],
        barwisePID: Int32,
        dockPID: Int32
    ) -> Bool {
        BarwiseCoreBindings.isDisplayFullscreenOrMenuHidden(
            displayBounds: displayBounds,
            onscreenWindows: onscreenWindows,
            barwisePid: barwisePID,
            dockPid: dockPID
        )
    }

    // MARK: - Quick Keyboard Search (2.5)

    public func fuzzySearchItems(
        query: String,
        items: [SearchableItem],
        limit: UInt32 = 25
    ) -> [SearchMatch] {
        BarwiseCoreBindings.fuzzySearchItems(query: query, items: items, limit: limit)
    }

    public func loadLayoutConfig(path: String) throws -> LayoutConfig {
        try mapError {
            try BarwiseCoreBindings.loadLayoutConfig(path: path)
        }
    }

    public func saveLayoutConfig(path: String, config: LayoutConfig) throws {
        try mapError {
            try BarwiseCoreBindings.saveLayoutConfig(path: path, config: config)
        }
    }

    public func solveMidpointReorder(
        currentPositions: [PositionEntry],
        movedKey: String,
        rightNeighbor: String?,
        leftNeighbor: String?,
        moveBudget: UInt32 = CoreBridge.defaultMoveBudget
    ) throws -> SolveOrderResult {
        try mapError {
            try BarwiseCoreBindings.solveMidpointReorder(
                currentPositions: currentPositions,
                movedKey: movedKey,
                rightNeighbor: rightNeighbor,
                leftNeighbor: leftNeighbor,
                moveBudget: moveBudget
            )
        }
    }

    // MARK: - State Machine (1.2)

    public func defaultEngineState() -> EngineState {
        BarwiseCoreBindings.defaultEngineState()
    }

    public func reduceEngineState(
        state: EngineState,
        event: EngineEvent,
        config: LayoutConfig
    ) -> EngineState {
        BarwiseCoreBindings.reduceEngineState(state: state, event: event, config: config)
    }

    public func isPresentationActive(state: EngineState, config: LayoutConfig) -> Bool {
        BarwiseCoreBindings.engineIsPresentationActive(state: state, config: config)
    }

    public func nextDeadlineMs(state: EngineState) -> UInt64? {
        BarwiseCoreBindings.engineNextDeadlineMs(state: state)
    }

    public func canResync(state: EngineState, nowMs: UInt64) -> Bool {
        BarwiseCoreBindings.engineCanResync(state: state, nowMs: nowMs)
    }

    public func computeDesiredVisibility(
        config: LayoutConfig,
        state: EngineState,
        targets: [VisibilityTarget],
        activeDisplayMode: RevealMode
    ) -> [TargetVisibilityDecision] {
        BarwiseCoreBindings.computeDesiredVisibility(
            config: config,
            state: state,
            targets: targets,
            activeDisplayMode: activeDisplayMode
        )
    }

    // MARK: - Atomic Crash-Recovery Journal (1.3)

    public func journalInspectOnLaunch(
        journalPath: String,
        nowUnixMs: UInt64
    ) throws -> LaunchRecoveryInspection {
        try mapError {
            try BarwiseCoreBindings.journalInspectOnLaunch(
                journalPath: journalPath,
                nowUnixMs: nowUnixMs
            )
        }
    }

    public func journalRecordBeforeMutate(
        journalPath: String,
        entries: [JournalEntry],
        nowUnixMs: UInt64
    ) throws -> JournalSnapshot {
        try mapError {
            try BarwiseCoreBindings.journalRecordBeforeMutate(
                journalPath: journalPath,
                entries: entries,
                nowUnixMs: nowUnixMs
            )
        }
    }

    public func journalRestorePlan(journalPath: String) throws -> RestorePlan {
        try mapError {
            try BarwiseCoreBindings.journalRestorePlan(journalPath: journalPath)
        }
    }

    public func journalMarkCleanlyClosed(
        journalPath: String,
        nowUnixMs: UInt64
    ) throws -> JournalSnapshot {
        try mapError {
            try BarwiseCoreBindings.journalMarkCleanlyClosed(
                journalPath: journalPath,
                nowUnixMs: nowUnixMs
            )
        }
    }

    public func journalCompleteCrashRecovery(
        journalPath: String,
        nowUnixMs: UInt64
    ) throws -> JournalSnapshot {
        try mapError {
            try BarwiseCoreBindings.journalCompleteCrashRecovery(
                journalPath: journalPath,
                nowUnixMs: nowUnixMs
            )
        }
    }

    public func journalSnapshot(
        journalPath: String,
        nowUnixMs: UInt64
    ) throws -> JournalSnapshot {
        try mapError {
            try BarwiseCoreBindings.journalSnapshot(journalPath: journalPath, nowUnixMs: nowUnixMs)
        }
    }

    // MARK: - Theme, Presets & Overlay Geometry (3.1)

    public func defaultAppearanceConfig() -> AppearanceConfig {
        BarwiseCoreBindings.defaultAppearanceConfig()
    }

    public func builtinMenuBarPresets() -> [MenuBarTheme] {
        BarwiseCoreBindings.builtinMenuBarPresets()
    }

    public func loadAppearanceConfig(path: String) throws -> AppearanceConfig {
        try mapError {
            try BarwiseCoreBindings.loadAppearanceConfig(path: path)
        }
    }

    public func saveAppearanceConfig(path: String, config: AppearanceConfig) throws {
        try mapError {
            try BarwiseCoreBindings.saveAppearanceConfig(path: path, config: config)
        }
    }

    public func resolveActiveMenuBarStyle(
        config: AppearanceConfig,
        isDarkMode: Bool
    ) -> MenuBarStyle {
        BarwiseCoreBindings.resolveActiveMenuBarStyle(config: config, isDarkMode: isDarkMode)
    }

    public func resolveActiveBarwiseBarStyle(
        config: AppearanceConfig,
        isDarkMode: Bool
    ) -> ResolvedBarwiseBarStyle {
        BarwiseCoreBindings.resolveActiveBarwiseBarStyle(config: config, isDarkMode: isDarkMode)
    }

    public func setMenuBarStylingEnabled(
        config: AppearanceConfig,
        enabled: Bool
    ) throws -> AppearanceConfig {
        try mapError {
            try BarwiseCoreBindings.appearanceSetStylingEnabled(config: config, enabled: enabled)
        }
    }

    public func selectTheme(
        config: AppearanceConfig,
        themeID: String,
        enableStyling: Bool = true
    ) throws -> AppearanceConfig {
        try mapError {
            try BarwiseCoreBindings.appearanceSelectTheme(
                config: config,
                themeId: themeID,
                enableStyling: enableStyling
            )
        }
    }

    public func updateActiveStyle(
        config: AppearanceConfig,
        isDarkMode: Bool,
        style: MenuBarStyle
    ) throws -> AppearanceConfig {
        try mapError {
            try BarwiseCoreBindings.appearanceUpdateActiveStyle(
                config: config,
                isDarkMode: isDarkMode,
                style: style
            )
        }
    }

    public func saveCustomTheme(
        config: AppearanceConfig,
        id: String,
        name: String
    ) throws -> AppearanceConfig {
        try mapError {
            try BarwiseCoreBindings.appearanceSaveCustomTheme(config: config, id: id, name: name)
        }
    }

    public func discardActiveStyleOverride(config: AppearanceConfig) -> AppearanceConfig {
        BarwiseCoreBindings.appearanceDiscardActiveOverride(config: config)
    }

    public func updateCustomTheme(
        config: AppearanceConfig,
        themeID: String,
        newName: String? = nil
    ) throws -> AppearanceConfig {
        try mapError {
            try BarwiseCoreBindings.appearanceUpdateCustomTheme(
                config: config,
                themeId: themeID,
                newName: newName
            )
        }
    }

    public func deleteCustomTheme(
        config: AppearanceConfig,
        themeID: String
    ) throws -> AppearanceConfig {
        try mapError {
            try BarwiseCoreBindings.appearanceDeleteCustomTheme(config: config, themeId: themeID)
        }
    }

    public func updateBarwiseBarTheme(
        config: AppearanceConfig,
        mode: BarwiseBarThemeMode,
        customTheme: CustomBarwiseBarTheme
    ) throws -> AppearanceConfig {
        try mapError {
            try BarwiseCoreBindings.appearanceUpdateBarwiseBarTheme(
                config: config,
                mode: mode,
                customTheme: customTheme
            )
        }
    }

    public func resetAppearanceToDefault(
        config: AppearanceConfig,
        preserveCustomThemes: Bool
    ) -> AppearanceConfig {
        BarwiseCoreBindings.appearanceResetToDefault(
            config: config,
            preserveCustomThemes: preserveCustomThemes
        )
    }

    public func relativeLuminance(_ color: RgbaColor) -> Double {
        BarwiseCoreBindings.relativeLuminance(color: color)
    }

    public func contrastRatio(foreground: RgbaColor, background: RgbaColor) -> Double {
        BarwiseCoreBindings.contrastRatio(foreground: foreground, background: background)
    }

    public func foregroundVeilOpacity(_ foregroundContrast: Double) -> Double {
        BarwiseCoreBindings.foregroundVeilOpacity(foregroundContrast: foregroundContrast)
    }

    public func evaluateMenuBarContrast(
        style: MenuBarStyle,
        isDarkMode: Bool
    ) -> ContrastEvaluation {
        BarwiseCoreBindings.evaluateMenuBarContrast(style: style, isDarkMode: isDarkMode)
    }

    public func evaluateBarwiseBarContrast(
        style: BarwiseBarStyle,
        isDarkMode: Bool
    ) -> ContrastEvaluation {
        BarwiseCoreBindings.evaluateBarwiseBarContrast(style: style, isDarkMode: isDarkMode)
    }

    public func computeMenuBarOverlayLayout(
        display: DisplayMenuBarGeometry,
        style: MenuBarStyle,
        leftContentFrames: [BarwiseRect],
        rightContentFrames: [BarwiseRect]
    ) -> OverlayPillLayout {
        BarwiseCoreBindings.computeMenuBarOverlayLayout(
            display: display,
            style: style,
            leftContentFrames: leftContentFrames,
            rightContentFrames: rightContentFrames
        )
    }

    // MARK: - Top Menu Bar Horizontal Spacing

    public func defaultMenuBarSpacingConfig() -> MenuBarSpacingConfig {
        BarwiseCoreBindings.defaultMenuBarSpacingConfig()
    }

    public func spacingConfig(
        forPreset preset: MenuBarSpacingPreset,
        current: MenuBarSpacingConfig
    ) throws -> MenuBarSpacingConfig {
        try mapError {
            try BarwiseCoreBindings.spacingConfigForPreset(preset: preset, current: current)
        }
    }

    public func spacingConfigWithCustomValues(
        spacingPt: UInt32,
        linkSelectionPadding: Bool,
        selectionPaddingPt: UInt32
    ) throws -> MenuBarSpacingConfig {
        try mapError {
            try BarwiseCoreBindings.spacingConfigWithCustomValues(
                spacingPt: spacingPt,
                linkSelectionPadding: linkSelectionPadding,
                selectionPaddingPt: selectionPaddingPt
            )
        }
    }

    public func computeSpacingWritePlan(
        config: MenuBarSpacingConfig
    ) throws -> SpacingWritePlan {
        try mapError {
            try BarwiseCoreBindings.computeSpacingWritePlan(config: config)
        }
    }

    public func evaluateSpacingStatus(
        config: MenuBarSpacingConfig,
        system: SystemSpacingSnapshot,
        baseline: SpacingBaseline?
    ) throws -> SpacingStatusSummary {
        try mapError {
            try BarwiseCoreBindings.evaluateSpacingStatus(
                config: config,
                system: system,
                baseline: baseline
            )
        }
    }

    public func loadSpacingBaseline(path: String) throws -> SpacingBaseline? {
        try mapError {
            try BarwiseCoreBindings.loadSpacingBaseline(path: path)
        }
    }

    public func captureSpacingBaselineIfAbsent(
        path: String,
        snapshot: SystemSpacingSnapshot,
        nowUnixMs: UInt64
    ) throws -> SpacingBaseline {
        try mapError {
            try BarwiseCoreBindings.captureSpacingBaselineIfAbsent(
                path: path,
                snapshot: snapshot,
                nowUnixMs: nowUnixMs
            )
        }
    }

    public func clearSpacingBaseline(path: String) throws {
        try mapError {
            try BarwiseCoreBindings.clearSpacingBaseline(path: path)
        }
    }

    public func formatSpacingBaselineLabel(_ baseline: SpacingBaseline?) -> String? {
        BarwiseCoreBindings.formatSpacingBaselineLabel(baseline: baseline)
    }

    public func updateMenuBarSpacing(
        config: LayoutConfig,
        menuBarSpacing: MenuBarSpacingConfig
    ) throws -> LayoutConfig {
        try mapError {
            try BarwiseCoreBindings.layoutUpdateMenuBarSpacing(
                config: config,
                menuBarSpacing: menuBarSpacing
            )
        }
    }

    public func resolveBarwiseBarSpacing(config: LayoutConfig) -> ResolvedBarwiseBarSpacing {
        BarwiseCoreBindings.resolveBarwiseBarSpacing(
            menuBarSpacing: config.menuBarSpacing,
            spacingMode: config.barwiseBar.spacingMode,
            independentSpacing: config.barwiseBar.independentSpacing
        )
    }

    // MARK: - Schema-Versioned .barwise.json Export / Import (D5)

    public func exportBarwiseBundleJSON(
        layout: LayoutConfig,
        appearance: AppearanceConfig,
        exportedAtUnixMs: UInt64
    ) throws -> String {
        try mapError {
            try BarwiseCoreBindings.exportBarwiseBundleJson(
                layout: layout,
                appearance: appearance,
                exportedAtUnixMs: exportedAtUnixMs
            )
        }
    }

    public func previewBarwiseBundleJSON(
        jsonPayload: String,
        currentLayout: LayoutConfig
    ) throws -> BundleImportPreview {
        try mapError {
            try BarwiseCoreBindings.previewBarwiseBundleJson(
                jsonPayload: jsonPayload,
                currentLayout: currentLayout
            )
        }
    }

    public func importBarwiseBundleJSON(
        jsonPayload: String,
        currentLayout: LayoutConfig,
        currentAppearance: AppearanceConfig,
        mode: ImportMode
    ) throws -> ImportResult {
        try mapError {
            try BarwiseCoreBindings.importBarwiseBundleJson(
                jsonPayload: jsonPayload,
                currentLayout: currentLayout,
                currentAppearance: currentAppearance,
                mode: mode
            )
        }
    }

    // MARK: - Error Mapping

    private func mapError<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as BarwiseError {
            switch error {
            case .InvalidInput(let message):
                throw CoreBridgeError.invalidInput(message)
            case .PlistParse(let message):
                throw CoreBridgeError.plistParse(message)
            case .PlistPatch(let message):
                throw CoreBridgeError.plistPatch(message)
            case .EntryNotFound(let target, let message):
                throw CoreBridgeError.entryNotFound(target: target, message: message)
            case .ProtectedTarget(let target, let message):
                throw CoreBridgeError.protectedTarget(target: target, message: message)
            case .MoveBudgetExceeded(let required, let budget, let message):
                throw CoreBridgeError.moveBudgetExceeded(
                    required: required,
                    budget: budget,
                    message: message
                )
            case .JournalIo(let message):
                throw CoreBridgeError.journalIO(message)
            case .JournalCorrupt(let message):
                throw CoreBridgeError.journalCorrupt(message)
            case .StatePersistence(let message):
                throw CoreBridgeError.statePersistence(message)
            case .SchemaVersionUnsupported(let found, let supported, let message):
                throw CoreBridgeError.schemaVersionUnsupported(
                    found: found,
                    supported: supported,
                    message: message
                )
            case .ConfigImport(let message):
                throw CoreBridgeError.configImport(message)
            case .Internal(let message):
                throw CoreBridgeError.internalError(message)
            }
        } catch {
            throw CoreBridgeError.internalError(error.localizedDescription)
        }
    }
}

public extension AppKeyKind {
    /// Canonical string ID matching Rust `AppKeyKind::canonical_id()`.
    var canonicalID: String? {
        switch self {
        case .bundle(let bundleId):
            return bundleId
        case .adhocBinary(let relativeUrl):
            return relativeUrl
        case .unknown:
            return nil
        }
    }
}

public extension VisibilityTarget {
    /// Canonical deduplication key matching Rust `VisibilityTarget::canonical_key()`.
    var canonicalKey: String {
        switch self {
        case .app(let id):
            return "app:\(id)"
        case .systemControl(let control):
            return "sys:\(control.stableKey)"
        }
    }
}

public extension SystemControlId {
    var stableKey: String {
        switch self {
        case .wifi: return "WiFi"
        case .bluetooth: return "Bluetooth"
        case .airDrop: return "AirDrop"
        case .focusModes: return "FocusModes"
        case .screenMirroring: return "ScreenMirroring"
        case .display: return "Display"
        case .sound: return "Sound"
        case .nowPlaying: return "NowPlaying"
        case .battery: return "Battery"
        case .userSwitcher: return "UserSwitcher"
        case .timer: return "Timer"
        case .timeMachine: return "TimeMachine"
        case .vpn: return "VPN"
        case .accessibilityShortcuts: return "AccessibilityShortcuts"
        case .hearing: return "Hearing"
        case .keyboardBrightness: return "KeyboardBrightness"
        case .voiceControl: return "VoiceControl"
        case .weather: return "Weather"
        case .spotlight: return "Spotlight"
        case .textInput: return "TextInput"
        }
    }
}
