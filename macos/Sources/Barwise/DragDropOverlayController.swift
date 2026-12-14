import AppKit
import BarwiseKit
import SwiftUI

@MainActor
private final class DragInDropZoneModel: ObservableObject {
    @Published var badgeText: String = ""
    @Published var hoveredSection: MenuBarSection?
}

@MainActor
private final class DragOutGhostModel: ObservableObject {
    @Published var item: BarwiseBarItem?
    @Published var badgeText: String = ""
    @Published var isOverMenuBar: Bool = false
    @Published var isReorderingInBar: Bool = false
}

/// Manages non-activating Liquid Glass overlay windows for Two-Way ⌘-Drag (`2.4` / `A5`):
/// 1. **Drag-In Drop Panel:** Dual `Hidden` / `Always Hidden` pills beneath Barwise's anchor icon.
/// 2. **Drag-Out Ghost Pill:** Follows custom pointer tracking without `NSDraggingSession` (`L-009`).
/// 3. **Top-Bar Insertion Marker:** Vertical accent bar at `DragInsertionSlot.indicatorX`.
@MainActor
final class DragDropOverlayController {
    private let coordinator: DragDropCoordinator
    private let screens: ScreenGeometryProvider

    private let dropZoneModel = DragInDropZoneModel()
    private let ghostModel = DragOutGhostModel()

    private var dropZonePanel: BarwiseFloatingPanel?
    private var ghostPanel: BarwiseFloatingPanel?
    private var insertionMarkerPanel: BarwiseFloatingPanel?

    init(coordinator: DragDropCoordinator, screens: ScreenGeometryProvider) {
        self.coordinator = coordinator
        self.screens = screens
    }

    func syncOverlays() {
        syncDragInDropZone()
        syncDragOutOverlays()
    }

    func closeAll() {
        dropZonePanel?.orderOut(nil)
        ghostPanel?.orderOut(nil)
        insertionMarkerPanel?.orderOut(nil)
        coordinator.hiddenPillFrame = nil
        coordinator.alwaysHiddenPillFrame = nil
    }

    // MARK: - Drag-In Drop Panel

    private func syncDragInDropZone() {
        guard let session = coordinator.dragInSession else {
            dropZonePanel?.orderOut(nil)
            coordinator.hiddenPillFrame = nil
            coordinator.alwaysHiddenPillFrame = nil
            return
        }

        dropZoneModel.badgeText = session.badgeText
        dropZoneModel.hoveredSection = session.hoveredDropSection

        let panelSize = BarwiseSize(width: 288, height: 82)
        let display = screens.activeDisplayGeometry()
        let anchor = screens.anchorStatusItemFrame()

        let minX = display.screenBounds.x + 8
        let maxX = max(minX, display.screenBounds.x + display.screenBounds.width - 8 - panelSize.width)
        let anchorMidX = anchor.map { $0.x + $0.width * 0.5 } ?? (display.screenBounds.x + display.screenBounds.width - 180)
        let topLeftRect = BarwiseRect(
            x: min(max(anchorMidX - panelSize.width * 0.5, minX), maxX),
            y: display.screenBounds.y + display.menuBarHeight + 8,
            width: panelSize.width,
            height: panelSize.height
        )

        // Compute deterministic pill hit rectangles matching the SwiftUI layout (padding 10pt, 2 equal pills)
        let pillY = topLeftRect.y + 34
        let pillHeight = 38.0
        let pillWidth = (topLeftRect.width - 30.0) * 0.5
        coordinator.hiddenPillFrame = BarwiseRect(
            x: topLeftRect.x + 10,
            y: pillY,
            width: pillWidth,
            height: pillHeight
        )
        coordinator.alwaysHiddenPillFrame = BarwiseRect(
            x: topLeftRect.x + 20 + pillWidth,
            y: pillY,
            width: pillWidth,
            height: pillHeight
        )

        let panel = ensureDropZonePanel()
        panel.setFrame(ScreenGeometryProvider.topLeftToCocoa(topLeftRect), display: true)
        panel.orderFrontRegardless()
    }

    private func ensureDropZonePanel() -> BarwiseFloatingPanel {
        if let existing = dropZonePanel { return existing }
        let panel = BarwiseFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 288, height: 82),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.allowsKeyWindow = false
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let hosting = NSHostingController(rootView: DragInDropZoneView(model: dropZoneModel))
        hosting.sizingOptions = []
        panel.contentViewController = hosting
        dropZonePanel = panel
        return panel
    }

    // MARK: - Drag-Out Ghost & Insertion Marker

    private func syncDragOutOverlays() {
        guard let session = coordinator.dragOutSession else {
            ghostPanel?.orderOut(nil)
            insertionMarkerPanel?.orderOut(nil)
            return
        }

        ghostModel.item = session.item
        ghostModel.badgeText = session.ghostBadgeText
        ghostModel.isOverMenuBar = session.insertionSlot != nil
        ghostModel.isReorderingInBar = session.inBarTargetIndex != nil

        let ghostSize = BarwiseSize(width: 196, height: 34)
        let ghostRect = BarwiseRect(
            x: session.cursorPoint.x - ghostSize.width * 0.5,
            y: session.cursorPoint.y + 14,
            width: ghostSize.width,
            height: ghostSize.height
        )
        let gPanel = ensureGhostPanel()
        gPanel.setFrame(ScreenGeometryProvider.topLeftToCocoa(ghostRect), display: true)
        gPanel.orderFrontRegardless()

        if let slot = session.insertionSlot {
            let display = screens.displayGeometry(containing: session.cursorPoint)
            let markerRect = BarwiseRect(
                x: slot.indicatorX - 2.0,
                y: display.screenBounds.y + 3.0,
                width: 4.0,
                height: max(18.0, display.menuBarHeight - 6.0)
            )
            let mPanel = ensureInsertionMarkerPanel()
            mPanel.setFrame(ScreenGeometryProvider.topLeftToCocoa(markerRect), display: true)
            mPanel.orderFrontRegardless()
        } else {
            insertionMarkerPanel?.orderOut(nil)
        }
    }

    private func ensureGhostPanel() -> BarwiseFloatingPanel {
        if let existing = ghostPanel { return existing }
        let panel = BarwiseFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 196, height: 34),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.allowsKeyWindow = false
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let hosting = NSHostingController(rootView: DragOutGhostView(model: ghostModel))
        hosting.sizingOptions = []
        panel.contentViewController = hosting
        ghostPanel = panel
        return panel
    }

    private func ensureInsertionMarkerPanel() -> BarwiseFloatingPanel {
        if let existing = insertionMarkerPanel { return existing }
        let panel = BarwiseFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 4, height: 24),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.allowsKeyWindow = false
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let hosting = NSHostingController(
            rootView: Capsule()
                .fill(Color.accentColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        )
        hosting.sizingOptions = []
        panel.contentViewController = hosting
        insertionMarkerPanel = panel
        return panel
    }
}

private struct DragInDropZoneView: View {
    @ObservedObject var model: DragInDropZoneModel

    var body: some View {
        VStack(spacing: 8) {
            Text("Move \(model.badgeText) to:")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                dropPill(
                    title: "Hidden",
                    symbol: "menubar.dock.rectangle",
                    highlighted: model.hoveredSection == .hidden,
                    tint: .blue
                )
                dropPill(
                    title: "Always Hidden",
                    symbol: "eye.slash",
                    highlighted: model.hoveredSection == .alwaysHidden,
                    tint: .purple
                )
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .barwiseLiquidGlassBackground(cornerRadius: 14)
    }

    private func dropPill(
        title: String,
        symbol: String,
        highlighted: Bool,
        tint: Color
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.caption)
            Text(title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(highlighted ? tint.opacity(0.28) : Color.primary.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(highlighted ? tint : Color.clear, lineWidth: 1.5)
        )
    }
}

private struct DragOutGhostView: View {
    @ObservedObject var model: DragOutGhostModel

    var body: some View {
        HStack(spacing: 6) {
            if let item = model.item {
                Image(nsImage: AppMetadataResolver.icon(forItem: item, size: 18))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 18, height: 18)
            }
            Text(model.badgeText)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 2)
            Image(
                systemName: model.isOverMenuBar
                    ? "checkmark.circle.fill"
                    : (model.isReorderingInBar ? "arrow.left.arrow.right" : "arrow.up.to.line")
            )
            .font(.caption)
            .foregroundStyle(model.isOverMenuBar ? .green : (model.isReorderingInBar ? .blue : .secondary))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .barwiseLiquidGlassBackground(cornerRadius: 10)
    }
}
