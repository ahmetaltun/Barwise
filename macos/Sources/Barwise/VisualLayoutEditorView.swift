import AppKit
import BarwiseKit
import SwiftUI

/// Unified 3-Zone Visual Drag-and-Drop Layout Editor (`4.2` / `A2`):
/// - Stacked horizontal trays for `Visible`, `Hidden` (Barwise Bar), and `Always Hidden` (`⌥`-click).
/// - Drag chips between trays to assign sections; drag chips left/right inside `Visible` to reorder
///   real macOS 27 `TrailingItemPreferredPositions` slots via Rust's midpoint solver.
/// - Expandable Fine-Tune Individual Slots drawer for multi-icon apps (e.g. Stats, FakeItems).
/// - Organization Rules & Per-Display Reveal Modes covering all connected displays (`A4`).
struct VisualLayoutEditorView: View {
    @ObservedObject var model: BarwiseSettingsModel

    @State private var searchQuery: String = ""
    @State private var filterKind: LayoutBoardFilterKind = .all
    @State private var showFineTuneSlots: Bool = false
    @State private var targetedSection: MenuBarSection?
    @State private var targetedReorderChipID: String?
    @State private var targetedFineTuneSlotKey: String?
    @State private var confirmResetLayout: Bool = false

    private var isFiltered: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || filterKind != .all
    }

    private var board: LayoutBoardSnapshot {
        LayoutBoardModel.build(
            discoveredApps: model.discoveredApps,
            systemControls: model.systemControls,
            preferredPositions: model.preferredPositions,
            config: model.currentLayoutConfig,
            core: model.coreBridge,
            searchQuery: searchQuery,
            filterKind: filterKind,
            appDisplayNameProvider: { AppMetadataResolver.displayName(forAppID: $0) }
        )
    }

    var body: some View {
        let currentBoard = board

        VStack(spacing: 0) {
            topToolbar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !model.hasControlCenterGrant {
                        PermissionInlineGate(
                            title: "App Visibility File Access Needed",
                            detail: "Grant access to group.com.apple.controlcenter.plist so Barwise can discover and hide third-party menu bar apps.",
                            buttonTitle: "Grant Access…",
                            action: { model.grantSpecificPlist(.controlCenter) }
                        )
                    }

                    if !model.hasMenuBarLayoutGrant {
                        PermissionInlineGate(
                            title: "Menu Bar Order File Access Needed for Reordering",
                            detail: "Grant access to com.apple.MenuBar.plist to reorder visible icons without moving your cursor or fine-tune multi-icon apps.",
                            buttonTitle: "Grant Access…",
                            action: { model.grantSpecificPlist(.menuBarLayout) }
                        )
                    }

                    if isFiltered && currentBoard.visible.isEmpty && currentBoard.hidden.isEmpty && currentBoard.alwaysHidden.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("No Matching Menu Bar Items")
                                .font(.headline)
                            Text("No apps, system controls, or separators match the current search or category filter.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Clear Search & Filter") {
                                searchQuery = ""
                                filterKind = .all
                            }
                            .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        if isFiltered {
                            HStack(spacing: 8) {
                                Image(systemName: "line.3.horizontal.decrease.circle")
                                    .foregroundStyle(.blue)
                                Text("Filter active — you can move items between sections, or clear the filter to drag-reorder top menu bar positions safely.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Clear Filter") {
                                    searchQuery = ""
                                    filterKind = .all
                                }
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }

                        sectionTray(
                            title: "Visible Menu Bar",
                            subtitle: isFiltered
                                ? "Shown on the top menu bar. Drag chips into Hidden / Always Hidden below, or use ⋯ on any chip."
                                : "Shown on the top menu bar. Drag chips left/right to reorder, drag into Hidden / Always Hidden, or click ⋯ on any chip.",
                            symbol: "menubar.rectangle",
                            accent: .blue,
                            section: .visible,
                            items: currentBoard.visible,
                            allowHorizontalReorder: !isFiltered && model.hasMenuBarLayoutGrant,
                            showRightEdgeAnchor: !isFiltered,
                            board: currentBoard
                        )

                        sectionTray(
                            title: "Hidden (Barwise Bar)",
                            subtitle: "Tucked away from the top bar and revealed on click, hover, or hotkey. Drag chips left/right to arrange Barwise Bar order.",
                            symbol: "rectangle.dock",
                            accent: .purple,
                            section: .hidden,
                            items: currentBoard.hidden,
                            allowHorizontalReorder: !isFiltered,
                            showRightEdgeAnchor: false,
                            board: currentBoard
                        )

                        sectionTray(
                            title: "Always Hidden",
                            subtitle: "Stays hidden from both the top bar and default Barwise Bar. Revealed via ⌥-click or Quick Search.",
                            symbol: "eye.slash",
                            accent: .orange,
                            section: .alwaysHidden,
                            items: currentBoard.alwaysHidden,
                            allowHorizontalReorder: false,
                            showRightEdgeAnchor: false,
                            board: currentBoard
                        )
                    }

                    visualSeparatorsCard

                    fineTuneSlotsCard(slots: currentBoard.fineTuneSlots)

                    organizationAndDisplaysCard
                }
                .padding(16)
            }
        }
        .alert("Reset Layout Rules to Defaults?", isPresented: $confirmResetLayout) {
            Button("Cancel", role: .cancel) {}
            Button("Reset Layout", role: .destructive) {
                model.resetLayoutRulesToDefault()
            }
        } message: {
            Text("All Barwise-hidden menu bar apps and system controls will be restored to Visible, and New App Default will reset to Visible. Your separators, hotkeys, display reveal modes, and themes will be preserved.")
        }
    }

    // MARK: - Top Search & Filter Toolbar

    private var topToolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Filter apps, bundle IDs, or system controls...", text: $searchQuery)
                    .textFieldStyle(.plain)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Picker("", selection: $filterKind) {
                ForEach(LayoutBoardFilterKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)

            Button("Reset Layout…") {
                confirmResetLayout = true
            }
            .font(.caption)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Horizontal Section Tray

    private func sectionTray(
        title: String,
        subtitle: String,
        symbol: String,
        accent: Color,
        section: MenuBarSection,
        items: [LayoutBoardItem],
        allowHorizontalReorder: Bool,
        showRightEdgeAnchor: Bool,
        board: LayoutBoardSnapshot
    ) -> some View {
        let isZoneTargeted = (targetedSection == section)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .foregroundStyle(accent)
                Text(title)
                    .font(.headline)
                Text("\(items.count)")
                    .font(.caption.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(accent.opacity(0.15), in: Capsule())
                    .foregroundStyle(accent)
                Spacer()
                if section == .visible {
                    Text("Left ←  Menu Bar Order  → Right (Clock)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    addSeparatorQuickMenu(location: .topMenuBar)
                } else if section == .hidden {
                    Text("Left ←  Barwise Bar Order  → Right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    addSeparatorQuickMenu(location: .barwiseBar)
                }
            }

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)

            if items.isEmpty && !showRightEdgeAnchor {
                HStack {
                    Spacer()
                    Text("Drag any item here to move it to \(title)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 18)
                    Spacer()
                }
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 145, maximum: 220), spacing: 8)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(items) { item in
                        itemChip(
                            item: item,
                            allowHorizontalReorder: allowHorizontalReorder,
                            board: board
                        )
                        .id(item.id)
                    }

                    if showRightEdgeAnchor {
                        anchoredClockChip
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isZoneTargeted ? accent.opacity(0.12) : Color.secondary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isZoneTargeted ? accent : Color.secondary.opacity(0.18),
                    style: StrokeStyle(lineWidth: isZoneTargeted ? 1.8 : 0.75, dash: isZoneTargeted ? [5, 3] : [])
                )
        )
        .dropDestination(for: String.self) { droppedIDs, _ in
            guard let draggedID = droppedIDs.first,
                  let draggedItem = board.item(forID: draggedID)
            else {
                return false
            }
            if let sep = draggedItem.separator {
                let targetLocation: SeparatorLocation
                switch section {
                case .visible:
                    targetLocation = .topMenuBar
                case .hidden:
                    targetLocation = .barwiseBar
                case .alwaysHidden:
                    model.postToast(
                        key: "layout.drop.rejected",
                        severity: .info,
                        title: "Separators belong on the Top Bar or Barwise Bar",
                        detail: "Passive visual separators cannot be placed in Always Hidden. Remove a separator if you no longer need it."
                    )
                    return false
                }
                if sep.location != targetLocation {
                    var updated = sep
                    updated.location = targetLocation
                    model.updateSeparator(updated)
                    return true
                }
                return false
            }
            if draggedItem.isProtected && section != .visible {
                model.postToast(
                    key: "layout.drop.rejected",
                    severity: .info,
                    title: "\(draggedItem.displayName) must stay Visible",
                    detail: "Protected macOS and Barwise anchor items stay on the top menu bar so you can never lock yourself out of hidden items."
                )
                return false
            }
            if draggedItem.section != section {
                model.setSection(section, for: draggedItem.target)
                return true
            }
            return false
        } isTargeted: { hovering in
            targetedSection = hovering ? section : (targetedSection == section ? nil : targetedSection)
        }
    }

    private func addSeparatorQuickMenu(location: SeparatorLocation) -> some View {
        Menu {
            Button("Hairline (|)") { model.addSeparator(location: location, style: .hairline) }
            Button("Dot (•)") { model.addSeparator(location: location, style: .dot) }
            Button("Blank Spacer (18 pt)") { model.addSeparator(location: location, style: .blankSpacer) }
            Button("Slash (/)") { model.addSeparator(location: location, style: .slash) }
        } label: {
            Label("Add Separator", systemImage: "plus")
                .font(.caption2.weight(.medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!model.canAddMoreSeparators)
        .help(
            model.canAddMoreSeparators
                ? "Add a passive visual separator to this bar"
                : "Maximum of 12 visual separators reached"
        )
    }

    private func itemChip(
        item: LayoutBoardItem,
        allowHorizontalReorder: Bool,
        board: LayoutBoardSnapshot
    ) -> some View {
        let isDropHighlight = (allowHorizontalReorder && targetedReorderChipID == item.id)

        let chipContent = HStack(spacing: 7) {
            if let sep = item.separator {
                separatorGlyphPreview(sep)
                    .frame(width: 18, height: 18)
            } else {
                let nsImage = AppMetadataResolver.icon(
                    bundleID: item.bundleID,
                    sfSymbolName: item.sfSymbolName,
                    accessibilityDescription: item.displayName,
                    size: 18
                )
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 18, height: 18)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(item.displayName)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    if let sep = item.separator {
                        Text(model.coreBridge.separatorShortBadge(sep.id))
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 0.5)
                            .background(Color.secondary.opacity(0.16), in: Capsule())
                    } else if item.isProtected {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                    }
                }
                if let sep = item.separator {
                    let total = model.coreBridge.separatorTotalWidthPt(sep)
                    let styleLabel = LayoutBoardModel.separatorStyleTitle(sep.style)
                    Text(
                        sep.style == .blankSpacer
                            ? "\(styleLabel) · \(total) pt"
                            : "\(styleLabel) · L \(sep.leadingSpacePt) / R \(sep.trailingSpacePt) pt"
                    )
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                } else if item.slotCount > 1 || item.isShowWhileFrontmost {
                    HStack(spacing: 4) {
                        if item.slotCount > 1 {
                            Button {
                                showFineTuneSlots = true
                            } label: {
                                Text("\(item.slotCount) icons")
                                    .font(.system(size: 9, weight: .semibold))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 0.5)
                                    .background(Color.secondary.opacity(0.16), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("macOS 27 shows or hides all \(item.slotCount) icons of \(item.displayName) together. Click to fine-tune individual icon order below.")
                        }
                        if item.isShowWhileFrontmost {
                            Text("Frontmost")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.blue)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 0.5)
                                .background(Color.blue.opacity(0.14), in: Capsule())
                                .help("Temporarily reveals on the top menu bar while \(item.displayName) is the active frontmost app.")
                        }
                    }
                }
            }

            Spacer(minLength: 0)

            // Visible trailing menu so section moves, Show While Frontmost, and separator edits
            // are discoverable via click & keyboard (not hidden exclusively behind right-click).
            Menu {
                chipActionMenuContent(for: item)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Item actions")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isDropHighlight
                        ? Color.accentColor.opacity(0.18)
                        : (item.isSeparator ? Color.secondary.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isDropHighlight ? Color.accentColor : Color.secondary.opacity(0.22),
                    style: StrokeStyle(
                        lineWidth: isDropHighlight ? 1.5 : 0.75,
                        dash: item.isSeparator && !isDropHighlight ? [4, 2] : []
                    )
                )
        )
        .help("\(item.displayName) (\(item.subtitle))")
        .contextMenu {
            chipActionMenuContent(for: item)
        }

        return Group {
            if allowHorizontalReorder {
                chipContent
                    .draggable(item.id)
                    .dropDestination(for: String.self) { droppedIDs, _ in
                        guard let draggedID = droppedIDs.first,
                              let draggedItem = board.item(forID: draggedID)
                        else {
                            return false
                        }

                        if item.section == .visible {
                            if let draggedSep = draggedItem.separator {
                                if draggedSep.location != .topMenuBar {
                                    var updated = draggedSep
                                    updated.location = .topMenuBar
                                    model.updateSeparator(updated)
                                    return true
                                }
                            } else if draggedItem.section != .visible {
                                model.setSection(.visible, for: draggedItem.target)
                                return true
                            }
                            let steps = LayoutBoardModel.planVisibleChipReorder(
                                draggedID: draggedID,
                                ontoDestinationID: item.id,
                                visibleItems: board.visible,
                                allPreferredPositions: model.preferredPositions
                            )
                            guard !steps.isEmpty else { return false }
                            model.applySlotReorderSteps(steps)
                            return true
                        }

                        if item.section == .hidden {
                            if let draggedSep = draggedItem.separator {
                                if draggedSep.location != .barwiseBar {
                                    var updated = draggedSep
                                    updated.location = .barwiseBar
                                    model.updateSeparator(updated)
                                    return true
                                }
                            } else if draggedItem.section != .hidden {
                                if draggedItem.isProtected {
                                    model.postToast(
                                        key: "layout.drop.rejected",
                                        severity: .info,
                                        title: "\(draggedItem.displayName) must stay Visible",
                                        detail: "Protected anchor items stay on the top menu bar."
                                    )
                                    return false
                                }
                                model.setSection(.hidden, for: draggedItem.target)
                                return true
                            }
                            guard let nextOrder = LayoutBoardModel.planHiddenBarChipReorder(
                                draggedID: draggedID,
                                ontoDestinationID: item.id,
                                hiddenItems: board.hidden,
                                existingBarwiseBarOrder: model.barwiseBarOrder
                            ) else {
                                return false
                            }
                            model.updateBarwiseBarOrder(nextOrder)
                            return true
                        }

                        return false
                    } isTargeted: { hovering in
                        targetedReorderChipID = hovering ? item.id : (targetedReorderChipID == item.id ? nil : targetedReorderChipID)
                    }
            } else {
                chipContent
                    .draggable(item.id)
            }
        }
    }

    @ViewBuilder
    private func chipActionMenuContent(for item: LayoutBoardItem) -> some View {
        if let sep = item.separator {
            Menu("Style") {
                ForEach([SeparatorStyle.hairline, .dot, .blankSpacer, .slash], id: \.self) { style in
                    Button(LayoutBoardModel.separatorStyleTitle(style)) {
                        model.updateSeparator(Self.applyingStyle(style, to: sep, core: model.coreBridge))
                    }
                }
            }
            if sep.location == .topMenuBar {
                Button("Move to Barwise Bar") {
                    var updated = sep
                    updated.location = .barwiseBar
                    model.updateSeparator(updated)
                }
            } else {
                Button("Move to Top Menu Bar") {
                    var updated = sep
                    updated.location = .topMenuBar
                    model.updateSeparator(updated)
                }
            }
            Divider()
            Button("Remove Separator", role: .destructive) {
                model.removeSeparator(id: sep.id)
            }
        } else {
            if !item.isProtected {
                Button("Move to Visible") { model.setSection(.visible, for: item.target) }
                    .disabled(item.section == .visible)
                Button("Move to Hidden (Barwise Bar)") { model.setSection(.hidden, for: item.target) }
                    .disabled(item.section == .hidden)
                Button("Move to Always Hidden") { model.setSection(.alwaysHidden, for: item.target) }
                    .disabled(item.section == .alwaysHidden)
            } else {
                Text("Protected — always stays visible")
            }

            if !item.isSystemControl && !item.isProtected {
                Divider()
                Toggle(
                    "Show While Frontmost",
                    isOn: Binding(
                        get: { item.isShowWhileFrontmost },
                        set: { model.setShowWhileFrontmost($0, for: item.target) }
                    )
                )
            }
        }
    }

    private var anchoredClockChip: some View {
        HStack(spacing: 6) {
            Image(systemName: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Clock")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Image(systemName: "lock.fill")
                .font(.system(size: 8))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.18), style: StrokeStyle(lineWidth: 0.75, dash: [3, 2]))
        )
        .help("macOS Clock is anchored to the right edge of the menu bar and cannot be hidden or moved.")
    }

    // MARK: - Passive Visual Separators Management Card

    private var visualSeparatorsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease")
                    .foregroundStyle(.secondary)
                Text("Passive Visual Separators")
                    .font(.headline)
                Text("\(model.separators.count)/12")
                    .font(.caption.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    model.addSeparator(location: .topMenuBar, style: .hairline)
                } label: {
                    Label("Add to Top Bar", systemImage: "plus")
                }
                .font(.caption)
                .disabled(!model.canAddMoreSeparators)

                Button {
                    model.addSeparator(location: .barwiseBar, style: .hairline)
                } label: {
                    Label("Add to Barwise Bar", systemImage: "plus")
                }
                .font(.caption)
                .disabled(!model.canAddMoreSeparators)
            }

            Text("Separators are strictly passive visual dividers—clicking them does nothing. Drag them inside the trays above or ⌘-drag Top Bar separators directly on the menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if model.separators.isEmpty {
                HStack {
                    Spacer()
                    Text("No visual separators yet. Add a Hairline, Dot, Blank Spacer, or Slash to group your icons.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 10)
                    Spacer()
                }
            } else {
                VStack(spacing: 8) {
                    ForEach(model.separators, id: \.id) { sep in
                        SeparatorEditorRowView(
                            separator: sep,
                            core: model.coreBridge,
                            onUpdate: { model.updateSeparator($0) },
                            onRemove: { model.removeSeparator(id: sep.id) }
                        )
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    static func applyingStyle(
        _ newStyle: SeparatorStyle,
        to separator: MenuBarSeparator,
        core: CoreBridge
    ) -> MenuBarSeparator {
        var updated = separator
        updated.style = newStyle
        let defaultSide = core.defaultSeparatorSideSpacePt()
        let minSide = core.minSeparatorSideSpacePt()
        if newStyle == .blankSpacer && separator.style != .blankSpacer {
            updated.widthPt = core.defaultSeparatorWidthPt(for: .blankSpacer)
            updated.leadingSpacePt = 0
            updated.trailingSpacePt = 0
        } else if newStyle != .blankSpacer {
            updated.widthPt = core.defaultSeparatorWidthPt(for: newStyle)
            if updated.leadingSpacePt < minSide {
                updated.leadingSpacePt = defaultSide
            }
            if updated.trailingSpacePt < minSide {
                updated.trailingSpacePt = defaultSide
            }
        }
        return updated
    }

    @ViewBuilder
    private func separatorGlyphPreview(_ sep: MenuBarSeparator) -> some View {
        SeparatorGlyphPreviewView(separator: sep)
    }

    // MARK: - Expandable Fine-Tune Individual Slots Drawer

    private func fineTuneSlotsCard(slots: [PositionEntry]) -> some View {
        DisclosureGroup(isExpanded: $showFineTuneSlots) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Multi-icon apps (such as Stats or FakeItems) expose individual status slots in macOS 27. Drag any slot row or use the arrow buttons to fine-tune its exact horizontal order left of Clock.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)

                if slots.isEmpty {
                    Text("No menu bar positions discovered yet. Grant access to com.apple.MenuBar.plist and click Refresh.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 4) {
                        ForEach(Array(slots.enumerated()), id: \.element.key) { index, slot in
                            let isClock = (slot.key == "module:Clock")
                            let label = LayoutBoardModel.humanSlotLabel(
                                for: slot.key,
                                separators: model.separators,
                                appDisplayNameProvider: { AppMetadataResolver.displayName(forAppID: $0) }
                            )
                            let highlighted = (targetedFineTuneSlotKey == slot.key)

                            HStack(spacing: 10) {
                                Image(systemName: isClock ? "lock.fill" : "line.3.horizontal")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 14)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(label)
                                        .font(.caption.weight(.medium))
                                    Text(String(format: "%@  •  %.1f pt from right", slot.key, slot.position))
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                Spacer()

                                Button("← Left") {
                                    model.nudgeFineTuneSlotLeft(slotKey: slot.key, in: slots)
                                }
                                .font(.caption2)
                                .disabled(isClock || index == 0)

                                Button("Right →") {
                                    model.nudgeFineTuneSlotRight(slotKey: slot.key, in: slots)
                                }
                                .font(.caption2)
                                .disabled(isClock || index + 1 >= slots.count || slots[index + 1].key == "module:Clock")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(highlighted ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                            )
                            .id(slot.key)
                            .draggable(slot.key)
                            .dropDestination(for: String.self) { droppedKeys, _ in
                                guard let draggedKey = droppedKeys.first,
                                      let step = LayoutBoardModel.planFineTuneSlotReorder(
                                          draggedKey: draggedKey,
                                          ontoDestinationKey: slot.key,
                                          fineTuneSlots: slots
                                      )
                                else {
                                    return false
                                }
                                model.applySlotReorderSteps([step])
                                return true
                            } isTargeted: { hovering in
                                targetedFineTuneSlotKey = hovering ? slot.key : (targetedFineTuneSlotKey == slot.key ? nil : targetedFineTuneSlotKey)
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(.secondary)
                Text("Fine-Tune Individual Menu Bar Slots (\(slots.count))")
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Organization Rules & Per-Display Reveal Mode (A4 / A6)

    private var organizationAndDisplaysCard: some View {
        let defaultModeLabel = model.defaultRevealMode == .inlineExpand ? "Inline Expand" : "Barwise Bar"

        return VStack(alignment: .leading, spacing: 12) {
            Text("Organization Rules & Per-Display Reveal Mode")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("New Menu Bar Apps Default To")
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { model.newAppDefault },
                            set: { model.setNewAppDefault($0) }
                        )
                    ) {
                        Text("Visible").tag(NewAppDefault.visible)
                        Text("Hidden (Auto-Tuck)").tag(NewAppDefault.hidden)
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }

                if model.newAppDefault == .hidden {
                    Text("Auto-Tuck is ON: newly installed or first-seen menu bar apps will tuck directly into the Barwise Bar until you move them to Visible.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Default Reveal Mode")
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { model.defaultRevealMode },
                            set: { model.setDefaultRevealMode($0) }
                        )
                    ) {
                        Text("Barwise Bar").tag(RevealMode.barwiseBar)
                        Text("Inline Expand").tag(RevealMode.inlineExpand)
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }

                Text("Barwise Bar opens a floating strip below the menu bar (ideal for notched MacBooks). Inline Expand temporarily reveals hidden items on the top bar (ideal for wide external monitors).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Divider()

            Text("Connected Displays")
                .font(.subheadline.weight(.semibold))

            ForEach(model.connectedDisplays) { display in
                let explicitOverride = model.explicitRevealModeOverride(forDisplayID: display.displayID)

                HStack(spacing: 10) {
                    Image(systemName: display.hasNotch ? "laptopcomputer" : "display")
                        .foregroundStyle(.secondary)
                        .frame(width: 18)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(display.localizedName)
                                .font(.subheadline.weight(.medium))
                            if display.isMain {
                                Text("Main")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                            }
                            if display.hasNotch {
                                Text("Notch")
                                    .font(.caption2)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.15), in: Capsule())
                            }
                            if explicitOverride != nil {
                                Text("Custom")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.purple)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.purple.opacity(0.14), in: Capsule())
                            }
                        }
                        Text("\(display.widthPt) × \(display.heightPt) pt")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help("Display ID: \(display.displayID)")
                    }

                    Spacer()

                    Picker(
                        "",
                        selection: Binding<RevealMode?>(
                            get: { explicitOverride },
                            set: { next in
                                if let next {
                                    model.setRevealMode(next, forDisplayID: display.displayID)
                                } else {
                                    model.clearDisplayRevealMode(displayID: display.displayID)
                                }
                            }
                        )
                    ) {
                        Text("Use Default (\(defaultModeLabel))").tag(RevealMode?.none)
                        Divider()
                        Text("Barwise Bar").tag(RevealMode?.some(.barwiseBar))
                        Text("Inline Expand").tag(RevealMode?.some(.inlineExpand))
                    }
                    .labelsHidden()
                    .frame(width: 195)
                }
                .padding(.vertical, 2)
            }

            let offlineOverrides = model.offlineDisplayOverrides
            if !offlineOverrides.isEmpty {
                Divider()
                HStack {
                    Text("Saved Overrides for Disconnected Displays")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                ForEach(offlineOverrides, id: \.displayId) { setting in
                    HStack {
                        Text(setting.displayId)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Text("(\(setting.mode == .inlineExpand ? "Inline Expand" : "Barwise Bar"))")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Button("Clear") {
                            model.clearDisplayRevealMode(displayID: setting.displayId)
                        }
                        .font(.caption)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Passive Visual Separator Editor Row & Preview

private struct SeparatorEditorRowView: View {
    let separator: MenuBarSeparator
    let core: CoreBridge
    let onUpdate: (MenuBarSeparator) -> Void
    let onRemove: () -> Void

    @State private var draftName: String
    @State private var isExpanded: Bool = false
    @State private var draftLeading: Double
    @State private var draftTrailing: Double
    @State private var draftOpacity: Double
    @State private var isDraggingSlider: Bool = false
    @FocusState private var isNameFocused: Bool

    init(
        separator: MenuBarSeparator,
        core: CoreBridge,
        onUpdate: @escaping (MenuBarSeparator) -> Void,
        onRemove: @escaping () -> Void
    ) {
        self.separator = separator
        self.core = core
        self.onUpdate = onUpdate
        self.onRemove = onRemove
        _draftName = State(initialValue: separator.name)
        _draftLeading = State(initialValue: Double(separator.leadingSpacePt))
        _draftTrailing = State(initialValue: Double(separator.trailingSpacePt))
        _draftOpacity = State(initialValue: Double(separator.opacityPercent))
    }

    var body: some View {
        let badge = core.separatorShortBadge(separator.id)
        let totalWidth = core.separatorTotalWidthPt(separator)
        let minSide = core.minSeparatorSideSpacePt()
        let defaultSide = core.defaultSeparatorSideSpacePt()
        let isCustomSideSpace = separator.style != .blankSpacer
            && (separator.leadingSpacePt != defaultSide || separator.trailingSpacePt != defaultSide)

        VStack(alignment: .leading, spacing: 8) {
            // Compact summary row (click chevron to expand detailed style/spacing/opacity sliders)
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 18)
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "Collapse separator controls" : "Customize style, spacing, and opacity")

                SeparatorGlyphPreviewView(separator: separator)
                    .frame(width: 24, height: 20)
                    .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                Text(badge)
                    .font(.caption2.bold().monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                    .help("Separator ID: \(separator.id)")

                TextField("Separator \(badge)", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .focused($isNameFocused)
                    .onSubmit { commitDraftName() }
                    .onChange(of: isNameFocused) { _, focused in
                        if !focused { commitDraftName() }
                    }
                    .onChange(of: separator.name) { _, newValue in
                        if !isNameFocused && draftName != newValue {
                            draftName = newValue
                        }
                    }
                    .frame(minWidth: 100, maxWidth: 170)

                Text("\(LayoutBoardModel.separatorStyleTitle(separator.style)) · \(totalWidth) pt")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Picker(
                    "",
                    selection: Binding(
                        get: { separator.location },
                        set: { newLocation in
                            var updated = separator
                            updated.location = newLocation
                            onUpdate(updated)
                        }
                    )
                ) {
                    Text("Top Bar").tag(SeparatorLocation.topMenuBar)
                    Text("Barwise Bar").tag(SeparatorLocation.barwiseBar)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 158)

                Button(role: .destructive) {
                    onRemove()
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Remove separator")
            }

            if isExpanded {
                Divider()

                HStack(spacing: 10) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { separator.style },
                            set: { newStyle in
                                onUpdate(VisualLayoutEditorView.applyingStyle(newStyle, to: separator, core: core))
                            }
                        )
                    ) {
                        Text("Hairline (|)").tag(SeparatorStyle.hairline)
                        Text("Dot (•)").tag(SeparatorStyle.dot)
                        Text("Blank Spacer").tag(SeparatorStyle.blankSpacer)
                        Text("Slash (/)").tag(SeparatorStyle.slash)
                    }
                    .labelsHidden()
                    .frame(width: 130)

                    Spacer()

                    if separator.style == .blankSpacer {
                        HStack(spacing: 3) {
                            ForEach(
                                [(label: "S", pt: UInt32(10)), (label: "M", pt: UInt32(18)), (label: "L", pt: UInt32(28))],
                                id: \.pt
                            ) { preset in
                                Button(preset.label) {
                                    var updated = separator
                                    updated.widthPt = preset.pt
                                    updated.leadingSpacePt = 0
                                    updated.trailingSpacePt = 0
                                    onUpdate(updated)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .tint(separator.widthPt == preset.pt ? .accentColor : .secondary)
                            }
                        }

                        Stepper(
                            value: Binding(
                                get: { Int(separator.widthPt) },
                                set: { newVal in
                                    var updated = separator
                                    updated.widthPt = UInt32(min(max(4, newVal), 64))
                                    updated.leadingSpacePt = 0
                                    updated.trailingSpacePt = 0
                                    onUpdate(updated)
                                }
                            ),
                            in: 4...64,
                            step: 2
                        ) {
                            Text("\(separator.widthPt) pt")
                                .font(.caption.monospacedDigit())
                                .frame(width: 38, alignment: .trailing)
                        }
                        .controlSize(.small)
                    } else {
                        if isCustomSideSpace {
                            Button("Reset \(defaultSide)/\(defaultSide)") {
                                var updated = separator
                                updated.leadingSpacePt = defaultSide
                                updated.trailingSpacePt = defaultSide
                                draftLeading = Double(defaultSide)
                                draftTrailing = Double(defaultSide)
                                onUpdate(updated)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .help("Reset Left and Right spacing to the default \(defaultSide) pt")
                        }

                        Text("Total \(totalWidth) pt")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                }
                .padding(.leading, 22)

                if separator.style != .blankSpacer {
                    HStack(spacing: 14) {
                        HStack(spacing: 6) {
                            Text("Left")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .leading)
                            Slider(
                                value: $draftLeading,
                                in: Double(minSide)...32,
                                step: 1,
                                onEditingChanged: { editing in
                                    isDraggingSlider = editing
                                    if !editing {
                                        var updated = separator
                                        updated.leadingSpacePt = UInt32(min(max(Int(minSide), Int(draftLeading.rounded())), 32))
                                        onUpdate(updated)
                                    }
                                }
                            )
                            Text("\(Int(draftLeading.rounded())) pt")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 32, alignment: .trailing)
                        }

                        HStack(spacing: 6) {
                            Text("Right")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .leading)
                            Slider(
                                value: $draftTrailing,
                                in: Double(minSide)...32,
                                step: 1,
                                onEditingChanged: { editing in
                                    isDraggingSlider = editing
                                    if !editing {
                                        var updated = separator
                                        updated.trailingSpacePt = UInt32(min(max(Int(minSide), Int(draftTrailing.rounded())), 32))
                                        onUpdate(updated)
                                    }
                                }
                            )
                            Text("\(Int(draftTrailing.rounded())) pt")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 32, alignment: .trailing)
                        }
                    }
                    .padding(.leading, 22)

                    HStack(spacing: 8) {
                        Text("Opacity")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .leading)
                        Slider(
                            value: $draftOpacity,
                            in: 10...100,
                            step: 5,
                            onEditingChanged: { editing in
                                isDraggingSlider = editing
                                if !editing {
                                    var updated = separator
                                    updated.opacityPercent = UInt32(min(max(10, Int(draftOpacity.rounded())), 100))
                                    onUpdate(updated)
                                }
                            }
                        )
                        Text("\(Int(draftOpacity.rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                    .padding(.leading, 22)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 0.75)
        )
        .onChange(of: separator) { _, next in
            if !isDraggingSlider {
                draftLeading = Double(max(minSide, next.leadingSpacePt))
                draftTrailing = Double(max(minSide, next.trailingSpacePt))
                draftOpacity = Double(next.opacityPercent)
            }
        }
    }

    private func commitDraftName() {
        let trimmed = String(draftName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        if draftName != trimmed {
            draftName = trimmed
        }
        guard trimmed != separator.name else { return }
        var updated = separator
        updated.name = trimmed
        onUpdate(updated)
    }
}

private struct SeparatorGlyphPreviewView: View {
    let separator: MenuBarSeparator

    var body: some View {
        let opacity = Double(separator.opacityPercent) / 100.0
        switch separator.style {
        case .hairline:
            Capsule()
                .fill(Color.primary.opacity(max(0.3, opacity)))
                .frame(width: 1.75, height: 12)
        case .dot:
            Circle()
                .fill(Color.primary.opacity(max(0.3, opacity)))
                .frame(width: 4.5, height: 4.5)
        case .blankSpacer:
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
        case .slash:
            Text("/")
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Color.primary.opacity(max(0.3, opacity)))
        }
    }
}
