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
    @Published var entries: [BarwiseBarEntry] = []
    @Published var barConfig: BarwiseBarConfig = CoreBridge().defaultBarwiseBarConfig()
    @Published var resolvedSpacing: ResolvedBarwiseBarSpacing = BarwiseBarLayoutMetrics.defaultResolvedSpacing(
        for: CoreBridge().defaultBarwiseBarConfig()
    )
    @Published var includeAlwaysHidden: Bool = false
    @Published var inBarDropIndex: Int?
    @Published var draggingItemID: String?
    @Published var needsHorizontalScroll: Bool = false
    @Published var resolvedTheme: ResolvedBarwiseBarStyle?
    @Published var capturedVisualsRevision: UInt64 = 0

    weak var imageCapture: MenuBarImageCaptureService?

    var onInvokeItem: ((BarwiseBarItem, BarwisePoint, Bool) -> Void)?
    var onMoveSection: ((BarwiseBarItem, MenuBarSection) -> Void)?
    var onToggleFrontmost: ((BarwiseBarItem) -> Void)?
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
    private let imageCapture: MenuBarImageCaptureService
    private let viewModel = SecondaryBarViewModel()

    private var panel: BarwiseFloatingPanel?
    private var mirroredMenuActions: [MirroredMenuActionTarget] = []

    init(
        coordinator: SecondaryBarCoordinator,
        invocation: ItemInvocationCoordinator,
        visibility: VisibilityCoordinator,
        dragDrop: DragDropCoordinator,
        imageCapture: MenuBarImageCaptureService
    ) {
        self.coordinator = coordinator
        self.invocation = invocation
        self.visibility = visibility
        self.dragDrop = dragDrop
        self.imageCapture = imageCapture
        super.init()
        self.viewModel.imageCapture = imageCapture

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
        if viewModel.entries != coordinator.entries {
            viewModel.entries = coordinator.entries
        }
        if viewModel.barConfig != coordinator.barConfig {
            viewModel.barConfig = coordinator.barConfig
        }
        let nextResolvedSpacing = coordinator.resolvedSpacing
        if viewModel.resolvedSpacing != nextResolvedSpacing {
            viewModel.resolvedSpacing = nextResolvedSpacing
        }
        let nextIncludeAlways = visibility.engineState.includeAlwaysHidden
        if viewModel.includeAlwaysHidden != nextIncludeAlways {
            viewModel.includeAlwaysHidden = nextIncludeAlways
        }
        let nextCaptureRev = imageCapture.revision
        if viewModel.capturedVisualsRevision != nextCaptureRev {
            viewModel.capturedVisualsRevision = nextCaptureRev
        }

        guard coordinator.isPanelVisible, let targetRect = coordinator.panelFrame else {
            if panel?.isVisible == true {
                panel?.orderOut(nil)
            }
            return
        }

        let cocoaFrame = ScreenGeometryProvider.topLeftToCocoa(targetRect)
        let cfg = coordinator.barConfig
        let neededW = BarwiseBarLayoutMetrics.requiredContentWidth(
            entries: coordinator.entries,
            config: cfg,
            resolvedSpacing: nextResolvedSpacing,
            itemContentWidthProvider: coordinator.itemContentWidthProvider
        )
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

        // Anchor cleanly beneath the floating Barwise Bar panel so the menu never overlaps tiles.
        let effectiveAnchor: BarwisePoint
        if let barFrame = currentTopLeftFrame {
            effectiveAnchor = BarwisePoint(
                x: anchorPoint.x,
                y: max(anchorPoint.y, barFrame.y + barFrame.height + 4.0)
            )
        } else {
            effectiveAnchor = anchorPoint
        }

        coordinator.setMirroredMenuOpen(true)
        defer { coordinator.setMirroredMenuOpen(false) }
        let cocoaPoint = ScreenGeometryProvider.topLeftToCocoa(effectiveAnchor)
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

            let menuItem = NSMenuItem(
                title: entry.title,
                action: nil,
                keyEquivalent: entry.keyEquivalent ?? ""
            )
            if let maskRaw = entry.keyEquivalentModifierMask, !(entry.keyEquivalent ?? "").isEmpty {
                menuItem.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: maskRaw)
            }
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
        let resolvedSpacing = model.resolvedSpacing
        let _ = model.capturedVisualsRevision
        let useCustomForeground = model.resolvedTheme.map { !$0.useNativeLiquidGlass } ?? false
        let barIsDarkSurface: Bool = {
            if useCustomForeground, let resolved = model.resolvedTheme {
                // Dark background uses high-luminance foreground text; light background uses dark text.
                let fg = resolved.resolvedForegroundColor
                let fgLum = 0.2126 * fg.r + 0.7152 * fg.g + 0.0722 * fg.b
                return fgLum >= 0.5
            }
            return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }()
        let foregroundColor: Color = {
            if useCustomForeground, let resolved = model.resolvedTheme {
                return resolved.resolvedForegroundColor.swiftUIColor
            }
            return .primary
        }()
        let templateIconTint: Color = {
            if useCustomForeground, let resolved = model.resolvedTheme {
                let fg = resolved.resolvedForegroundColor
                return Color(.sRGB, red: fg.r, green: fg.g, blue: fg.b, opacity: 1.0)
            }
            return .primary
        }()
        let iconOpacity: Double = {
            if useCustomForeground, let resolved = model.resolvedTheme {
                return resolved.style.iconOpacity
            }
            return 1.0
        }()

        HStack(alignment: .center, spacing: 0) {
            if model.entries.isEmpty {
                Text(model.includeAlwaysHidden ? "No hidden or always-hidden items" : "No hidden items")
                    .font(.caption)
                    .foregroundStyle(useCustomForeground ? foregroundColor.opacity(0.78) : Color.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
            } else if model.needsHorizontalScroll {
                ScrollView(.horizontal, showsIndicators: false) {
                    tileRow(
                        cfg: cfg,
                        resolvedSpacing: resolvedSpacing,
                        barIsDarkSurface: barIsDarkSurface,
                        foregroundColor: foregroundColor,
                        templateIconTint: templateIconTint,
                        iconOpacity: iconOpacity,
                        useCustomForeground: useCustomForeground
                    )
                }
            } else {
                tileRow(
                    cfg: cfg,
                    resolvedSpacing: resolvedSpacing,
                    barIsDarkSurface: barIsDarkSurface,
                    foregroundColor: foregroundColor,
                    templateIconTint: templateIconTint,
                    iconOpacity: iconOpacity,
                    useCustomForeground: useCustomForeground
                )
            }
        }
        .padding(.horizontal, CGFloat(cfg.horizontalPaddingPt))
        .padding(.vertical, CGFloat(cfg.verticalPaddingPt))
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

    private func tileRow(
        cfg: BarwiseBarConfig,
        resolvedSpacing: ResolvedBarwiseBarSpacing,
        barIsDarkSurface: Bool,
        foregroundColor: Color,
        templateIconTint: Color,
        iconOpacity: Double,
        useCustomForeground: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: 0) {
            ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                if model.inBarDropIndex == index {
                    inBarInsertionIndicator(height: max(22, CGFloat(cfg.iconSizePt) + 6))
                }
                switch entry {
                case .item(let item):
                    let capturedVisual = model.imageCapture?.cachedVisual(for: item)
                    let capturedDisplayWidth = capturedVisual?.displaySize(forIconSizePt: cfg.iconSizePt).width
                    let itemTileWidth = CGFloat(
                        BarwiseBarLayoutMetrics.tileWidth(
                            for: item,
                            config: cfg,
                            resolvedSpacing: resolvedSpacing,
                            capturedContentWidthPt: capturedDisplayWidth
                        )
                    )
                    let itemHoverWidth = CGFloat(
                        BarwiseBarLayoutMetrics.hoverHighlightWidth(
                            for: item,
                            config: cfg,
                            resolvedSpacing: resolvedSpacing,
                            capturedContentWidthPt: capturedDisplayWidth
                        )
                    )
                    BarwiseTileView(
                        item: item,
                        capturedVisual: capturedVisual,
                        barIsDarkSurface: barIsDarkSurface,
                        iconSize: CGFloat(cfg.iconSizePt),
                        tileWidth: itemTileWidth,
                        hoverHighlightWidth: itemHoverWidth,
                        showLabel: cfg.showLabels,
                        foregroundColor: foregroundColor,
                        templateIconTint: templateIconTint,
                        iconOpacity: iconOpacity,
                        useCustomForeground: useCustomForeground,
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
                case .separator(let separator):
                    BarwiseSeparatorTileView(
                        separator: separator,
                        iconSize: CGFloat(cfg.iconSizePt),
                        foregroundColor: foregroundColor
                    )
                }
            }
            if model.inBarDropIndex == model.entries.count {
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
    let capturedVisual: CapturedMenuBarItemVisual?
    let barIsDarkSurface: Bool
    let iconSize: CGFloat
    let tileWidth: CGFloat
    let hoverHighlightWidth: CGFloat
    let showLabel: Bool
    let foregroundColor: Color
    let templateIconTint: Color
    let iconOpacity: Double
    let useCustomForeground: Bool
    let isBeingDragged: Bool
    let onInvoke: (Bool) -> Void
    let onMoveSection: (MenuBarSection) -> Void
    let onToggleFrontmost: () -> Void
    let onDragBegin: (BarwisePoint) -> Void
    let onDragMove: (BarwisePoint) -> Void
    let onDragEnd: (BarwisePoint) -> Void

    @State private var isHovered = false
    @State private var isDragging = false

    private var tooltipText: String {
        var base = item.fullDisplayName
        if let help = item.helpText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !help.isEmpty,
           help.lowercased() != base.lowercased()
        {
            base += "\n\(help)"
        }
        if item.section == .alwaysHidden {
            base += " (Always Hidden)"
        }
        return base
    }

    var body: some View {
        VStack(spacing: 2) {
            ZStack(alignment: .bottomTrailing) {
                tilePrimaryGraphic
                    .opacity(iconOpacity)

                if capturedVisual == nil, item.liveText == nil, let badge = item.multiItemBadge {
                    Text(badge)
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(foregroundColor)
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
                    .foregroundStyle(foregroundColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(width: tileWidth)
        .padding(.vertical, 4)
        .background {
            if isHovered {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(foregroundColor.opacity(0.14))
                    .frame(width: hoverHighlightWidth)
            }
        }
        .opacity(isBeingDragged ? 0.35 : (item.section == .alwaysHidden ? 0.72 : 1.0))
        .contentShape(Rectangle())
        .help(tooltipText)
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

    @ViewBuilder
    private var tilePrimaryGraphic: some View {
        if let captured = capturedVisual {
            let scaled = captured.displaySize(forIconSizePt: UInt32(iconSize.rounded()))
            let targetHeight = CGFloat(scaled.height)
            let targetWidth = CGFloat(scaled.width)
            // Adapt monochrome glyphs ONLY when the crop has a genuinely transparent background
            // AND its luminance clashes with the Barwise Bar surface tone. Never apply `.template`
            // to opaque-background crops (which would render as a solid monochrome box).
            let shouldRetintMonochrome = captured.hasTransparentBackground
                && captured.isMonochrome
                && (captured.isMostlyLight != barIsDarkSurface)

            if shouldRetintMonochrome {
                Image(nsImage: captured.image)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(templateIconTint)
                    .frame(width: targetWidth, height: targetHeight)
                    .id(captured.capturedAt)
            } else {
                Image(nsImage: captured.image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: targetWidth, height: targetHeight)
                    .id(captured.capturedAt)
            }
        } else {
            let iconImage = AppMetadataResolver.icon(forItem: item, size: iconSize)
            let isTemplateIcon = (item.sfSymbolName != nil) || iconImage.isTemplate
            let iconView = Group {
                if isTemplateIcon && useCustomForeground {
                    Image(nsImage: iconImage)
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .foregroundStyle(templateIconTint)
                } else {
                    Image(nsImage: iconImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                }
            }
            .frame(width: iconSize, height: iconSize)

            if let liveText = item.liveText, !liveText.isEmpty {
                HStack(spacing: 4) {
                    iconView
                    Text(liveText)
                        .font(.system(size: max(10, min(12, iconSize * 0.55)), weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(foregroundColor)
                        .lineLimit(1)
                }
            } else {
                iconView
            }
        }
    }
}

/// Strictly passive visual separator inside the floating Barwise Bar (zero click, hover, or menu).
private struct BarwiseSeparatorTileView: View {
    let separator: MenuBarSeparator
    let iconSize: CGFloat
    let foregroundColor: Color

    var body: some View {
        let opacity = Double(separator.opacityPercent) / 100.0
        let coreWidth = CGFloat(BarwiseCoreBindings.separatorCoreWidthPt(separator: separator))
        let leading = CGFloat(separator.leadingSpacePt)
        let trailing = CGFloat(separator.trailingSpacePt)
        let totalWidth = CGFloat(BarwiseCoreBindings.separatorTotalWidthPt(separator: separator))
        let height = max(16, iconSize)

        HStack(spacing: 0) {
            if leading > 0 {
                Color.clear.frame(width: leading)
            }
            ZStack {
                switch separator.style {
                case .hairline:
                    Capsule()
                        .fill(foregroundColor.opacity(opacity))
                        .frame(width: 1.5, height: max(12, iconSize * 0.68))
                case .dot:
                    Circle()
                        .fill(foregroundColor.opacity(opacity))
                        .frame(width: 4.5, height: 4.5)
                case .blankSpacer:
                    Color.clear
                case .slash:
                    SeparatorSlashShape()
                        .stroke(
                            foregroundColor.opacity(opacity),
                            style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
                        )
                        .frame(width: min(6.0, max(3.5, coreWidth * 0.58)), height: max(12, iconSize * 0.62))
                }
            }
            .frame(width: coreWidth, height: height)
            if trailing > 0 {
                Color.clear.frame(width: trailing)
            }
        }
        .frame(width: totalWidth, height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SeparatorSlashShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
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
