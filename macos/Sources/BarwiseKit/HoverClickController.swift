import Foundation

/// Drives Empty Menu Bar Space Hover & Click triggers (`2.3` / `B6`) using a zero-polling
/// AX bounds cache rebuilt only on `AXLayoutChanged` / frontmost changes, guarded by the
/// Rust hover/click permission latch (`EngineState.hoverAllowed`).
@MainActor
public final class HoverClickController {
    private let visibility: VisibilityCoordinator
    private let accessibility: any AccessibilityClient
    private let screens: any ScreenProviding
    private let clock: any BarwiseClock

    public private(set) var cachedAppMenuFrames: [BarwiseRect] = []
    public private(set) var cachedStatusItemFrames: [BarwiseRect] = []
    public private(set) var isPointerHoveringEmptySpace = false

    /// Closure letting AppKit tell us if the pointer is currently inside the open Barwise Bar panel.
    public var isPointerOverBarwiseBar: () -> Bool = { false }

    private var hoverRevealTask: Task<Void, Never>?

    public init(
        visibility: VisibilityCoordinator,
        accessibility: any AccessibilityClient,
        screens: any ScreenProviding,
        clock: any BarwiseClock = SystemClock()
    ) {
        self.visibility = visibility
        self.accessibility = accessibility
        self.screens = screens
        self.clock = clock
    }

    /// Rebuilds the cached AX menu/status-item bounds (call on `AXLayoutChanged` or app switch).
    /// Excludes apps whose `isAllowed == false` because macOS 27.2.1 keeps stale AX frames for hidden apps (`L-017`).
    public func rebuildBoundsCache() {
        cachedAppMenuFrames = accessibility.frontmostAppMenuFrames()
        let hiddenAppIDs = Set(
            visibility.discoveredApps.compactMap { entry -> String? in
                guard !entry.isAllowed else { return nil }
                return entry.key.canonicalID
            }
        )
        cachedStatusItemFrames = accessibility
            .visibleExtraMenuBarItems()
            .filter { !hiddenAppIDs.contains($0.bundleID) }
            .compactMap(\.frame)
    }

    /// Processes a passive `CGEventTap` pointer event (`mouseMoved` / `leftMouseDown`).
    public func handlePointerEvent(_ event: GlobalPointerEvent) {
        let triggers = visibility.config.emptySpaceTriggers
        guard triggers.clickEnabled || triggers.hoverEnabled else {
            cancelHoverTask()
            isPointerHoveringEmptySpace = false
            return
        }

        // Suppress triggers while paused, in Presentation Mode, or during a ⌘-drag.
        if visibility.engineState.isPaused
            || visibility.core.isPresentationActive(
                state: visibility.engineState,
                config: visibility.config
            )
            || event.commandPressed
        {
            cancelHoverTask()
            isPointerHoveringEmptySpace = false
            return
        }

        let display = screens.displayGeometry(containing: event.location)
        let hit = visibility.core.classifyMenuBarPoint(
            point: event.location,
            display: display,
            appMenuFrames: cachedAppMenuFrames,
            statusItemFrames: cachedStatusItemFrames
        )

        switch event.kind {
        case .leftMouseDown:
            cancelHoverTask()
            guard triggers.clickEnabled, hit == .emptySpace else { return }
            visibility.activeDisplayID = display.displayId
            visibility.dispatch(.clickReveal(includeAlwaysHidden: event.optionPressed))

        case .mouseMoved:
            guard triggers.hoverEnabled else { return }
            if hit == .emptySpace {
                if !isPointerHoveringEmptySpace {
                    isPointerHoveringEmptySpace = true
                    scheduleHoverRevealIfAllowed(
                        displayID: display.displayId,
                        delayMs: triggers.hoverDelayMs
                    )
                }
            } else {
                isPointerHoveringEmptySpace = false
                cancelHoverTask()

                // Conceal hover-initiated reveal when pointer leaves the menu bar band
                // (unless pointer moved down into an open Barwise Bar panel).
                if hit == .outsideMenuBar
                    && visibility.engineState.isRevealed
                    && visibility.engineState.revealSource == .hover
                    && !isPointerOverBarwiseBar()
                {
                    visibility.dispatch(.hoverLeave)
                }
            }

        case .leftMouseDragged, .leftMouseUp, .escapePressed:
            cancelHoverTask()
        }
    }

    public func stop() {
        cancelHoverTask()
        isPointerHoveringEmptySpace = false
    }

    private func scheduleHoverRevealIfAllowed(displayID: String, delayMs: UInt64) {
        cancelHoverTask()
        guard visibility.engineState.hoverAllowed, !visibility.engineState.isRevealed else {
            return
        }
        hoverRevealTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.clock.sleep(for: .milliseconds(Int64(delayMs)))
            } catch {
                return
            }
            guard !Task.isCancelled, self.isPointerHoveringEmptySpace else { return }
            self.visibility.activeDisplayID = displayID
            self.visibility.dispatch(.hoverReveal)
        }
    }

    private func cancelHoverTask() {
        hoverRevealTask?.cancel()
        hoverRevealTask = nil
    }
}
