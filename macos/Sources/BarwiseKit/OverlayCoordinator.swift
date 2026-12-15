import Foundation

/// Computed per-display overlay rendering plan produced by `OverlayCoordinator` (`3.2`).
public struct OverlayDisplayRenderPlan: Equatable, Sendable {
    public var display: DisplayMenuBarGeometry
    public var isVisible: Bool
    public var style: MenuBarStyle
    public var layout: OverlayPillLayout

    public init(
        display: DisplayMenuBarGeometry,
        isVisible: Bool,
        style: MenuBarStyle,
        layout: OverlayPillLayout
    ) {
        self.display = display
        self.isVisible = isVisible
        self.style = style
        self.layout = layout
    }
}

/// Coordinates Phase 3 menu bar visual styling, 6 built-in presets + custom themes,
/// Light/Dark & full-screen transitions, Split-Pill AX bounds, independent Barwise Bar theming (`C5`),
/// and schema-versioned `.barwise.json` Export / Import (`D5`).
@MainActor
public final class OverlayCoordinator {
    public let core: CoreBridge
    private let visibility: VisibilityCoordinator
    private let accessibility: any AccessibilityClient
    private let screens: any ScreenProviding
    private let appearanceObserver: any AppearanceObserving
    private let clock: any BarwiseClock
    private let wallClockUnixMs: @Sendable () -> UInt64

    public let appearancePath: String

    private var spaceSettleTask: Task<Void, Never>?

    public private(set) var config: AppearanceConfig
    public private(set) var builtinPresets: [MenuBarTheme]
    public private(set) var isDarkMode: Bool = false
    public private(set) var isReduceTransparencyEnabled: Bool = false
    public private(set) var renderPlans: [OverlayDisplayRenderPlan] = []
    public private(set) var activeMenuBarStyle: MenuBarStyle
    public private(set) var resolvedBarwiseBarStyle: ResolvedBarwiseBarStyle
    public private(set) var activeContrast: ContrastEvaluation
    public private(set) var lastErrorMessage: String?
    public private(set) var lastBackupNotice: String?

    public var onOverlaysChanged: (() -> Void)?
    public var onBarwiseBarThemeChanged: (() -> Void)?
    public var onAppearanceStateChanged: (() -> Void)?

    private var isStarted = false
    private var hasPublishedState = false
    private var lastPublishedConfig: AppearanceConfig?
    private var lastPublishedDarkMode: Bool = false
    private var lastPublishedReduceTransparency: Bool = false
    private var liveMenuBarStylePreview: (darkMode: Bool, style: MenuBarStyle)?
    private var liveBarwiseBarThemePreview: (mode: BarwiseBarThemeMode, customTheme: CustomBarwiseBarTheme)?

    public init(
        core: CoreBridge = CoreBridge(),
        visibility: VisibilityCoordinator,
        accessibility: any AccessibilityClient,
        screens: any ScreenProviding,
        appearanceObserver: any AppearanceObserving,
        clock: any BarwiseClock = SystemClock(),
        appearancePath: String,
        wallClockUnixMs: @escaping @Sendable () -> UInt64 = {
            UInt64(max(0, Date().timeIntervalSince1970 * 1000.0))
        }
    ) {
        self.core = core
        self.visibility = visibility
        self.accessibility = accessibility
        self.screens = screens
        self.appearanceObserver = appearanceObserver
        self.clock = clock
        self.appearancePath = appearancePath
        self.wallClockUnixMs = wallClockUnixMs

        let initialConfig = core.defaultAppearanceConfig()
        self.config = initialConfig
        self.builtinPresets = core.builtinMenuBarPresets()
        let initialStyle = core.resolveActiveMenuBarStyle(config: initialConfig, isDarkMode: false)
        self.activeMenuBarStyle = initialStyle
        self.resolvedBarwiseBarStyle = core.resolveActiveBarwiseBarStyle(
            config: initialConfig,
            isDarkMode: false
        )
        self.activeContrast = core.evaluateMenuBarContrast(style: initialStyle, isDarkMode: false)
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        do {
            config = try core.loadAppearanceConfig(path: appearancePath)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
            config = core.defaultAppearanceConfig()
        }

        isDarkMode = appearanceObserver.isDarkMode()
        isReduceTransparencyEnabled = appearanceObserver.isReduceTransparencyEnabled()

        appearanceObserver.startObserving(
            onAppearanceChanged: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleSystemAppearanceChanged()
                }
            },
            onScreensOrSpacesChanged: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleSpaceTransitionRecompute()
                }
            }
        )

        recompute()
    }

    public func stop() {
        spaceSettleTask?.cancel()
        spaceSettleTask = nil
        appearanceObserver.stopObserving()
        isStarted = false
    }

    /// Recomputes immediately and schedules a single coalesced post-animation settle recompute
    /// (550ms) because macOS fires `activeSpaceDidChangeNotification` before the native
    /// Full-Screen Space zoom animation finishes removing `Window Server`'s menu bar (`C8`).
    public func scheduleSpaceTransitionRecompute() {
        recompute()
        spaceSettleTask?.cancel()
        spaceSettleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.clock.sleep(for: .milliseconds(550))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.recompute()
        }
    }

    // MARK: - Reactive Refresh Triggers

    public func handleSystemAppearanceChanged() {
        let nextDarkMode = appearanceObserver.isDarkMode()
        let nextReduceTransparency = appearanceObserver.isReduceTransparencyEnabled()
        guard !hasPublishedState
            || nextDarkMode != isDarkMode
            || nextReduceTransparency != isReduceTransparencyEnabled
        else {
            return
        }
        isDarkMode = nextDarkMode
        isReduceTransparencyEnabled = nextReduceTransparency
        recompute()
    }

    /// Recomputes per-display overlay plans and Barwise Bar surface from current state.
    public func recompute() {
        let effectiveConfig = effectiveConfigWithLivePreviews()
        let style = core.resolveActiveMenuBarStyle(config: effectiveConfig, isDarkMode: isDarkMode)
        let barStyle = core.resolveActiveBarwiseBarStyle(config: effectiveConfig, isDarkMode: isDarkMode)
        let contrast = core.evaluateMenuBarContrast(style: style, isDarkMode: isDarkMode)

        let styleChanged = (style != activeMenuBarStyle)
        let barStyleChanged = (barStyle != resolvedBarwiseBarStyle)
        let contrastChanged = (contrast != activeContrast)
        activeMenuBarStyle = style
        resolvedBarwiseBarStyle = barStyle
        activeContrast = contrast

        // Decision 3: Off on fresh install unless enabled; Pause hides all overlays;
        // Presentation Mode keeps the active menu bar theme visible.
        let overlaysAllowed = config.menuBarStylingEnabled && !visibility.engineState.isPaused
        let displays = screens.allDisplayGeometries()

        let (leftFrames, rightFrames): ([BarwiseRect], [BarwiseRect])
        if overlaysAllowed && style.shape == .split {
            leftFrames = accessibility.frontmostAppMenuFrames()
            rightFrames = visibleStatusItemFramesForSplitPills()
        } else {
            leftFrames = []
            rightFrames = []
        }

        var nextPlans: [OverlayDisplayRenderPlan] = []
        nextPlans.reserveCapacity(displays.count)

        for display in displays {
            if !overlaysAllowed || display.isFullscreenHidden {
                let hiddenLayout = OverlayPillLayout(
                    rects: [],
                    effectiveCornerRadius: 0,
                    isVisible: false,
                    usedContentBounds: false
                )
                nextPlans.append(
                    OverlayDisplayRenderPlan(
                        display: display,
                        isVisible: false,
                        style: style,
                        layout: hiddenLayout
                    )
                )
            } else {
                let layout = core.computeMenuBarOverlayLayout(
                    display: display,
                    style: style,
                    leftContentFrames: leftFrames,
                    rightContentFrames: rightFrames
                )
                nextPlans.append(
                    OverlayDisplayRenderPlan(
                        display: display,
                        isVisible: layout.isVisible,
                        style: style,
                        layout: layout
                    )
                )
            }
        }

        let plansChanged = (nextPlans != renderPlans)
        let appearanceMetadataChanged = !hasPublishedState
            || lastPublishedConfig != config
            || lastPublishedDarkMode != isDarkMode
            || lastPublishedReduceTransparency != isReduceTransparencyEnabled

        renderPlans = nextPlans
        hasPublishedState = true
        lastPublishedConfig = config
        lastPublishedDarkMode = isDarkMode
        lastPublishedReduceTransparency = isReduceTransparencyEnabled

        if plansChanged || appearanceMetadataChanged {
            onOverlaysChanged?()
        }
        if barStyleChanged {
            onBarwiseBarThemeChanged?()
        }
        if plansChanged || styleChanged || barStyleChanged || contrastChanged || appearanceMetadataChanged {
            onAppearanceStateChanged?()
        }
    }

    /// Applies an in-memory top menu bar style preview during slider drags without disk `fsync` writes.
    public func setLiveMenuBarStylePreview(darkMode: Bool, style: MenuBarStyle?) {
        if let style {
            if let existing = liveMenuBarStylePreview,
               existing.darkMode == darkMode,
               existing.style == style
            {
                return
            }
            liveMenuBarStylePreview = (darkMode: darkMode, style: style)
        } else {
            guard liveMenuBarStylePreview != nil else { return }
            liveMenuBarStylePreview = nil
        }
        recompute()
    }

    /// Applies an in-memory Barwise Bar custom theme preview during slider drags without disk writes.
    public func setLiveBarwiseBarThemePreview(
        mode: BarwiseBarThemeMode,
        customTheme: CustomBarwiseBarTheme?
    ) {
        if let customTheme {
            if let existing = liveBarwiseBarThemePreview,
               existing.mode == mode,
               existing.customTheme == customTheme
            {
                return
            }
            liveBarwiseBarThemePreview = (mode: mode, customTheme: customTheme)
        } else {
            guard liveBarwiseBarThemePreview != nil else { return }
            liveBarwiseBarThemePreview = nil
        }
        recompute()
    }

    /// Clears any in-memory live preview overrides (e.g., when closing Settings).
    public func clearLiveStylePreviews() {
        let hadPreview = liveMenuBarStylePreview != nil || liveBarwiseBarThemePreview != nil
        liveMenuBarStylePreview = nil
        liveBarwiseBarThemePreview = nil
        if hadPreview {
            recompute()
        }
    }

    public var hasUnsavedStyleOverride: Bool {
        config.activeStyleOverride != nil
    }

    public var activeCustomTheme: MenuBarTheme? {
        config.customThemes.first(where: { $0.id == config.activeThemeId })
    }

    public func discardActiveStyleOverride() throws {
        liveMenuBarStylePreview = nil
        let updated = core.discardActiveStyleOverride(config: config)
        try persistAppearance(updated)
        recompute()
    }

    public func updateExistingCustomTheme(id: String, newName: String? = nil) throws {
        liveMenuBarStylePreview = nil
        let updated = try core.updateCustomTheme(config: config, themeID: id, newName: newName)
        try persistAppearance(updated)
        recompute()
    }

    public func previewBundleJSON(_ json: String) throws -> BundleImportPreview {
        try core.previewBarwiseBundleJSON(
            jsonPayload: json,
            currentLayout: visibility.config
        )
    }

    private func effectiveConfigWithLivePreviews() -> AppearanceConfig {
        var effective = config
        if let preview = liveMenuBarStylePreview {
            if let next = try? core.updateActiveStyle(
                config: effective,
                isDarkMode: preview.darkMode,
                style: preview.style
            ) {
                effective = next
                // Preserve original styling-enabled state during passive preview if styling was off.
                effective.menuBarStylingEnabled = config.menuBarStylingEnabled
            }
        }
        if let barPreview = liveBarwiseBarThemePreview {
            effective.barwiseBarThemeMode = barPreview.mode
            effective.customBarwiseBarTheme = barPreview.customTheme
        }
        return effective
    }

    // MARK: - Theme Selection & Editing

    public var allThemes: [MenuBarTheme] {
        builtinPresets + config.customThemes
    }

    public func activeThemeDisplayName() -> String {
        if !config.menuBarStylingEnabled {
            return "Off (Native macOS)"
        }
        if let match = allThemes.first(where: { $0.id == config.activeThemeId }) {
            return config.activeStyleOverride != nil ? "\(match.name) (Modified)" : match.name
        }
        return "Custom"
    }

    public func setStylingEnabled(_ enabled: Bool) throws {
        let updated = try core.setMenuBarStylingEnabled(config: config, enabled: enabled)
        try persistAppearance(updated)
        recompute()
    }

    public func selectTheme(id: String, enableStyling: Bool = true) throws {
        let updated = try core.selectTheme(
            config: config,
            themeID: id,
            enableStyling: enableStyling
        )
        try persistAppearance(updated)
        recompute()
    }

    public func updateActiveStyle(forDarkMode darkMode: Bool, style: MenuBarStyle) throws {
        liveMenuBarStylePreview = nil
        let updated = try core.updateActiveStyle(
            config: config,
            isDarkMode: darkMode,
            style: style
        )
        try persistAppearance(updated)
        recompute()
    }

    public func saveCurrentAsCustomTheme(id: String? = nil, name: String) throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = trimmedName
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let resolvedID = id ?? "custom-\(slug.isEmpty ? "theme" : slug)-\(wallClockUnixMs() % 100_000)"

        let updated = try core.saveCustomTheme(config: config, id: resolvedID, name: trimmedName)
        try persistAppearance(updated)
        recompute()
    }

    public func deleteCustomTheme(id: String) throws {
        let updated = try core.deleteCustomTheme(config: config, themeID: id)
        try persistAppearance(updated)
        recompute()
    }

    public func updateBarwiseBarTheme(
        mode: BarwiseBarThemeMode,
        customTheme: CustomBarwiseBarTheme
    ) throws {
        liveBarwiseBarThemePreview = nil
        let updated = try core.updateBarwiseBarTheme(
            config: config,
            mode: mode,
            customTheme: customTheme
        )
        try persistAppearance(updated)
        recompute()
        onBarwiseBarThemeChanged?()
    }

    public func resetAppearanceToDefault(preserveCustomThemes: Bool) throws {
        let updated = core.resetAppearanceToDefault(
            config: config,
            preserveCustomThemes: preserveCustomThemes
        )
        try persistAppearance(updated)
        recompute()
        onBarwiseBarThemeChanged?()
    }

    public func styleForEditing(darkMode: Bool) -> MenuBarStyle {
        core.resolveActiveMenuBarStyle(config: config, isDarkMode: darkMode)
    }

    public func contrastForEditing(darkMode: Bool) -> ContrastEvaluation {
        let style = styleForEditing(darkMode: darkMode)
        return core.evaluateMenuBarContrast(style: style, isDarkMode: darkMode)
    }

    // MARK: - Schema-Versioned .barwise.json Export / Import (D5)

    public func exportBundleJSON() throws -> String {
        let json = try core.exportBarwiseBundleJSON(
            layout: visibility.config,
            appearance: config,
            exportedAtUnixMs: wallClockUnixMs()
        )
        lastErrorMessage = nil
        lastBackupNotice = "Exported schema v1 .barwise.json backup."
        onAppearanceStateChanged?()
        return json
    }

    @discardableResult
    public func importBundleJSON(_ json: String, mode: ImportMode) throws -> ImportResult {
        let result = try core.importBarwiseBundleJSON(
            jsonPayload: json,
            currentLayout: visibility.config,
            currentAppearance: config,
            mode: mode
        )
        try persistAppearance(result.appearance)
        if mode == .fullConfig {
            try visibility.replaceConfig(result.layout)
        }
        lastErrorMessage = nil
        lastBackupNotice = result.summary
        recompute()
        onBarwiseBarThemeChanged?()
        return result
    }

    // MARK: - Internal Helpers

    private func persistAppearance(_ updated: AppearanceConfig) throws {
        try core.saveAppearanceConfig(path: appearancePath, config: updated)
        config = updated
        lastErrorMessage = nil
    }

    /// Collects visible right-side menu bar status item frames for Split Pills content hugging,
    /// filtering out hidden apps (`isAllowed == false`) whose stale AX frames remain cached (`L-017`).
    private func visibleStatusItemFramesForSplitPills() -> [BarwiseRect] {
        var hiddenBundleIDs = Set<String>()
        for entry in visibility.discoveredApps where !entry.isAllowed {
            if let canonical = entry.key.canonicalID {
                hiddenBundleIDs.insert(canonical)
            }
            for loc in entry.menuItemLocations {
                if let helperID = loc.canonicalID {
                    hiddenBundleIDs.insert(helperID)
                }
            }
        }

        var frames: [BarwiseRect] = []
        let axItems = accessibility.visibleExtraMenuBarItems()
        frames.reserveCapacity(axItems.count + 1)

        for item in axItems {
            guard item.isVisibleOnBar,
                  !hiddenBundleIDs.contains(item.bundleID),
                  let frame = item.frame,
                  frame.width > 1.0,
                  frame.height > 1.0
            else {
                continue
            }
            // macOS 27.3+: hug AXVisualSupportAgent's steady monochrome fallback icon (~22–38pt),
            // but skip transient wide Live Activity pills (> 44pt) so the right Split Pill does
            // not jump horizontally when Live Activities expand/collapse.
            if item.bundleID == "com.apple.accessibility.AXVisualSupportAgent" && frame.width > 44.0 {
                continue
            }
            frames.append(frame)
        }

        if let anchor = screens.anchorStatusItemFrame(), anchor.width > 1.0 {
            frames.append(anchor)
        }
        return frames
    }
}
