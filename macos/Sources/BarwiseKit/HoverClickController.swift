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

    /// Called when a deliberate empty-space click or right-click interrupts an active transient reveal,
    /// ensuring a lingering popover can never deadlock Barwise's menu bar controls.
    public var onCancelActiveTransientReveal: (() -> Void)?

    private var hoverRevealTask: Task<Void, Never>?
    private var pendingSecondaryMenuRequest: (request: EmptySpaceContextMenuRequest, expectedUpKind: GlobalEventKind)?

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

        // Suppress all triggers while paused, in Presentation Mode, or during a ⌘-drag.
        // During a transient reveal, suppress passive hover (so moving the cursor doesn't interrupt
        // an open popover) but NEVER block deliberate empty-space clicks or right-clicks.
        if visibility.engineState.isPaused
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
        if visibility.transientRevealTarget != nil && event.kind == .mouseMoved {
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
            pendingSecondaryMenuRequest = nil
            if !event.controlPressed && !triggers.clickEnabled {
                cancelHoverTask()
                return false
            }
        case .rightMouseDown:
            pendingSecondaryMenuRequest = nil
        case .rightMouseUp:
            cancelHoverTask()
            guard let pending = pendingSecondaryMenuRequest, pending.expectedUpKind == .rightMouseUp else {
                pendingSecondaryMenuRequest = nil
                return false
            }
            pendingSecondaryMenuRequest = nil
            if isReleaseNearMenuBarClick(release: event.location, original: pending.request.clickLocation) {
                if visibility.transientRevealTarget != nil {
                    onCancelActiveTransientReveal?()
                }
                onRequestContextMenu?(pending.request)
                return true
            }
            return false
        case .leftMouseUp:
            cancelHoverTask()
            if let pending = pendingSecondaryMenuRequest, pending.expectedUpKind == .leftMouseUp {
                pendingSecondaryMenuRequest = nil
                if isReleaseNearMenuBarClick(release: event.location, original: pending.request.clickLocation) {
                    if visibility.transientRevealTarget != nil {
                        onCancelActiveTransientReveal?()
                    }
                    onRequestContextMenu?(pending.request)
                    return true
                }
            }
            return false
        case .leftMouseDragged, .escapePressed:
            cancelHoverTask()
            pendingSecondaryMenuRequest = nil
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

        var hit = visibility.core.classifyMenuBarPoint(
            point: event.location,
            display: display,
            appMenuFrames: cachedAppMenuFrames,
            statusItemFrames: effectiveStatusFrames
        )

        // For rare deliberate clicks inside the top menu bar band (not notch, not fullscreen),
        // prefer a live <1ms AX point hit-test over cached frames so recently switched apps or
        // newly hidden/shown status items never cause false misses.
        let isDeliberateClick = (event.kind == .rightMouseDown) || (event.kind == .leftMouseDown)
        if isDeliberateClick,
           hit != .outsideMenuBar,
           hit != .fullScreenHidden,
           hit != .overNotch,
           let liveHit = accessibility.liveEmptySpaceCheck(at: event.location)
        {
            // Keep anchor frame exclusion authoritative even if AX didn't resolve Barwise's own button.
            let overBarwiseAnchor = screens.anchorStatusItemFrame().map { rect in
                event.location.x >= rect.x
                    && event.location.x <= rect.x + rect.width
                    && event.location.y >= rect.y
                    && event.location.y <= rect.y + rect.height
            } ?? false
            hit = overBarwiseAnchor ? .overStatusItem : liveHit
        }

        switch event.kind {
        case .leftMouseDown:
            cancelHoverTask()
            lastLeftClickHit = hit
            if event.controlPressed {
                lastContextMenuHit = hit
                guard hit == .emptySpace else { return false }
                pendingSecondaryMenuRequest = (
                    request: makeContextMenuRequest(at: event.location, display: display),
                    expectedUpKind: .leftMouseUp
                )
                return true
            }
            guard triggers.clickEnabled, hit == .emptySpace else { return false }
            if visibility.transientRevealTarget != nil {
                onCancelActiveTransientReveal?()
            }
            visibility.activeDisplayID = display.displayId
            visibility.dispatch(.clickReveal(includeAlwaysHidden: event.optionPressed))
            return true

        case .rightMouseDown:
            cancelHoverTask()
            lastContextMenuHit = hit
            guard hit == .emptySpace else { return false }
            pendingSecondaryMenuRequest = (
                request: makeContextMenuRequest(at: event.location, display: display),
                expectedUpKind: .rightMouseUp
            )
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

        case .leftMouseDragged, .leftMouseUp, .rightMouseUp, .escapePressed:
            cancelHoverTask()
            return false
        }
    }

    public func stop() {
        cancelHoverTask()
        pendingSecondaryMenuRequest = nil
        isPointerHoveringEmptySpace = false
    }

    private func isReleaseNearMenuBarClick(release: BarwisePoint, original: BarwisePoint) -> Bool {
        let dx = abs(release.x - original.x)
        let dy = abs(release.y - original.y)
        return dx <= 48.0 && dy <= 40.0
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

    private func makeContextMenuRequest(at location: BarwisePoint, display: DisplayMenuBarGeometry) -> EmptySpaceContextMenuRequest {
        let anchorY = display.screenBounds.y + max(display.menuBarHeight, 24.0) + 2.0
        return EmptySpaceContextMenuRequest(
            displayID: display.displayId,
            clickLocation: location,
            menuAnchorPoint: BarwisePoint(x: location.x, y: anchorY)
        )
    }

    private func cancelHoverTask() {
        hoverRevealTask?.cancel()
        hoverRevealTask = nil
    }
}
