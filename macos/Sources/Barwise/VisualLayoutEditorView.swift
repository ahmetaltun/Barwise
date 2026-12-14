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
    @State private var targetedVisibleChipID: String?
    @State private var targetedFineTuneSlotKey: String?
    @State private var confirmResetLayout: Bool = false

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
                    sectionTray(
                        title: "Visible Menu Bar",
                        subtitle: "Shown on the top menu bar. Drag chips left/right to reorder, or drag into Hidden / Always Hidden below.",
                        symbol: "menubar.rectangle",
                        accent: .blue,
                        section: .visible,
                        items: currentBoard.visible,
                        allowHorizontalReorder: true,
                        showRightEdgeAnchor: true,
                        board: currentBoard
                    )

                    sectionTray(
                        title: "Hidden (Barwise Bar)",
                        subtitle: "Tucked away from the top bar and revealed on click, hover, or hotkey.",
                        symbol: "rectangle.dock",
                        accent: .purple,
                        section: .hidden,
                        items: currentBoard.hidden,
                        allowHorizontalReorder: false,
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
            Text("All Barwise-hidden menu bar apps and system controls will be restored to Visible, and New App Default will reset to Visible. Your hotkeys, display reveal modes, and themes will be preserved.")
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
            .frame(width: 175)

            Button {
                model.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh discovered apps and menu bar positions")

            Button("Reset Layout...") {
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
            if draggedItem.isProtected && section != .visible {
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

    private func itemChip(
        item: LayoutBoardItem,
        allowHorizontalReorder: Bool,
        board: LayoutBoardSnapshot
    ) -> some View {
        let isDropHighlight = (allowHorizontalReorder && targetedVisibleChipID == item.id)
        let nsImage = AppMetadataResolver.icon(
            bundleID: item.bundleID,
            sfSymbolName: item.sfSymbolName,
            accessibilityDescription: item.displayName,
            size: 18
        )

        let chipContent = HStack(spacing: 7) {
            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(item.displayName)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    if item.isProtected {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                    }
                }
                if item.slotCount > 1 || item.isShowWhileFrontmost {
                    HStack(spacing: 4) {
                        if item.slotCount > 1 {
                            Text("\(item.slotCount) icons")
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 0.5)
                                .background(Color.secondary.opacity(0.16), in: Capsule())
                        }
                        if item.isShowWhileFrontmost {
                            Text("Frontmost")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.blue)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 0.5)
                                .background(Color.blue.opacity(0.14), in: Capsule())
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isDropHighlight ? Color.accentColor.opacity(0.18) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isDropHighlight ? Color.accentColor : Color.secondary.opacity(0.22),
                    lineWidth: isDropHighlight ? 1.5 : 0.75
                )
        )
        .help("\(item.displayName) (\(item.subtitle))")
        .contextMenu {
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
                        // Dropped from another section onto a Visible chip -> move to Visible first.
                        if draggedItem.section != .visible {
                            model.setSection(.visible, for: draggedItem.target)
                            return true
                        }
                        // Dropped from Visible onto another Visible chip -> reorder slots cleanly.
                        let steps = LayoutBoardModel.planVisibleChipReorder(
                            draggedID: draggedID,
                            ontoDestinationID: item.id,
                            visibleItems: board.visible,
                            allPreferredPositions: model.preferredPositions
                        )
                        guard !steps.isEmpty else { return false }
                        model.applySlotReorderSteps(steps)
                        return true
                    } isTargeted: { hovering in
                        targetedVisibleChipID = hovering ? item.id : (targetedVisibleChipID == item.id ? nil : targetedVisibleChipID)
                    }
            } else {
                chipContent
                    .draggable(item.id)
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
        VStack(alignment: .leading, spacing: 12) {
            Text("Organization Rules & Displays")
                .font(.headline)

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
                .frame(width: 180)
            }

            HStack {
                Text("Default Reveal Mode for Other Displays")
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
                .frame(width: 180)
            }

            Divider()

            Text("Connected Displays")
                .font(.subheadline.weight(.semibold))

            ForEach(model.connectedDisplays) { display in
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
                        }
                        Text("\(display.widthPt) × \(display.heightPt) pt • \(display.displayID)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Picker(
                        "",
                        selection: Binding(
                            get: { model.revealMode(forDisplayID: display.displayID) },
                            set: { model.setRevealMode($0, forDisplayID: display.displayID) }
                        )
                    ) {
                        Text("Barwise Bar").tag(RevealMode.barwiseBar)
                        Text("Inline Expand").tag(RevealMode.inlineExpand)
                    }
                    .frame(width: 155)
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
