import Foundation

/// Active ⌘-drag-in session dragging a visible menu bar icon down onto the drop panel (`2.4`).
public struct ActiveDragInSession: Equatable, Sendable {
    public var target: VisibilityTarget
    public var title: String
    public var siblingCount: Int
    public var hoveredDropSection: MenuBarSection?

    public init(
        target: VisibilityTarget,
        title: String,
        siblingCount: Int,
        hoveredDropSection: MenuBarSection? = nil
    ) {
        self.target = target
        self.title = title
        self.siblingCount = siblingCount
        self.hoveredDropSection = hoveredDropSection
    }

    /// Display badge honoring Decision 5 (clear multi-item bundle hint).
    public var badgeText: String {
        siblingCount > 1 ? "\(title) · \(siblingCount) icons" : title
    }
}

/// Active custom pointer-tracked drag session from Barwise Bar (`2.4`):
/// - Horizontally inside Barwise Bar -> reorders custom `barwiseBarOrder` (`inBarTargetIndex`)
/// - Upward onto the top menu bar -> moves back to `Visible` with midpoint positioning (`insertionSlot`)
///
/// Strictly avoids `NSDraggingSession` so dragging near the top screen edge never opens Mission Control (`L-009`).
public struct ActiveDragOutSession: Equatable, Sendable {
    public var item: BarwiseBarItem
    public var cursorPoint: BarwisePoint
    public var insertionSlot: DragInsertionSlot?
    public var inBarTargetIndex: Int?

    public init(
        item: BarwiseBarItem,
        cursorPoint: BarwisePoint,
        insertionSlot: DragInsertionSlot? = nil,
        inBarTargetIndex: Int? = nil
    ) {
        self.item = item
        self.cursorPoint = cursorPoint
        self.insertionSlot = insertionSlot
        self.inBarTargetIndex = inBarTargetIndex
    }

    public var ghostBadgeText: String {
        item.siblingCount > 1 ? "\(item.fullDisplayName) · \(item.siblingCount) icons" : item.fullDisplayName
    }
}

/// Coordinates Two-Way ⌘-Drag Direct-to-Drawer (`2.4` / `A5` / `L-009`):
/// - **Drag-In (`Menu Bar -> Drop Panel`):** Detects `⌘`-mouse-down on a visible menu bar item
///   (with stale-hit-test drag-window fallback), shows dual `Hidden` / `Always Hidden` drop pills,
///   waits 50ms after drop (`L-009`), then mutates the section.
/// - **Drag-Out (`Barwise Bar -> Menu Bar`):** Custom pointer tracking with live insertion marker
///   computed by Rust `compute_drag_insertion_slot`, writes midpoint to `TrailingItemPreferredPositions`,
///   then moves the item back to `Visible`.
@MainActor
public final class DragDropCoordinator {
    /// Post-drop settle delay so `MenuBarAgent` finishes snapping the icon back before switching off (`L-009`).
    public static let postDropSettleDelayMs: Int64 = 50

    private let visibility: VisibilityCoordinator
    private let accessibility: any AccessibilityClient
    private let windowList: any WindowListProviding
    private let screens: any ScreenProviding
    private let clock: any BarwiseClock
    private let appDisplayNameProvider: (String) -> String

    public private(set) var dragInSession: ActiveDragInSession?
    public private(set) var dragOutSession: ActiveDragOutSession?
    public private(set) var lastDragError: String?

    /// Drop-zone pill rects updated by the AppKit drop panel when displayed (in top-left coordinates).
    public var hiddenPillFrame: BarwiseRect?
    public var alwaysHiddenPillFrame: BarwiseRect?

    /// Live Barwise Bar panel rect and ordered items/entries for in-bar drag reordering.
    public var barwiseBarFrameProvider: () -> BarwiseRect? = { nil }
    public var barwiseBarItemsProvider: () -> [BarwiseBarItem] = { [] }
    public var barwiseBarEntriesProvider: (() -> [BarwiseBarEntry])?

    public var onDragStateChanged: (() -> Void)?

    private var cachedVisibleItems: [AXMenuBarItemInfo] = []
    private var postDropTask: Task<Void, Never>?

    public init(
        visibility: VisibilityCoordinator,
        accessibility: any AccessibilityClient,
        windowList: any WindowListProviding,
        screens: any ScreenProviding,
        clock: any BarwiseClock = SystemClock(),
        appDisplayNameProvider: @escaping (String) -> String = BarwiseItemCatalog.defaultDisplayName(forBundleID:)
    ) {
        self.visibility = visibility
        self.accessibility = accessibility
        self.windowList = windowList
        self.screens = screens
        self.clock = clock
        self.appDisplayNameProvider = appDisplayNameProvider
    }

    public func rebuildVisibleItemCache() {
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
        cachedVisibleItems = accessibility
            .visibleExtraMenuBarItems()
            .filter { !hiddenAppIDs.contains($0.bundleID) }
    }

    // MARK: - Drag-In (Menu Bar -> Hidden / Always Hidden Pills)

    public func handleGlobalEvent(_ event: GlobalPointerEvent) {
        // Never process ⌘-drag mutations while Barwise is Paused or in Presentation Mode (`M-027`).
        let isPresentationActive = visibility.core.isPresentationActive(
            state: visibility.engineState,
            config: visibility.config
        )
        if visibility.engineState.isPaused || isPresentationActive {
            if dragInSession != nil || dragOutSession != nil {
                cancelAllDrags()
            }
            return
        }

        switch event.kind {
        case .leftMouseDown:
            guard visibility.config.commandDragToDrawerEnabled,
                  event.commandPressed,
                  dragOutSession == nil
            else { return }
            tryBeginDragIn(at: event.location)

        case .rightMouseDown, .rightMouseUp:
            break

        case .leftMouseDragged:
            // Also initiate drag-in on the first ⌘-drag event if MenuBarAgent swallowed mouseDown.
            if visibility.config.commandDragToDrawerEnabled
                && dragInSession == nil
                && dragOutSession == nil
                && event.commandPressed
            {
                tryBeginDragIn(at: event.location)
            }
            guard var session = dragInSession else { return }
            let hovered = hitTestDropPill(at: event.location)
            if session.hoveredDropSection != hovered {
                session.hoveredDropSection = hovered
                dragInSession = session
                onDragStateChanged?()
            }

        case .mouseMoved:
            guard var session = dragInSession else { return }
            let hovered = hitTestDropPill(at: event.location)
            if session.hoveredDropSection != hovered {
                session.hoveredDropSection = hovered
                dragInSession = session
                onDragStateChanged?()
            }

        case .leftMouseUp:
            guard let session = dragInSession else { return }
            let dropSection = hitTestDropPill(at: event.location) ?? session.hoveredDropSection
            dragInSession = nil
            onDragStateChanged?()

            guard let targetSection = dropSection,
                  targetSection == .hidden || targetSection == .alwaysHidden
            else {
                return
            }

            postDropTask?.cancel()
            postDropTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.clock.sleep(for: .milliseconds(Self.postDropSettleDelayMs))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                do {
                    try self.visibility.updateSection(target: session.target, section: targetSection)
                    self.lastDragError = nil
                } catch {
                    self.lastDragError = error.localizedDescription
                }
                self.onDragStateChanged?()
            }

        case .escapePressed:
            cancelAllDrags()
        }
    }

    private func tryBeginDragIn(at point: BarwisePoint) {
        let display = screens.displayGeometry(containing: point)
        guard !display.isFullscreenHidden,
              point.y >= display.screenBounds.y,
              point.y <= display.screenBounds.y + display.menuBarHeight
        else {
            return
        }

        // 1. Live AX element hit-test directly at cursor (finds Spotlight, Wi-Fi, Bluetooth, Sound, and apps)
        let directHit = accessibility.extraMenuBarItem(at: point)

        // 2. Fallback to cached visible AX items & drag-window heuristic
        if directHit == nil && cachedVisibleItems.isEmpty {
            rebuildVisibleItemCache()
        }

        let matched = directHit
            ?? hitTestVisibleMenuBarItem(at: point)
            ?? fallbackDragWindowItem(near: point, display: display)

        guard let axItem = matched,
              let resolved = BarwiseItemCatalog.resolveManageableTarget(
                forAXItem: axItem,
                isProtected: { visibility.core.isProtectedAppID($0) },
                appDisplayName: appDisplayNameProvider
              )
        else {
            return
        }

        let siblingCount: Int
        if case .app(let appID) = resolved.target {
            siblingCount = max(1, cachedVisibleItems.filter { $0.bundleID == appID }.count)
        } else {
            siblingCount = 1
        }

        dragInSession = ActiveDragInSession(
            target: resolved.target,
            title: resolved.title,
            siblingCount: siblingCount,
            hoveredDropSection: nil
        )
        onDragStateChanged?()
    }

    private func hitTestVisibleMenuBarItem(at point: BarwisePoint) -> AXMenuBarItemInfo? {
        for item in cachedVisibleItems {
            guard let frame = item.frame else { continue }
            if point.x >= frame.x && point.x <= frame.x + frame.width
                && point.y >= frame.y && point.y <= frame.y + frame.height
            {
                // Stale hit-test guard (L-009): skip if Barwise already switched this app off.
                let target = VisibilityTarget.app(id: item.bundleID)
                if visibility.effectiveSection(for: target) == .visible {
                    return item
                }
            }
        }
        return nil
    }

    /// Fallback when `MenuBarAgent` briefly reports a stale hidden slot right after a switch (`L-009`):
    /// looks for a high-layer drag window above/near the menu bar and matches the closest visible item.
    private func fallbackDragWindowItem(
        near point: BarwisePoint,
        display: DisplayMenuBarGeometry
    ) -> AXMenuBarItemInfo? {
        let windows = windowList.listWindows()
        let hasDragWindow = windows.contains { win in
            win.isOnscreen
                && win.layer >= 24
                && win.bounds.y <= display.screenBounds.y + display.menuBarHeight
                && win.bounds.width >= 10
                && win.bounds.width <= 120
                && abs((win.bounds.x + win.bounds.width * 0.5) - point.x) <= 48
        }
        guard hasDragWindow else { return nil }

        // Choose nearest non-hidden visible item horizontally
        return cachedVisibleItems
            .filter { item in
                guard item.frame != nil else { return false }
                let target = VisibilityTarget.app(id: item.bundleID)
                return visibility.effectiveSection(for: target) == .visible
            }
            .min { lhs, rhs in
                let lx = (lhs.frame?.x ?? 0) + (lhs.frame?.width ?? 0) * 0.5
                let rx = (rhs.frame?.x ?? 0) + (rhs.frame?.width ?? 0) * 0.5
                return abs(lx - point.x) < abs(rx - point.x)
            }
    }

    private func hitTestDropPill(at point: BarwisePoint) -> MenuBarSection? {
        if let rect = hiddenPillFrame, rectContains(rect, point) {
            return .hidden
        }
        if let rect = alwaysHiddenPillFrame, rectContains(rect, point) {
            return .alwaysHidden
        }
        return nil
    }

    // MARK: - Drag-Out (Custom Pointer Tracking: Barwise Bar -> Top Menu Bar)

    public func beginDragOut(item: BarwiseBarItem, at point: BarwisePoint) {
        dragInSession = nil
        if cachedVisibleItems.isEmpty {
            rebuildVisibleItemCache()
        }
        dragOutSession = ActiveDragOutSession(
            item: item,
            cursorPoint: point,
            insertionSlot: nil
        )
        onDragStateChanged?()
    }

    public func updateDragOut(to point: BarwisePoint) {
        guard var session = dragOutSession else { return }
        session.cursorPoint = point

        let display = screens.displayGeometry(containing: point)
        let inMenuBarDropZone =
            !display.isFullscreenHidden
            && point.y >= display.screenBounds.y - 8.0
            && point.y <= display.screenBounds.y + display.menuBarHeight + 18.0

        if inMenuBarDropZone {
            let slots = buildVisibleSlotFrames()
            session.insertionSlot = visibility.core.computeDragInsertionSlot(
                cursorX: point.x,
                visibleSlots: slots
            )
            session.inBarTargetIndex = nil
        } else {
            session.insertionSlot = nil
            session.inBarTargetIndex = computeInBarDropIndex(at: point)
        }

        dragOutSession = session
        onDragStateChanged?()
    }

    /// Finishes custom pointer drag from Barwise Bar:
    /// - Over top menu bar -> midpoint-reorders and moves target back to `Visible`.
    /// - Inside Barwise Bar -> reorders custom `barwiseBarOrder` and persists immediately.
    /// - Elsewhere -> cancels cleanly with zero mutation.
    @discardableResult
    public func finishDragOut(at point: BarwisePoint) -> Bool {
        updateDragOut(to: point)
        guard let session = dragOutSession else { return false }
        dragOutSession = nil

        if let slot = session.insertionSlot {
            do {
                if let movedKey = session.item.positionKey {
                    _ = try? visibility.reorderSlot(
                        movedKey: movedKey,
                        rightNeighbor: slot.rightNeighborKey,
                        leftNeighbor: slot.leftNeighborKey
                    )
                }
                try visibility.updateSection(target: session.item.target, section: .visible)
                lastDragError = nil
                onDragStateChanged?()
                return true
            } catch {
                lastDragError = error.localizedDescription
                onDragStateChanged?()
                return false
            }
        }

        if let targetIdx = session.inBarTargetIndex {
            let currentEntries = currentBarwiseBarEntries()
            var ids = currentEntries.map(\.orderID)
            if let fromIdx = ids.firstIndex(of: session.item.id) {
                ids.remove(at: fromIdx)
                let adjustedIdx = min(max(0, targetIdx > fromIdx ? targetIdx - 1 : targetIdx), ids.count)
                ids.insert(session.item.id, at: adjustedIdx)
                do {
                    try visibility.updateBarwiseBarOrder(ids)
                    lastDragError = nil
                    onDragStateChanged?()
                    return true
                } catch {
                    lastDragError = error.localizedDescription
                }
            }
        }

        onDragStateChanged?()
        return false
    }

    private func currentBarwiseBarEntries() -> [BarwiseBarEntry] {
        if let provider = barwiseBarEntriesProvider {
            return provider()
        }
        return barwiseBarItemsProvider().map { .item($0) }
    }

    private func computeInBarDropIndex(at point: BarwisePoint) -> Int? {
        guard let barFrame = barwiseBarFrameProvider() else { return nil }
        let entries = currentBarwiseBarEntries()
        guard entries.count > 1 else { return nil }

        // Generous vertical tolerance around the single-row Barwise Bar strip
        guard point.y >= barFrame.y - 12.0,
              point.y <= barFrame.y + barFrame.height + 28.0,
              point.x >= barFrame.x - 16.0,
              point.x <= barFrame.x + barFrame.width + 16.0
        else {
            return nil
        }

        let barConfig = visibility.config.barwiseBar
        let resolvedSpacing = visibility.core.resolveBarwiseBarSpacing(config: visibility.config)
        return BarwiseBarLayoutMetrics.inBarDropIndex(
            cursorX: point.x,
            barFrame: barFrame,
            entries: entries,
            config: barConfig,
            resolvedSpacing: resolvedSpacing
        )
    }

    public func cancelAllDrags() {
        postDropTask?.cancel()
        postDropTask = nil
        let hadAny = dragInSession != nil || dragOutSession != nil
        dragInSession = nil
        dragOutSession = nil
        if hadAny {
            onDragStateChanged?()
        }
    }

    private func buildVisibleSlotFrames() -> [MenuBarSlotFrame] {
        var result: [MenuBarSlotFrame] = []
        let positions = visibility.preferredPositions

        for ax in cachedVisibleItems {
            guard let frame = ax.frame else { continue }
            let key: String
            if let autosave = ax.autosaveName,
               let matched = positions.first(where: { $0.key == "status:\(ax.bundleID)::\(autosave)" }) {
                key = matched.key
            } else if let matched = positions.first(where: {
                VisibilityCoordinator.extractBundleID(fromPositionKey: $0.key) == ax.bundleID
            }) {
                key = matched.key
            } else {
                key = "status:\(ax.bundleID)::Item-\(ax.itemIndex)"
            }
            result.append(MenuBarSlotFrame(key: key, appId: ax.bundleID, bounds: frame))
        }
        return result
    }

    private func rectContains(_ rect: BarwiseRect, _ point: BarwisePoint) -> Bool {
        point.x >= rect.x
            && point.x <= rect.x + rect.width
            && point.y >= rect.y
            && point.y <= rect.y + rect.height
    }
}
