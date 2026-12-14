import AppKit
import BarwiseKit
import SwiftUI

/// Borderless, non-activating `NSPanel` subclass overriding `constrainFrameRect(_:to:)` (`M-012`)
/// so Barwise floating panels can sit cleanly at exact display coordinates without stealing focus.
final class BarwiseFloatingPanel: NSPanel {
    var allowsKeyWindow: Bool = false

    override var canBecomeKey: Bool { allowsKeyWindow }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Observable view model bridging `SecondaryBarCoordinator` to `BarwiseBarView`.
@MainActor
final class SecondaryBarViewModel: ObservableObject {
    @Published var items: [BarwiseBarItem] = []
    @Published var barConfig: BarwiseBarConfig = BarwiseBarConfig(
        position: .underIcon,
        iconSizePt: 22,
        itemSpacingPt: 8,
        showLabels: false,
        autoHide: .outsideClickOrEscape,
        autoHideDelayMs: 400,
        hoverAnchorToReveal: false,
        hoverDelayMs: 200
    )
    @Published var includeAlwaysHidden: Bool = false
    @Published var inBarDropIndex: Int?
    @Published var draggingItemID: String?
    @Published var needsHorizontalScroll: Bool = false
    @Published var resolvedTheme: ResolvedBarwiseBarStyle?

    var onInvokeItem: ((BarwiseBarItem, BarwisePoint, Bool) -> Void)?
    var onMoveSection: ((BarwiseBarItem, MenuBarSection) -> Void)?
    var onToggleFrontmost: ((BarwiseBarItem) -> Void)?
    var onOpenBarwiseMenu: ((NSView?) -> Void)?
    var onPointerHoverChanged: ((Bool) -> Void)?
    var onDragOutBegin: ((BarwiseBarItem, BarwisePoint) -> Void)?
    var onDragOutMove: ((BarwisePoint) -> Void)?
    var onDragOutEnd: ((BarwisePoint) -> Void)?
}

/// Hosts the non-activating Liquid Glass Barwise Bar floating `NSPanel` (`2.1`) and
/// presents zero-flicker mirrored `NSMenu`s beneath clicked tiles (`2.2`).
@MainActor
final class SecondaryBarPanelController: NSObject, NSMenuDelegate {
    private let coordinator: SecondaryBarCoordinator
    private let invocation: ItemInvocationCoordinator
    private let visibility: VisibilityCoordinator
    private let dragDrop: DragDropCoordinator
    private let viewModel = SecondaryBarViewModel()

    private var panel: BarwiseFloatingPanel?
    private var mirroredMenuActions: [MirroredMenuActionTarget] = []

    /// Callback to pop up the Barwise management `NSMenu` from the subtle fallback `⋯` button (Decision 1).
    var onOpenManagementMenu: ((NSView?) -> Void)?

    init(
        coordinator: SecondaryBarCoordinator,
        invocation: ItemInvocationCoordinator,
        visibility: VisibilityCoordinator,
        dragDrop: DragDropCoordinator
    ) {
        self.coordinator = coordinator
        self.invocation = invocation
        self.visibility = visibility
        self.dragDrop = dragDrop
        super.init()

        viewModel.onInvokeItem = { [weak self] item, anchorPoint, forceTransient in
            self?.invocation.invoke(
                item: item,
                at: anchorPoint,
                forceTransientReveal: forceTransient
            )
        }
        viewModel.onMoveSection = { [weak self] item, section in
            try? self?.visibility.updateSection(target: item.target, section: section)
        }
        viewModel.onToggleFrontmost = { [weak self] item in
            try? self?.visibility.updateShowWhileFrontmost(
                target: item.target,
                enabled: !item.isShowWhileFrontmost
            )
        }
        viewModel.onOpenBarwiseMenu = { [weak self] sourceView in
            self?.onOpenManagementMenu?(sourceView)
        }
        viewModel.onPointerHoverChanged = { [weak self] hovering in
            if hovering {
                self?.coordinator.handlePointerEnteredPanel()
            } else {
                self?.coordinator.handlePointerExitedPanel()
            }
        }
        viewModel.onDragOutBegin = { [weak self] item, point in
            self?.dragDrop.beginDragOut(item: item, at: point)
        }
        viewModel.onDragOutMove = { [weak self] point in
            self?.dragDrop.updateDragOut(to: point)
        }
        viewModel.onDragOutEnd = { [weak self] point in
            _ = self?.dragDrop.finishDragOut(at: point)
        }
    }

    var isPanelVisible: Bool {
        panel?.isVisible ?? false
    }

    var currentTopLeftFrame: BarwiseRect? {
        guard let panel, panel.isVisible else { return nil }
        return ScreenGeometryProvider.cocoaToTopLeft(panel.frame)
    }

    func syncDragFeedback() {
        if let session = dragDrop.dragOutSession {
            viewModel.draggingItemID = session.item.id
            viewModel.inBarDropIndex = session.inBarTargetIndex
        } else {
            viewModel.draggingItemID = nil
            viewModel.inBarDropIndex = nil
        }
    }

    func containsTopLeftPoint(_ point: BarwisePoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        let topLeftRect = ScreenGeometryProvider.cocoaToTopLeft(panel.frame)
        return point.x >= topLeftRect.x
            && point.x <= topLeftRect.x + topLeftRect.width
            && point.y >= topLeftRect.y
            && point.y <= topLeftRect.y + topLeftRect.height
    }

    func syncPanel() {
        if viewModel.items != coordinator.items {
            viewModel.items = coordinator.items
        }
        if viewModel.barConfig != coordinator.barConfig {
            viewModel.barConfig = coordinator.barConfig
        }
        let nextIncludeAlways = visibility.engineState.includeAlwaysHidden
        if viewModel.includeAlwaysHidden != nextIncludeAlways {
            viewModel.includeAlwaysHidden = nextIncludeAlways
        }

        guard coordinator.isPanelVisible, let targetRect = coordinator.panelFrame else {
            if panel?.isVisible == true {
                panel?.orderOut(nil)
            }
            return
        }

        let cocoaFrame = ScreenGeometryProvider.topLeftToCocoa(targetRect)
        let cfg = coordinator.barConfig
        let tileW = cfg.showLabels ? max(70.0, Double(cfg.iconSizePt) + 46.0) : max(42.0, Double(cfg.iconSizePt) + 20.0)
        let neededW = Double(coordinator.items.count) * tileW
            + Double(max(0, coordinator.items.count - 1)) * Double(cfg.itemSpacingPt)
            + 70.0
        let nextScroll = neededW > targetRect.width + 2.0
        if viewModel.needsHorizontalScroll != nextScroll {
            viewModel.needsHorizontalScroll = nextScroll
        }

        let activePanel = ensurePanel()
        activePanel.setFrame(cocoaFrame, display: true)
        activePanel.orderFrontRegardless()
    }

    func closePanel() {
        panel?.orderOut(nil)
    }

    func applyResolvedTheme(_ resolved: ResolvedBarwiseBarStyle) {
        viewModel.resolvedTheme = resolved
    }

    /// Presents a native `NSMenu` mirrored from `AXMenu` right underneath `anchorPoint` (`2.2` / `B5`).
    func presentMirroredMenu(
        for item: BarwiseBarItem,
        entries: [MirroredMenuEntry],
        at anchorPoint: BarwisePoint
    ) {
        mirroredMenuActions.removeAll()
        let menu = NSMenu(title: item.fullDisplayName)
        menu.delegate = self
        menu.autoenablesItems = false
        populateMenu(menu, from: entries, item: item)

        coordinator.setMirroredMenuOpen(true)
        let cocoaPoint = ScreenGeometryProvider.topLeftToCocoa(anchorPoint)
        menu.popUp(positioning: nil, at: cocoaPoint, in: nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        coordinator.setMirroredMenuOpen(false)
    }

    private func populateMenu(
        _ menu: NSMenu,
        from entries: [MirroredMenuEntry],
        item: BarwiseBarItem
    ) {
        for entry in entries {
            if entry.isSeparator {
                menu.addItem(.separator())
                continue
            }

            let menuItem = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
            menuItem.isEnabled = entry.isEnabled
            if let mark = entry.markChar, !mark.isEmpty {
                menuItem.state = (mark == "-") ? .mixed : .on
            }

            if !entry.children.isEmpty {
                let submenu = NSMenu(title: entry.title)
                submenu.autoenablesItems = false
                populateMenu(submenu, from: entry.children, item: item)
                menuItem.submenu = submenu
            } else if entry.isEnabled {
                let target = MirroredMenuActionTarget { [weak self] in
                    _ = self?.invocation.selectMirroredMenuItem(item: item, axPath: entry.axPath)
                }
                mirroredMenuActions.append(target)
                menuItem.target = target
                menuItem.action = #selector(MirroredMenuActionTarget.trigger(_:))
            }

            menu.addItem(menuItem)
        }
    }

    private func ensurePanel() -> BarwiseFloatingPanel {
        if let existing = panel {
            return existing
        }

        let created = BarwiseFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 46),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.allowsKeyWindow = false
        created.level = .popUpMenu
        created.isFloatingPanel = true
        created.hidesOnDeactivate = false
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let hosting = NSHostingController(rootView: BarwiseBarView(model: viewModel))
        // M-010: Always clear sizingOptions before attaching so borderless panels never collapse.
        hosting.sizingOptions = []
        created.contentViewController = hosting
        panel = created
        return created
    }
}

@MainActor
private final class MirroredMenuActionTarget: NSObject {
    private let actionBlock: () -> Void

    init(actionBlock: @escaping () -> Void) {
        self.actionBlock = actionBlock
    }

    @objc func trigger(_ sender: Any?) {
        actionBlock()
    }
}

// MARK: - SwiftUI Barwise Bar View

private struct BarwiseBarView: View {
    @ObservedObject var model: SecondaryBarViewModel

    var body: some View {
        let cfg = model.barConfig
        let spacing = CGFloat(cfg.itemSpacingPt)
        let tileWidth: CGFloat = cfg.showLabels ? max(70, CGFloat(cfg.iconSizePt) + 46) : max(42, CGFloat(cfg.iconSizePt) + 20)

        HStack(alignment: .center, spacing: 10) {
            if model.items.isEmpty {
                Text(model.includeAlwaysHidden ? "No hidden or always-hidden items" : "No hidden items")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
            } else if model.needsHorizontalScroll {
                ScrollView(.horizontal, showsIndicators: false) {
                    tileRow(cfg: cfg, spacing: spacing, tileWidth: tileWidth)
                }
            } else {
                tileRow(cfg: cfg, spacing: spacing, tileWidth: tileWidth)
            }

            Divider()
                .frame(height: max(18, CGFloat(cfg.iconSizePt)))

            // Decision 1: Subtle fallback management menu button inside Barwise Bar
            Button {
                model.onOpenBarwiseMenu?(NSApp.keyWindow?.contentView)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: max(14, CGFloat(cfg.iconSizePt) * 0.72), weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Barwise Menu")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if let resolved = model.resolvedTheme, !resolved.useNativeLiquidGlass {
                MenuBarPillSurface(
                    fill: resolved.style.fill,
                    shape: .rounded,
                    cornerRadius: CGFloat(resolved.style.cornerRadiusPt),
                    borderWidth: CGFloat(resolved.style.borderWidthPt),
                    borderColor: resolved.style.borderColor.swiftUIColor,
                    shadowRadius: 0,
                    shadowOpacity: 0
                )
            } else {
                barwiseNativeGlassBackdrop
            }
        }
        .onHover { hovering in
            model.onPointerHoverChanged?(hovering)
        }
    }

    @ViewBuilder
    private var barwiseNativeGlassBackdrop: some View {
        Color.clear
            .barwiseLiquidGlassBackground(cornerRadius: 14)
    }

    private func tileRow(cfg: BarwiseBarConfig, spacing: CGFloat, tileWidth: CGFloat) -> some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                if model.inBarDropIndex == index {
                    inBarInsertionIndicator(height: max(22, CGFloat(cfg.iconSizePt) + 6))
                }
                BarwiseTileView(
                    item: item,
                    iconSize: CGFloat(cfg.iconSizePt),
                    tileWidth: tileWidth,
                    showLabel: cfg.showLabels,
                    isBeingDragged: model.draggingItemID == item.id,
                    onInvoke: { forceTransient in
                        let loc = ScreenGeometryProvider.cocoaToTopLeft(NSEvent.mouseLocation)
                        model.onInvokeItem?(item, BarwisePoint(x: loc.x, y: loc.y + 14), forceTransient)
                    },
                    onMoveSection: { section in
                        model.onMoveSection?(item, section)
                    },
                    onToggleFrontmost: {
                        model.onToggleFrontmost?(item)
                    },
                    onDragBegin: { pt in model.onDragOutBegin?(item, pt) },
                    onDragMove: { pt in model.onDragOutMove?(pt) },
                    onDragEnd: { pt in model.onDragOutEnd?(pt) }
                )
            }
            if model.inBarDropIndex == model.items.count {
                inBarInsertionIndicator(height: max(22, CGFloat(cfg.iconSizePt) + 6))
            }
        }
        .padding(.vertical, 2)
    }

    private func inBarInsertionIndicator(height: CGFloat) -> some View {
        Capsule()
            .fill(Color.accentColor)
            .frame(width: 3, height: height)
    }
}

private struct BarwiseTileView: View {
    let item: BarwiseBarItem
    let iconSize: CGFloat
    let tileWidth: CGFloat
    let showLabel: Bool
    let isBeingDragged: Bool
    let onInvoke: (Bool) -> Void
    let onMoveSection: (MenuBarSection) -> Void
    let onToggleFrontmost: () -> Void
    let onDragBegin: (BarwisePoint) -> Void
    let onDragMove: (BarwisePoint) -> Void
    let onDragEnd: (BarwisePoint) -> Void

    @State private var isHovered = false
    @State private var isDragging = false

    var body: some View {
        let iconImage = AppMetadataResolver.icon(forItem: item, size: iconSize)

        VStack(spacing: 2) {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: iconImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: iconSize, height: iconSize)

                if let badge = item.multiItemBadge {
                    Text(badge)
                        .font(.system(size: 8, weight: .semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1)
                        .background(.ultraThickMaterial, in: Capsule())
                        .offset(x: 4, y: 2)
                }
            }

            if showLabel {
                Text(item.itemLabel ?? item.title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(width: tileWidth)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isHovered ? Color.primary.opacity(0.12) : Color.clear)
        )
        .opacity(isBeingDragged ? 0.35 : (item.section == .alwaysHidden ? 0.72 : 1.0))
        .contentShape(Rectangle())
        .help(item.fullDisplayName + (item.section == .alwaysHidden ? " (Always Hidden)" : ""))
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            onInvoke(false)
        }
        // Custom pointer tracking for in-bar reorder & drag-out (never NSDraggingSession -> zero Mission Control, L-009)
        .highPriorityGesture(
            DragGesture(minimumDistance: 5)
                .onChanged { _ in
                    let pt = ScreenGeometryProvider.cocoaToTopLeft(NSEvent.mouseLocation)
                    if !isDragging {
                        isDragging = true
                        onDragBegin(pt)
                    } else {
                        onDragMove(pt)
                    }
                }
                .onEnded { _ in
                    if isDragging {
                        isDragging = false
                        let pt = ScreenGeometryProvider.cocoaToTopLeft(NSEvent.mouseLocation)
                        onDragEnd(pt)
                    }
                }
        )
        // Decision 3: Right-click tile context menu
        .contextMenu {
            Button("Open via Transient Reveal") {
                onInvoke(true)
            }
            Divider()
            Button("Move to Visible") {
                onMoveSection(.visible)
            }
            if item.section != .hidden {
                Button("Move to Hidden") {
                    onMoveSection(.hidden)
                }
            }
            if item.section != .alwaysHidden {
                Button("Move to Always Hidden") {
                    onMoveSection(.alwaysHidden)
                }
            }
            if case .app = item.target {
                Divider()
                Button(item.isShowWhileFrontmost ? "Disable Show While Frontmost" : "Enable Show While Frontmost") {
                    onToggleFrontmost()
                }
            }
        }
    }
}

/// Shared Liquid Glass surface modifier (native `.glassEffect` on macOS 26+/27 with clean fallback).
extension View {
    @ViewBuilder
    func barwiseLiquidGlassBackground(cornerRadius: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            self
                .background(Color.clear)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            self
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.18), lineWidth: 0.75)
                )
        }
    }
}
