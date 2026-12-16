import Foundation

/// Shared layout metrics for the single-row floating Barwise Bar so sizing,
/// horizontal scroll checks, SwiftUI rendering, and in-bar drag hit-testing stay in sync.
public enum BarwiseBarLayoutMetrics {
    public static func defaultResolvedSpacing(for config: BarwiseBarConfig) -> ResolvedBarwiseBarSpacing {
        BarwiseCoreBindings.resolveBarwiseBarSpacing(
            menuBarSpacing: BarwiseCoreBindings.defaultMenuBarSpacingConfig(),
            spacingMode: config.spacingMode,
            independentSpacing: config.independentSpacing
        )
    }

    public static func tileWidth(
        for config: BarwiseBarConfig,
        resolvedSpacing: ResolvedBarwiseBarSpacing? = nil
    ) -> Double {
        let spacing = Double((resolvedSpacing ?? defaultResolvedSpacing(for: config)).effectiveSpacingPt)
        if config.showLabels {
            return max(62.0, Double(config.iconSizePt) + 36.0) + spacing
        }
        return Double(config.iconSizePt) + spacing
    }

    public static func hoverHighlightWidth(
        for config: BarwiseBarConfig,
        resolvedSpacing: ResolvedBarwiseBarSpacing? = nil
    ) -> Double {
        let resolved = resolvedSpacing ?? defaultResolvedSpacing(for: config)
        let hoverPad = Double(resolved.effectiveHoverPaddingPt)
        if config.showLabels {
            return max(62.0, Double(config.iconSizePt) + 36.0) + hoverPad
        }
        return Double(config.iconSizePt) + hoverPad
    }

    public static func tileContentHeight(for config: BarwiseBarConfig) -> Double {
        Double(config.iconSizePt) + (config.showLabels ? 26.0 : 12.0)
    }

    public static func horizontalChromeWidth(for config: BarwiseBarConfig) -> Double {
        Double(config.horizontalPaddingPt) * 2.0
    }

    public static func contentWidth(
        for item: BarwiseBarItem,
        config: BarwiseBarConfig,
        capturedContentWidthPt: Double? = nil
    ) -> Double {
        let baseIconWidth = Double(config.iconSizePt)
        // Whenever a captured menu bar graphic is available, BarwiseTileView renders ONLY the
        // graphic (never icon + liveText), so never fall through to liveText width estimation.
        if let captured = capturedContentWidthPt, captured.isFinite, captured > 0.0 {
            return min(180.0, max(baseIconWidth, captured))
        }
        if let liveText = item.liveText, !liveText.isEmpty {
            // Compact live readout pill (icon + live metric text, e.g., "60°C", "80%").
            let estimatedTextW = min(110.0, max(24.0, Double(liveText.count) * 6.8 + 8.0))
            return min(180.0, baseIconWidth + 4.0 + estimatedTextW)
        }
        return baseIconWidth
    }

    public static func tileWidth(
        for item: BarwiseBarItem,
        config: BarwiseBarConfig,
        resolvedSpacing: ResolvedBarwiseBarSpacing? = nil,
        capturedContentWidthPt: Double? = nil
    ) -> Double {
        let spacing = Double((resolvedSpacing ?? defaultResolvedSpacing(for: config)).effectiveSpacingPt)
        let contentW = contentWidth(
            for: item,
            config: config,
            capturedContentWidthPt: capturedContentWidthPt
        )
        if config.showLabels {
            return max(62.0, max(contentW, Double(config.iconSizePt) + 36.0)) + spacing
        }
        return contentW + spacing
    }

    public static func hoverHighlightWidth(
        for item: BarwiseBarItem,
        config: BarwiseBarConfig,
        resolvedSpacing: ResolvedBarwiseBarSpacing? = nil,
        capturedContentWidthPt: Double? = nil
    ) -> Double {
        let resolved = resolvedSpacing ?? defaultResolvedSpacing(for: config)
        let hoverPad = Double(resolved.effectiveHoverPaddingPt)
        let contentW = contentWidth(
            for: item,
            config: config,
            capturedContentWidthPt: capturedContentWidthPt
        )
        if config.showLabels {
            return max(62.0, max(contentW, Double(config.iconSizePt) + 36.0)) + hoverPad
        }
        return contentW + hoverPad
    }

    public static func entryWidth(
        for entry: BarwiseBarEntry,
        config: BarwiseBarConfig,
        resolvedSpacing: ResolvedBarwiseBarSpacing? = nil,
        itemContentWidthProvider: ((BarwiseBarItem) -> Double?)? = nil
    ) -> Double {
        switch entry {
        case .item(let item):
            return tileWidth(
                for: item,
                config: config,
                resolvedSpacing: resolvedSpacing,
                capturedContentWidthPt: itemContentWidthProvider?(item)
            )
        case .separator(let separator):
            return Double(BarwiseCoreBindings.separatorTotalWidthPt(separator: separator))
        }
    }

    public static func requiredContentWidth(
        itemCount: Int,
        config: BarwiseBarConfig,
        resolvedSpacing: ResolvedBarwiseBarSpacing? = nil
    ) -> Double {
        let itemsWidth: Double
        if itemCount == 0 {
            itemsWidth = 156.0
        } else {
            let tileW = tileWidth(for: config, resolvedSpacing: resolvedSpacing)
            itemsWidth = Double(itemCount) * tileW
        }
        return itemsWidth + horizontalChromeWidth(for: config)
    }

    public static func requiredContentWidth(
        entries: [BarwiseBarEntry],
        config: BarwiseBarConfig,
        resolvedSpacing: ResolvedBarwiseBarSpacing? = nil,
        itemContentWidthProvider: ((BarwiseBarItem) -> Double?)? = nil
    ) -> Double {
        let itemsWidth: Double
        if entries.isEmpty {
            itemsWidth = 156.0
        } else {
            itemsWidth = entries.reduce(0.0) { partial, entry in
                partial + entryWidth(
                    for: entry,
                    config: config,
                    resolvedSpacing: resolvedSpacing,
                    itemContentWidthProvider: itemContentWidthProvider
                )
            }
        }
        return itemsWidth + horizontalChromeWidth(for: config)
    }

    /// Maps a cursor X coordinate inside `barFrame` to an insertion slot index `0...entries.count`
    /// accounting for mixed unified-spacing item tiles and passive separator widths.
    public static func inBarDropIndex(
        cursorX: Double,
        barFrame: BarwiseRect,
        entries: [BarwiseBarEntry],
        config: BarwiseBarConfig,
        resolvedSpacing: ResolvedBarwiseBarSpacing? = nil,
        itemContentWidthProvider: ((BarwiseBarItem) -> Double?)? = nil
    ) -> Int {
        guard !entries.isEmpty else { return 0 }
        var cursor = barFrame.x + Double(config.horizontalPaddingPt)
        for (index, entry) in entries.enumerated() {
            let width = entryWidth(
                for: entry,
                config: config,
                resolvedSpacing: resolvedSpacing,
                itemContentWidthProvider: itemContentWidthProvider
            )
            let midpoint = cursor + width * 0.5
            if cursorX < midpoint {
                return index
            }
            cursor += width
        }
        return entries.count
    }

    public static func panelHeight(for config: BarwiseBarConfig) -> Double {
        max(26.0, tileContentHeight(for: config)) + Double(config.verticalPaddingPt) * 2.0
    }
}

/// Coordinates the floating non-activating Barwise Bar (`2.1`):
/// - Computes visible tiles (`Hidden` + optionally `AlwaysHidden` on `⌥`-click/shortcut)
/// - Computes clamped display position via Rust `barwise-core::geometry`
/// - Drives auto-hide strategies (`OutsideClickOrEscape`, `PointerLeave`, `DelayedTimer`, `ManualToggle`)
///   and anchor-hover reveal using an injected virtual `BarwiseClock` (0ms tests).
@MainActor
public final class SecondaryBarCoordinator {
    private let visibility: VisibilityCoordinator
    private let accessibility: any AccessibilityClient
    private let screens: any ScreenProviding
    private let clock: any BarwiseClock
    private let appDisplayNameProvider: (String) -> String

    public private(set) var isPanelVisible = false
    public private(set) var items: [BarwiseBarItem] = []
    /// Full left-to-right Barwise Bar strip combining interactive items and passive separators.
    public private(set) var entries: [BarwiseBarEntry] = []
    public private(set) var panelFrame: BarwiseRect?
    public private(set) var isPointerInsidePanel = false
    public private(set) var isMirroredMenuOpen = false
    public private(set) var isSettingsPreviewPinned = false

    /// Called whenever panel visibility, items, or geometry changes so AppKit updates the `NSPanel`.
    public var onPresentationChanged: (() -> Void)?
    /// Called whenever `isSettingsPreviewPinned` changes (including auto-unpin on Pause, Presentation Mode, or Esc).
    public var onSettingsPreviewPinnedChanged: ((Bool) -> Void)?
    /// Optional provider returning the natural display width (in points) of a live-captured menu bar graphic.
    public var itemContentWidthProvider: ((BarwiseBarItem) -> Double?)?
    /// Optional provider returning currently running app bundle IDs so quit apps are omitted from Barwise Bar.
    public var runningBundleIDsProvider: (() -> Set<String>)?

    private var autoHideTask: Task<Void, Never>?
    private var anchorHoverTask: Task<Void, Never>?
    private var liveRefreshTask: Task<Void, Never>?
    private var liveSpacingPreviewOverride: ResolvedBarwiseBarSpacing?
    /// Locks the cursor location at the moment the Barwise Bar opens in `.atCursor` mode
    /// so subsequent live AX / visual refreshes never make the floating bar chase the pointer.
    private var lockedCursorPoint: BarwisePoint?

    public init(
        visibility: VisibilityCoordinator,
        accessibility: any AccessibilityClient,
        screens: any ScreenProviding,
        clock: any BarwiseClock = SystemClock(),
        appDisplayNameProvider: @escaping (String) -> String = BarwiseItemCatalog.defaultDisplayName(forBundleID:)
    ) {
        self.visibility = visibility
        self.accessibility = accessibility
        self.screens = screens
        self.clock = clock
        self.appDisplayNameProvider = appDisplayNameProvider
    }

    public var barConfig: BarwiseBarConfig {
        visibility.config.barwiseBar
    }

    public var resolvedSpacing: ResolvedBarwiseBarSpacing {
        liveSpacingPreviewOverride ?? visibility.core.resolveBarwiseBarSpacing(config: visibility.config)
    }

    /// Applies an in-memory spacing preview while the user drags a Custom slider in Settings so an
    /// open floating Barwise Bar resizes smoothly in real time without spamming disk writes.
    public func setLiveSpacingPreview(_ preview: ResolvedBarwiseBarSpacing?) {
        guard liveSpacingPreviewOverride != preview else { return }
        liveSpacingPreviewOverride = preview
        guard isPanelVisible else { return }
        panelFrame = computePanelFrame(forEntries: entries)
        onPresentationChanged?()
    }

    /// Pins the floating Barwise Bar open while the user previews appearance/geometry inside Settings,
    /// ignoring outside clicks and auto-hide timers until unpinned.
    public func setSettingsPreviewPinned(_ pinned: Bool) {
        guard isSettingsPreviewPinned != pinned else { return }
        isSettingsPreviewPinned = pinned
        onSettingsPreviewPinnedChanged?(pinned)
        if pinned {
            cancelTimers()
            if !visibility.engineState.isRevealed {
                visibility.dispatch(.clickReveal(includeAlwaysHidden: false))
            } else {
                syncFromVisibility()
            }
        } else if isPanelVisible {
            visibility.dispatch(.conceal)
        }
    }

    /// Recomputes panel visibility, filtered items, and clamped screen frame from `VisibilityCoordinator`.
    public func syncFromVisibility() {
        let state = visibility.engineState
        let presentationActive = visibility.core.isPresentationActive(
            state: state,
            config: visibility.config
        )
        let shouldShow =
            (isSettingsPreviewPinned || (state.isRevealed && visibility.activeDisplayRevealMode() == .barwiseBar))
            && !state.isPaused
            && !presentationActive

        let wasVisible = isPanelVisible

        if shouldShow {
            let all = BarwiseItemCatalog.buildAllItems(
                visibility: visibility,
                accessibility: accessibility,
                appDisplayName: appDisplayNameProvider,
                runningBundleIDs: runningBundleIDsProvider?()
            )
            items = all.filter { item in
                switch item.section {
                case .hidden:
                    return true
                case .alwaysHidden:
                    return state.includeAlwaysHidden
                case .visible:
                    return false
                }
            }
            entries = BarwiseItemCatalog.interleaveSeparators(
                items: items,
                separators: visibility.config.separators,
                customOrder: visibility.config.barwiseBarOrder
            )
            if !wasVisible {
                lockedCursorPoint = screens.currentMouseLocation()
                scheduleDelayedAutoHideIfNeeded()
                startLiveRefreshLoopIfNeeded()
            }
            isPanelVisible = true
            panelFrame = computePanelFrame(forEntries: entries)
        } else {
            cancelTimers()
            stopLiveRefreshLoop()
            lockedCursorPoint = nil
            if (state.isPaused || presentationActive) && isSettingsPreviewPinned {
                isSettingsPreviewPinned = false
                onSettingsPreviewPinnedChanged?(false)
            }
            isPanelVisible = false
            items = []
            entries = []
            panelFrame = nil
            isPointerInsidePanel = false
            isMirroredMenuOpen = false
            guard wasVisible else { return }
        }

        onPresentationChanged?()
    }

    /// Computes clamped panel frame for mixed items + passive separators (or an explicit SwiftUI size).
    public func computePanelFrame(
        forEntries entries: [BarwiseBarEntry],
        explicitSize: BarwiseSize? = nil
    ) -> BarwiseRect {
        let size = explicitSize ?? estimatedPanelSize(entries: entries)
        let display = screens.activeDisplayGeometry()
        let anchorCursor = lockedCursorPoint ?? screens.currentMouseLocation()
        return visibility.core.computeBarwiseBarFrame(
            position: barConfig.position,
            panelSize: size,
            anchorFrame: screens.anchorStatusItemFrame(),
            cursorPoint: anchorCursor,
            display: display
        )
    }

    /// Computes clamped panel frame for an explicit measured SwiftUI size (or estimated size).
    public func computePanelFrame(
        forItemCount count: Int,
        explicitSize: BarwiseSize? = nil
    ) -> BarwiseRect {
        let size = explicitSize ?? estimatedPanelSize(itemCount: count)
        let display = screens.activeDisplayGeometry()
        let anchorCursor = lockedCursorPoint ?? screens.currentMouseLocation()
        return visibility.core.computeBarwiseBarFrame(
            position: barConfig.position,
            panelSize: size,
            anchorFrame: screens.anchorStatusItemFrame(),
            cursorPoint: anchorCursor,
            display: display
        )
    }

    /// Single-row strip sizing accounting for mixed item tiles and passive visual separators.
    public func estimatedPanelSize(entries: [BarwiseBarEntry]) -> BarwiseSize {
        let cfg = barConfig
        let displayMaxWidth = max(240.0, screens.activeDisplayGeometry().screenBounds.width - 32.0)
        let requiredWidth = BarwiseBarLayoutMetrics.requiredContentWidth(
            entries: entries,
            config: cfg,
            resolvedSpacing: resolvedSpacing,
            itemContentWidthProvider: itemContentWidthProvider
        )
        let totalWidth = min(displayMaxWidth, max(44.0, requiredWidth))
        let totalHeight = BarwiseBarLayoutMetrics.panelHeight(for: cfg)
        return BarwiseSize(width: totalWidth, height: totalHeight)
    }

    /// Single-row strip sizing so all hidden items sit cleanly on one horizontal row without wrapping or clipping.
    public func estimatedPanelSize(itemCount: Int) -> BarwiseSize {
        let cfg = barConfig
        let displayMaxWidth = max(240.0, screens.activeDisplayGeometry().screenBounds.width - 32.0)
        let requiredWidth = BarwiseBarLayoutMetrics.requiredContentWidth(
            itemCount: itemCount,
            config: cfg,
            resolvedSpacing: resolvedSpacing
        )
        let totalWidth = min(displayMaxWidth, max(44.0, requiredWidth))
        let totalHeight = BarwiseBarLayoutMetrics.panelHeight(for: cfg)
        return BarwiseSize(width: totalWidth, height: totalHeight)
    }

    // MARK: - Anchor Hover Trigger (B2)

    public func handleAnchorHoverChanged(isHovering: Bool) {
        anchorHoverTask?.cancel()
        anchorHoverTask = nil

        guard isHovering, barConfig.hoverAnchorToReveal else { return }
        guard !isPanelVisible, visibility.engineState.hoverAllowed else { return }

        let delayMs = barConfig.hoverDelayMs
        anchorHoverTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.clock.sleep(for: .milliseconds(Int64(delayMs)))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.visibility.dispatch(.hoverReveal)
        }
    }

    // MARK: - Auto-Hide Strategies (B3)

    public func handlePointerEnteredPanel() {
        isPointerInsidePanel = true
        autoHideTask?.cancel()
        autoHideTask = nil
    }

    public func handlePointerExitedPanel() {
        isPointerInsidePanel = false
        guard isPanelVisible, !isMirroredMenuOpen, !isSettingsPreviewPinned else { return }

        switch barConfig.autoHide {
        case .pointerLeave:
            scheduleAutoHide(afterMs: barConfig.autoHideDelayMs, isHoverLeave: visibility.engineState.revealSource == .hover)
        case .delayedTimer:
            scheduleDelayedAutoHideIfNeeded()
        case .outsideClickOrEscape, .manualToggle:
            // If revealed via hover, leaving the panel should still honor hover-leave cleanly.
            if visibility.engineState.revealSource == .hover {
                scheduleAutoHide(afterMs: barConfig.autoHideDelayMs, isHoverLeave: true)
            }
        }
    }

    public func handleOutsideClick() {
        guard isPanelVisible, !isMirroredMenuOpen, !isSettingsPreviewPinned else { return }
        if barConfig.autoHide != .manualToggle {
            visibility.dispatch(.conceal)
        }
    }

    public func handleEscape() {
        guard isPanelVisible else { return }
        if isSettingsPreviewPinned {
            isSettingsPreviewPinned = false
            onSettingsPreviewPinnedChanged?(false)
        }
        visibility.dispatch(.conceal)
    }

    public func setMirroredMenuOpen(_ open: Bool) {
        isMirroredMenuOpen = open
        if open {
            autoHideTask?.cancel()
            autoHideTask = nil
        } else if isPanelVisible && !isPointerInsidePanel {
            handlePointerExitedPanel()
        }
    }

    public func stop() {
        cancelTimers()
        stopLiveRefreshLoop()
    }

    // MARK: - Helpers

    /// Lightweight background AX refresh strictly while the floating Barwise Bar is open so live
    /// status readouts (e.g., temperatures, percentages, timers) stay fresh with zero idle CPU when closed.
    private func startLiveRefreshLoopIfNeeded() {
        guard liveRefreshTask == nil else { return }
        liveRefreshTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isPanelVisible {
                do {
                    try await self.clock.sleep(for: .milliseconds(1_500))
                } catch {
                    return
                }
                guard !Task.isCancelled, self.isPanelVisible else { return }
                self.accessibility.scheduleSnapshotRefresh()
            }
        }
    }

    private func stopLiveRefreshLoop() {
        liveRefreshTask?.cancel()
        liveRefreshTask = nil
    }

    private func scheduleDelayedAutoHideIfNeeded() {
        guard !isSettingsPreviewPinned, barConfig.autoHide == .delayedTimer else { return }
        let delayMs = max(barConfig.autoHideDelayMs, 1_000)
        scheduleAutoHide(afterMs: delayMs, isHoverLeave: false)
    }

    private func scheduleAutoHide(afterMs delayMs: UInt64, isHoverLeave: Bool) {
        autoHideTask?.cancel()
        autoHideTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.clock.sleep(for: .milliseconds(Int64(delayMs)))
            } catch {
                return
            }
            guard !Task.isCancelled, self.isPanelVisible, !self.isPointerInsidePanel, !self.isMirroredMenuOpen else {
                return
            }
            if isHoverLeave {
                self.visibility.dispatch(.hoverLeave)
            } else {
                self.visibility.dispatch(.conceal)
            }
        }
    }

    private func cancelTimers() {
        autoHideTask?.cancel()
        autoHideTask = nil
        anchorHoverTask?.cancel()
        anchorHoverTask = nil
    }
}
