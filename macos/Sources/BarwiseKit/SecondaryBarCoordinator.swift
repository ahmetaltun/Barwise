import Foundation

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
    public private(set) var panelFrame: BarwiseRect?
    public private(set) var isPointerInsidePanel = false
    public private(set) var isMirroredMenuOpen = false

    /// Called whenever panel visibility, items, or geometry changes so AppKit updates the `NSPanel`.
    public var onPresentationChanged: (() -> Void)?

    private var autoHideTask: Task<Void, Never>?
    private var anchorHoverTask: Task<Void, Never>?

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

    /// Recomputes panel visibility, filtered items, and clamped screen frame from `VisibilityCoordinator`.
    public func syncFromVisibility() {
        let state = visibility.engineState
        let presentationActive = visibility.core.isPresentationActive(
            state: state,
            config: visibility.config
        )
        let shouldShow =
            state.isRevealed
            && visibility.activeDisplayRevealMode() == .barwiseBar
            && !state.isPaused
            && !presentationActive

        let wasVisible = isPanelVisible

        if shouldShow {
            let all = BarwiseItemCatalog.buildAllItems(
                visibility: visibility,
                accessibility: accessibility,
                appDisplayName: appDisplayNameProvider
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
            isPanelVisible = true
            panelFrame = computePanelFrame(forItemCount: items.count)

            if !wasVisible {
                scheduleDelayedAutoHideIfNeeded()
            }
        } else {
            cancelTimers()
            isPanelVisible = false
            items = []
            panelFrame = nil
            isPointerInsidePanel = false
            isMirroredMenuOpen = false
            guard wasVisible else { return }
        }

        onPresentationChanged?()
    }

    /// Computes clamped panel frame for an explicit measured SwiftUI size (or estimated size).
    public func computePanelFrame(
        forItemCount count: Int,
        explicitSize: BarwiseSize? = nil
    ) -> BarwiseRect {
        let size = explicitSize ?? estimatedPanelSize(itemCount: count)
        let display = screens.activeDisplayGeometry()
        return visibility.core.computeBarwiseBarFrame(
            position: barConfig.position,
            panelSize: size,
            anchorFrame: screens.anchorStatusItemFrame(),
            cursorPoint: screens.currentMouseLocation(),
            display: display
        )
    }

    /// Single-row strip sizing so all hidden items sit cleanly on one horizontal row without wrapping or clipping.
    public func estimatedPanelSize(itemCount: Int) -> BarwiseSize {
        let cfg = barConfig
        let tileWidth = cfg.showLabels ? max(70.0, Double(cfg.iconSizePt) + 46.0) : max(42.0, Double(cfg.iconSizePt) + 20.0)
        let tileHeight = Double(cfg.iconSizePt) + (cfg.showLabels ? 26.0 : 18.0)
        let spacing = Double(cfg.itemSpacingPt)

        let displayMaxWidth = max(240.0, screens.activeDisplayGeometry().screenBounds.width - 32.0)

        let itemsWidth: Double
        if itemCount == 0 {
            itemsWidth = 156.0
        } else {
            itemsWidth = Double(itemCount) * tileWidth + Double(max(0, itemCount - 1)) * spacing
        }

        // Horizontal padding (24pt) + divider & spacing (18pt) + trailing ⋯ button (28pt)
        let totalWidth = min(displayMaxWidth, max(160.0, itemsWidth + 70.0))
        let totalHeight = max(44.0, tileHeight + 14.0)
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
        guard isPanelVisible, !isMirroredMenuOpen else { return }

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
        guard isPanelVisible, !isMirroredMenuOpen else { return }
        if barConfig.autoHide != .manualToggle {
            visibility.dispatch(.conceal)
        }
    }

    public func handleEscape() {
        guard isPanelVisible else { return }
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
    }

    // MARK: - Helpers

    private func scheduleDelayedAutoHideIfNeeded() {
        guard barConfig.autoHide == .delayedTimer else { return }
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
