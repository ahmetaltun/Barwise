import Foundation

/// Request emitted when the user right-clicks or Control+clicks empty menu bar space.
public struct EmptySpaceContextMenuRequest: Equatable, Sendable {
    public var displayID: String
    public var clickLocation: BarwisePoint
    public var menuAnchorPoint: BarwisePoint

    public init(
        displayID: String,
        clickLocation: BarwisePoint,
        menuAnchorPoint: BarwisePoint
    ) {
        self.displayID = displayID
        self.clickLocation = clickLocation
        self.menuAnchorPoint = menuAnchorPoint
    }
}

/// Drives Empty Menu Bar Space Hover, Click & Right-Click triggers (`2.3` / `B6`) using a zero-polling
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
    public private(set) var lastLeftClickHit: EmptySpaceHitResult?
    public private(set) var lastContextMenuHit: EmptySpaceHitResult?

    /// Closure letting AppKit tell us if the pointer is currently inside the open Barwise Bar panel.
    public var isPointerOverBarwiseBar: () -> Bool = { false }

    /// Called when a right-click or Control+left-click lands on empty menu bar space.
    public var onRequestContextMenu: ((EmptySpaceContextMenuRequest) -> Void)?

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
    /// Excludes apps (and their LoginItem helpers) whose `isAllowed == false` because macOS 27.2.1
    /// keeps stale AX frames for hidden apps (`L-017`).
    public func rebuildBoundsCache() {
        cachedAppMenuFrames = accessibility.frontmostAppMenuFrames()
        var hiddenAppIDs = Set<String>()
        for entry in visibility.discoveredApps where !entry.isAllowed {
            if let canonical = entry.key.canonicalID {
                hiddenAppIDs.insert(canonical)
            }
            for loc in entry.menuItemLocations {
                if let helperID = loc.canonicalID {
                    hiddenAppIDs.insert(helperID)
                }
            }
        }
        cachedStatusItemFrames = accessibility
            .visibleExtraMenuBarItems()
            .filter { !hiddenAppIDs.contains($0.bundleID) }
            .compactMap(\.frame)
    }

    /// Processes a passive `CGEventTap` pointer event (`mouseMoved` / `leftMouseDown` / `rightMouseDown`).
    /// Returns `true` if a click was handled as an empty menu bar space reveal or context-menu trigger
    /// (so callers do not also treat the same click as an outside-click panel dismissal).
    @discardableResult
    public func handlePointerEvent(_ event: GlobalPointerEvent) -> Bool {
        let triggers = visibility.config.emptySpaceTriggers

        // Suppress triggers while paused, in Presentation Mode, during transient reveal, or during a ⌘-drag.
        if visibility.engineState.isPaused
            || visibility.transientRevealTarget != nil
            || visibility.core.isPresentationActive(
                state: visibility.engineState,
                config: visibility.config
            )
            || event.commandPressed
        {
            cancelHoverTask()
            isPointerHoveringEmptySpace = false
            return false
        }

        // Fast-path: skip screen/AX geometry work for non-applicable pointer events.
        switch event.kind {
        case .mouseMoved:
            guard triggers.hoverEnabled else {
                cancelHoverTask()
                isPointerHoveringEmptySpace = false
                return false
            }
        case .leftMouseDown:
            if !event.controlPressed && !triggers.clickEnabled {
                cancelHoverTask()
                return false
            }
        case .rightMouseDown:
            break
        case .leftMouseDragged, .leftMouseUp, .escapePressed:
            cancelHoverTask()
            return false
        }

        let display = screens.displayGeometry(containing: event.location)
        var effectiveStatusFrames = cachedStatusItemFrames
        if let anchorFrame = screens.anchorStatusItemFrame(),
           anchorFrame.width > 0.5,
           anchorFrame.height > 0.5
        {
            effectiveStatusFrames.append(anchorFrame)
        }

        let hit = visibility.core.classifyMenuBarPoint(
            point: event.location,
            display: display,
            appMenuFrames: cachedAppMenuFrames,
            statusItemFrames: effectiveStatusFrames
        )

        switch event.kind {
        case .leftMouseDown:
            cancelHoverTask()
            lastLeftClickHit = hit
            if event.controlPressed {
                lastContextMenuHit = hit
                guard hit == .emptySpace else { return false }
                emitContextMenuRequest(at: event.location, display: display)
                return true
            }
            guard triggers.clickEnabled, hit == .emptySpace else { return false }
            visibility.activeDisplayID = display.displayId
            visibility.dispatch(.clickReveal(includeAlwaysHidden: event.optionPressed))
            return true

        case .rightMouseDown:
            cancelHoverTask()
            lastContextMenuHit = hit
            guard hit == .emptySpace else { return false }
            emitContextMenuRequest(at: event.location, display: display)
            return true

        case .mouseMoved:
            guard triggers.hoverEnabled else { return false }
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
            return false

        case .leftMouseDragged, .leftMouseUp, .escapePressed:
            cancelHoverTask()
            return false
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

    private func emitContextMenuRequest(at location: BarwisePoint, display: DisplayMenuBarGeometry) {
        let anchorY = display.screenBounds.y + max(display.menuBarHeight, 24.0) + 2.0
        let request = EmptySpaceContextMenuRequest(
            displayID: display.displayId,
            clickLocation: location,
            menuAnchorPoint: BarwisePoint(x: location.x, y: anchorY)
        )
        onRequestContextMenu?(request)
    }

    private func cancelHoverTask() {
        hoverRevealTask?.cancel()
        hoverRevealTask = nil
    }
}
