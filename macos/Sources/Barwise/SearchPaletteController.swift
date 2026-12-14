import AppKit
import BarwiseKit
import SwiftUI

@MainActor
private final class SearchPaletteViewModel: ObservableObject {
    @Published var query: String = ""
    @Published var matches: [SearchMatch] = []
    @Published var selectedIndex: Int = 0
    @Published var errorMessage: String?

    var onQueryChanged: ((String) -> Void)?
    var onSelectIndex: ((Int) -> Void)?
    var onInvokeSelected: (() -> Void)?
    var onMoveSection: ((MenuBarSection) -> Void)?
    var itemLookup: ((String) -> BarwiseBarItem?)?
}

/// Standalone compact Liquid Glass Quick Keyboard Search palette (`2.5` / `D1`).
///
/// Uses `BarwiseFloatingPanel` with `allowsKeyWindow = true` + `.nonactivatingPanel` so the user
/// can type immediately without switching Spaces or stealing activation from the foreground app.
@MainActor
final class SearchPaletteController: NSObject, NSWindowDelegate {
    private let coordinator: SearchCoordinator
    private let screens: ScreenGeometryProvider
    private let viewModel = SearchPaletteViewModel()

    private var panel: BarwiseFloatingPanel?
    private var keyMonitor: Any?
    private var wasVisible = false

    init(coordinator: SearchCoordinator, screens: ScreenGeometryProvider) {
        self.coordinator = coordinator
        self.screens = screens
        super.init()

        viewModel.onQueryChanged = { [weak self] text in
            self?.coordinator.updateQuery(text)
        }
        viewModel.onSelectIndex = { [weak self] idx in
            self?.coordinator.selectIndex(idx)
        }
        viewModel.onInvokeSelected = { [weak self] in
            self?.invokeHighlightedItem()
        }
        viewModel.onMoveSection = { [weak self] section in
            _ = self?.coordinator.moveSelected(to: section)
        }
        viewModel.itemLookup = { [weak self] id in
            self?.coordinator.item(forMatchID: id)
        }
    }

    func syncPalette() {
        if viewModel.query != coordinator.query {
            viewModel.query = coordinator.query
        }
        viewModel.matches = coordinator.matches
        viewModel.selectedIndex = coordinator.selectedIndex
        viewModel.errorMessage = coordinator.lastErrorMessage

        guard coordinator.isVisible else {
            wasVisible = false
            hidePanel()
            return
        }

        let activePanel = ensurePanel()
        let isOpeningNow = !wasVisible
        wasVisible = true

        let display = screens.activeDisplayGeometry()
        let width = 500.0
        let visibleRows = min(max(coordinator.matches.count, 1), 8)
        let height = 104.0 + Double(visibleRows) * 44.0

        let topLeftRect = BarwiseRect(
            x: display.screenBounds.x + (display.screenBounds.width - width) * 0.5,
            y: display.screenBounds.y + display.menuBarHeight + 72.0,
            width: width,
            height: height
        )
        let targetCocoaFrame = ScreenGeometryProvider.topLeftToCocoa(topLeftRect)

        if isOpeningNow {
            activePanel.setFrame(targetCocoaFrame, display: true)
            activePanel.makeKeyAndOrderFront(nil)
            installKeyMonitorIfNeeded()
        } else if abs(activePanel.frame.height - targetCocoaFrame.height) > 1.0 {
            // M-021: Resize asynchronously outside SwiftUI's TextField update pass and never
            // re-call makeKeyAndOrderFront on every keystroke.
            DispatchQueue.main.async { [weak activePanel] in
                activePanel?.setFrame(targetCocoaFrame, display: true)
            }
        }
    }

    func closePalette() {
        coordinator.dismiss()
        hidePanel()
    }

    func windowDidResignKey(_ notification: Notification) {
        if coordinator.isVisible {
            coordinator.dismiss()
        }
    }

    private func hidePanel() {
        removeKeyMonitor()
        panel?.orderOut(nil)
    }

    private func invokeHighlightedItem() {
        let anchorPoint: BarwisePoint
        if let panelFrame = panel?.frame {
            let tl = ScreenGeometryProvider.cocoaToTopLeft(panelFrame)
            anchorPoint = BarwisePoint(
                x: tl.x + 28,
                y: tl.y + 62 + Double(min(coordinator.selectedIndex, 7)) * 44 + 22
            )
        } else {
            anchorPoint = screens.currentMouseLocation()
        }
        _ = coordinator.invokeSelected(at: anchorPoint)
    }

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.coordinator.isVisible else { return event }

            // Decision 6: ⌘1 Visible, ⌘2 Hidden, ⌘3 Always Hidden
            if event.modifierFlags.contains(.command) {
                switch event.charactersIgnoringModifiers {
                case "1":
                    _ = self.coordinator.moveSelected(to: .visible)
                    return nil
                case "2":
                    _ = self.coordinator.moveSelected(to: .hidden)
                    return nil
                case "3":
                    _ = self.coordinator.moveSelected(to: .alwaysHidden)
                    return nil
                default:
                    break
                }
            }

            switch event.keyCode {
            case 125: // Down Arrow
                self.coordinator.moveSelectionDown()
                return nil
            case 126: // Up Arrow
                self.coordinator.moveSelectionUp()
                return nil
            case 36, 76: // Return / Enter
                self.invokeHighlightedItem()
                return nil
            case 53: // Escape
                self.coordinator.dismiss()
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func ensurePanel() -> BarwiseFloatingPanel {
        if let existing = panel { return existing }
        let created = BarwiseFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 340),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.allowsKeyWindow = true
        created.level = .popUpMenu
        created.isFloatingPanel = true
        created.hidesOnDeactivate = false
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        // M-019: Never combine .canJoinAllSpaces with .moveToActiveSpace (mutually exclusive in AppKit -> NSInvalidArgumentException).
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.delegate = self

        let hosting = NSHostingController(rootView: SearchPaletteView(model: viewModel))
        hosting.sizingOptions = []
        created.contentViewController = hosting
        panel = created
        return created
    }
}

private struct SearchPaletteView: View {
    @ObservedObject var model: SearchPaletteViewModel
    @FocusState private var isSearchFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)

                TextField("Search menu bar items...", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($isSearchFieldFocused)
                    .onChange(of: model.query) { _, newValue in
                        model.onQueryChanged?(newValue)
                    }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            if model.matches.isEmpty {
                VStack(spacing: 4) {
                    Text("No matching menu bar items")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.vertical, 8)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(model.matches.enumerated()), id: \.element.id) { index, match in
                                SearchPaletteRowView(
                                    match: match,
                                    item: model.itemLookup?(match.id),
                                    isSelected: index == model.selectedIndex
                                )
                                .id(match.id)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    model.onSelectIndex?(index)
                                    model.onInvokeSelected?()
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .onChange(of: model.selectedIndex) { _, newIdx in
                        if model.matches.indices.contains(newIdx) {
                            proxy.scrollTo(model.matches[newIdx].id, anchor: .center)
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 12) {
                Text("↩ Open")
                Text("⌘1 Visible")
                Text("⌘2 Hidden")
                Text("⌘3 Always Hidden")
                Spacer()
                Text("Esc Close")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .barwiseLiquidGlassBackground(cornerRadius: 16)
        .onAppear {
            isSearchFieldFocused = true
        }
    }
}

private struct SearchPaletteRowView: View {
    let match: SearchMatch
    let item: BarwiseBarItem?
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let item {
                Image(nsImage: AppMetadataResolver.icon(forItem: item, size: 22))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
            } else {
                Image(systemName: "app.dashed")
                    .frame(width: 22, height: 22)
            }

            VStack(alignment: .leading, spacing: 1) {
                highlightedTitle(match.title, indices: Set(match.titleMatchIndices))
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text(match.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            sectionBadge(match.section)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(height: 42)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.clear)
        )
    }

    private func highlightedTitle(_ title: String, indices: Set<UInt32>) -> Text {
        guard !indices.isEmpty else {
            return Text(title)
        }
        var combined = Text("")
        for (idx, char) in title.enumerated() {
            let segment = Text(String(char))
            if indices.contains(UInt32(idx)) {
                combined = combined + segment.bold().foregroundColor(.accentColor)
            } else {
                combined = combined + segment
            }
        }
        return combined
    }

    private func sectionBadge(_ section: MenuBarSection) -> some View {
        let (label, color): (String, Color) = {
            switch section {
            case .visible: return ("Visible", .green)
            case .hidden: return ("Hidden", .blue)
            case .alwaysHidden: return ("Always Hidden", .purple)
            }
        }()

        return Text(label)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}
