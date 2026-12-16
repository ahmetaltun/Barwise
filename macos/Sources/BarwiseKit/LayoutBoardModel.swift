import Foundation

/// Filter applied in the Unified 3-Zone Visual Layout Editor (`4.2` / `A2`).
public enum LayoutBoardFilterKind: String, CaseIterable, Identifiable, Sendable {
    case all
    case apps
    case systemControls
    case separators

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .apps: return "Apps"
        case .systemControls: return "System"
        case .separators: return "Separators"
        }
    }
}

/// A single chip displayed in the Unified 3-Zone Visual Layout Board (`Visible` / `Hidden` / `Always Hidden`).
public struct LayoutBoardItem: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var target: VisibilityTarget
    public var displayName: String
    public var subtitle: String
    public var section: MenuBarSection
    public var isProtected: Bool
    public var isShowWhileFrontmost: Bool
    public var isAllowedInSystemPlist: Bool?
    public var bundleID: String?
    public var sfSymbolName: String?
    /// `TrailingItemPreferredPositions` keys owned by this target, sorted left-to-right (descending distance from right edge).
    public var positionKeys: [String]
    /// Representative position (largest distance from right edge = leftmost icon of this target).
    public var sortPosition: Double?
    /// Non-nil when this board chip represents a passive visual separator rather than an app or system control.
    public var separator: MenuBarSeparator?

    public init(
        id: String,
        target: VisibilityTarget,
        displayName: String,
        subtitle: String,
        section: MenuBarSection,
        isProtected: Bool,
        isShowWhileFrontmost: Bool,
        isAllowedInSystemPlist: Bool? = nil,
        bundleID: String? = nil,
        sfSymbolName: String? = nil,
        positionKeys: [String] = [],
        sortPosition: Double? = nil,
        separator: MenuBarSeparator? = nil
    ) {
        self.id = id
        self.target = target
        self.displayName = displayName
        self.subtitle = subtitle
        self.section = section
        self.isProtected = isProtected
        self.isShowWhileFrontmost = isShowWhileFrontmost
        self.isAllowedInSystemPlist = isAllowedInSystemPlist
        self.bundleID = bundleID
        self.sfSymbolName = sfSymbolName
        self.positionKeys = positionKeys
        self.sortPosition = sortPosition
        self.separator = separator
    }

    public var isSeparator: Bool {
        separator != nil
    }

    public var isSystemControl: Bool {
        guard separator == nil else { return false }
        if case .systemControl = target { return true }
        return false
    }

    /// Canonical key matching `LayoutConfig.barwiseBarOrder` entries for Hidden tray ordering.
    public var barwiseOrderCanonicalKey: String {
        if let separator {
            return "sep:\(separator.id)"
        }
        return target.canonicalKey
    }

    /// Number of distinct menu bar slots owned by this target (`>= 1`).
    public var slotCount: Int {
        max(1, positionKeys.count)
    }

    /// True when this chip owns at least one `TrailingItemPreferredPositions` slot that can be reordered.
    public var canReorderOnMenuBar: Bool {
        !positionKeys.isEmpty
    }
}

/// A single `TrailingItemPreferredPositions` slot mutation produced by dragging a chip in the Visible tray.
public struct LayoutSlotReorderStep: Equatable, Sendable {
    public var movedKey: String
    public var rightNeighbor: String?
    public var leftNeighbor: String?

    public init(movedKey: String, rightNeighbor: String?, leftNeighbor: String?) {
        self.movedKey = movedKey
        self.rightNeighbor = rightNeighbor
        self.leftNeighbor = leftNeighbor
    }
}

/// Snapshot of all 3 visual zones + individual orderable slots for the Layout Editor (`A2`).
public struct LayoutBoardSnapshot: Equatable, Sendable {
    public var visible: [LayoutBoardItem]
    public var hidden: [LayoutBoardItem]
    public var alwaysHidden: [LayoutBoardItem]
    /// Individual slots sorted left-to-right (descending `position` from right edge, ending with `module:Clock` on the far right).
    public var fineTuneSlots: [PositionEntry]

    public init(
        visible: [LayoutBoardItem],
        hidden: [LayoutBoardItem],
        alwaysHidden: [LayoutBoardItem],
        fineTuneSlots: [PositionEntry]
    ) {
        self.visible = visible
        self.hidden = hidden
        self.alwaysHidden = alwaysHidden
        self.fineTuneSlots = fineTuneSlots
    }

    public func items(in section: MenuBarSection) -> [LayoutBoardItem] {
        switch section {
        case .visible: return visible
        case .hidden: return hidden
        case .alwaysHidden: return alwaysHidden
        }
    }

    public func item(forID id: String) -> LayoutBoardItem? {
        visible.first(where: { $0.id == id })
            ?? hidden.first(where: { $0.id == id })
            ?? alwaysHidden.first(where: { $0.id == id })
    }
}

/// Pure, host-testable projection & reorder planner for the Unified 3-Zone Visual Layout Editor (`A2`).
public enum LayoutBoardModel {
    /// Builds the 3-zone board from current `VisibilityCoordinator` data plus live `AXExtrasMenuBar`
    /// items and running menu bar slots, applying live search & category filters so no live menu bar
    /// app is ever missing from the Layout Editor.
    public static func build(
        discoveredApps: [TrackedAppEntry],
        systemControls: [SystemControlDescriptor],
        preferredPositions: [PositionEntry],
        config: LayoutConfig,
        core: CoreBridge = CoreBridge(),
        searchQuery: String = "",
        filterKind: LayoutBoardFilterKind = .all,
        axExtraItems: [AXMenuBarItemInfo] = [],
        runningAppBundleIDs: Set<String> = [],
        appDisplayNameProvider: (String) -> String = { BarwiseItemCatalog.defaultDisplayName(forBundleID: $0) }
    ) -> LayoutBoardSnapshot {
        // Left-to-right visual order: larger distance from right edge appears further LEFT; Clock (0.0) is rightmost.
        let sortedSlots = preferredPositions.sorted { lhs, rhs in
            if lhs.position != rhs.position {
                return lhs.position > rhs.position
            }
            return lhs.key < rhs.key
        }

        var items: [LayoutBoardItem] = []

        if filterKind == .all || filterKind == .apps {
            var seenAppIDs = Set<String>()
            var coveredHelperIDs = Set<String>()
            for entry in discoveredApps {
                guard let appID = entry.key.canonicalID
                        ?? entry.location?.canonicalID
                        ?? entry.menuItemLocations.first?.canonicalID,
                      seenAppIDs.insert(appID).inserted
                else {
                    continue
                }
                coveredHelperIDs.insert(appID)
                for loc in entry.menuItemLocations {
                    if let helperID = loc.canonicalID {
                        coveredHelperIDs.insert(helperID)
                    }
                }
                let target = VisibilityTarget.app(id: appID)
                let protected = core.isProtectedAppID(appID)
                let section = effectiveSection(for: target, protected: protected, config: config)
                let frontmost = config.rules.first(where: { $0.target == target })?.showWhileFrontmost ?? false
                let displayName = appDisplayNameProvider(appID)
                let matchedSlots = matchingSlots(forAppEntry: entry, appID: appID, displayName: displayName, in: sortedSlots)

                items.append(
                    LayoutBoardItem(
                        id: canonicalBoardID(for: target),
                        target: target,
                        displayName: displayName,
                        subtitle: appID,
                        section: section,
                        isProtected: protected,
                        isShowWhileFrontmost: frontmost,
                        isAllowedInSystemPlist: entry.isAllowed,
                        bundleID: appID,
                        sfSymbolName: nil,
                        positionKeys: matchedSlots.map(\.key),
                        sortPosition: matchedSlots.first?.position
                    )
                )
            }

            // Merge any live third-party apps currently visible in AXExtrasMenuBar that haven't been
            // flushed into group.com.apple.controlcenter.plist's trackedApplications yet.
            let systemOwnedBundles: Set<String> = [
                "com.apple.controlcenter",
                "com.apple.MenuBarAgent",
                "com.apple.Spotlight",
                "com.apple.campo",
                "com.apple.TextInputMenuAgent",
                "com.apple.systemuiserver",
                "com.apple.accessibility.AXVisualSupportAgent",
                "com.barwise.app",
            ]
            for ax in axExtraItems {
                let appID = ax.bundleID
                guard !appID.isEmpty,
                      !systemOwnedBundles.contains(appID),
                      !coveredHelperIDs.contains(appID),
                      !core.isProtectedAppID(appID),
                      seenAppIDs.insert(appID).inserted
                else {
                    continue
                }
                coveredHelperIDs.insert(appID)
                let target = VisibilityTarget.app(id: appID)
                let section = effectiveSection(for: target, protected: false, config: config)
                let frontmost = config.rules.first(where: { $0.target == target })?.showWhileFrontmost ?? false
                let displayName = appDisplayNameProvider(appID)
                let matchedSlots = matchingSlots(forBundleID: appID, displayName: displayName, in: sortedSlots)
                items.append(
                    LayoutBoardItem(
                        id: canonicalBoardID(for: target),
                        target: target,
                        displayName: displayName,
                        subtitle: appID,
                        section: section,
                        isProtected: false,
                        isShowWhileFrontmost: frontmost,
                        isAllowedInSystemPlist: true,
                        bundleID: appID,
                        sfSymbolName: nil,
                        positionKeys: matchedSlots.map(\.key),
                        sortPosition: matchedSlots.first?.position
                    )
                )
            }

            // Merge currently running third-party apps present in TrailingItemPreferredPositions
            // (e.g., hidden macOS 27.2+ SDK apps or freshly launched apps missing from trackedApplications).
            if !runningAppBundleIDs.isEmpty {
                for slot in sortedSlots {
                    guard slot.key.hasPrefix("status:"),
                          !slot.key.contains("::barwise-sep-"),
                          let appID = VisibilityCoordinator.extractBundleID(fromPositionKey: slot.key),
                          runningAppBundleIDs.contains(appID),
                          !systemOwnedBundles.contains(appID),
                          !coveredHelperIDs.contains(appID),
                          !core.isProtectedAppID(appID),
                          seenAppIDs.insert(appID).inserted
                    else {
                        continue
                    }
                    coveredHelperIDs.insert(appID)
                    let target = VisibilityTarget.app(id: appID)
                    let section = effectiveSection(for: target, protected: false, config: config)
                    let frontmost = config.rules.first(where: { $0.target == target })?.showWhileFrontmost ?? false
                    let displayName = appDisplayNameProvider(appID)
                    let matchedSlots = matchingSlots(forBundleID: appID, displayName: displayName, in: sortedSlots)
                    items.append(
                        LayoutBoardItem(
                            id: canonicalBoardID(for: target),
                            target: target,
                            displayName: displayName,
                            subtitle: appID,
                            section: section,
                            isProtected: false,
                            isShowWhileFrontmost: frontmost,
                            isAllowedInSystemPlist: nil,
                            bundleID: appID,
                            sfSymbolName: nil,
                            positionKeys: matchedSlots.map(\.key),
                            sortPosition: matchedSlots.first?.position
                        )
                    )
                }
            }

            // Include configured rules for currently uninstalled/untracked apps so users can still inspect or move them.
            for rule in config.rules {
                guard case .app(let appID) = rule.target, !seenAppIDs.contains(appID) else {
                    continue
                }
                seenAppIDs.insert(appID)
                let protected = core.isProtectedAppID(appID)
                let displayName = appDisplayNameProvider(appID)
                items.append(
                    LayoutBoardItem(
                        id: canonicalBoardID(for: rule.target),
                        target: rule.target,
                        displayName: displayName,
                        subtitle: "\(appID) (not running)",
                        section: protected ? .visible : rule.section,
                        isProtected: protected,
                        isShowWhileFrontmost: rule.showWhileFrontmost,
                        isAllowedInSystemPlist: nil,
                        bundleID: appID,
                        sfSymbolName: nil,
                        positionKeys: [],
                        sortPosition: nil
                    )
                )
            }
        }

        if filterKind == .all || filterKind == .systemControls {
            for descriptor in systemControls {
                let target = VisibilityTarget.systemControl(control: descriptor.id)
                let section = effectiveSection(for: target, protected: false, config: config)
                let matchedSlots = matchingSlots(forSystemControl: descriptor.id, in: sortedSlots)
                items.append(
                    LayoutBoardItem(
                        id: canonicalBoardID(for: target),
                        target: target,
                        displayName: descriptor.displayName,
                        subtitle: descriptor.preferenceDomain,
                        section: section,
                        isProtected: false,
                        isShowWhileFrontmost: false,
                        isAllowedInSystemPlist: nil,
                        bundleID: nil,
                        sfSymbolName: BarwiseItemCatalog.sfSymbol(for: descriptor.id),
                        positionKeys: matchedSlots.map(\.key),
                        sortPosition: matchedSlots.first?.position
                    )
                )
            }
        }

        if filterKind == .all || filterKind == .separators {
            for separator in config.separators {
                let section: MenuBarSection = separator.location == .topMenuBar ? .visible : .hidden
                let autosaveSuffix = "::\(core.separatorAutosaveName(separator.id))"
                let matchedSlots = separator.location == .topMenuBar
                    ? sortedSlots.filter { $0.key.hasSuffix(autosaveSuffix) }
                    : []
                let styleTitle = separatorStyleTitle(separator.style)
                let displayName = core.separatorDisplayName(separator)
                let badge = core.separatorShortBadge(separator.id)
                let totalWidth = core.separatorTotalWidthPt(separator)
                let widthSubtitle = separator.style == .blankSpacer
                    ? "\(badge) · \(styleTitle) · \(totalWidth) pt"
                    : "\(badge) · \(styleTitle) · L \(separator.leadingSpacePt) / R \(separator.trailingSpacePt) pt"

                items.append(
                    LayoutBoardItem(
                        id: "sep:\(separator.id)",
                        target: .app(id: "com.barwise.app"),
                        displayName: displayName,
                        subtitle: widthSubtitle,
                        section: section,
                        isProtected: true,
                        isShowWhileFrontmost: false,
                        isAllowedInSystemPlist: true,
                        bundleID: nil,
                        sfSymbolName: separatorStyleSymbol(separator.style),
                        positionKeys: matchedSlots.map(\.key),
                        sortPosition: matchedSlots.first?.position,
                        separator: separator
                    )
                )
            }
        }

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [LayoutBoardItem]
        if trimmedQuery.isEmpty {
            filtered = items
        } else {
            filtered = items.filter { item in
                item.displayName.lowercased().contains(trimmedQuery)
                    || item.subtitle.lowercased().contains(trimmedQuery)
                    || item.positionKeys.contains(where: { $0.lowercased().contains(trimmedQuery) })
                    || (item.isSeparator && "separator".contains(trimmedQuery))
            }
        }

        // Visible tray mirrors real menu bar left-to-right order (descending distance from right edge).
        let visible = filtered
            .filter { $0.section == .visible }
            .sorted { lhs, rhs in
                switch (lhs.sortPosition, rhs.sortPosition) {
                case let (l?, r?) where l != r:
                    return l > r
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                default:
                    return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
                }
            }

        // Hidden (Barwise Bar) tray respects custom `barwiseBarOrder` so users can position
        // hidden apps and Barwise Bar passive separators in exact left-to-right order.
        let hidden = filtered
            .filter { $0.section == .hidden }
            .sorted { lhs, rhs in
                let lhsOrder = barwiseOrderRank(for: lhs, in: config.barwiseBarOrder)
                let rhsOrder = barwiseOrderRank(for: rhs, in: config.barwiseBarOrder)
                switch (lhsOrder, rhsOrder) {
                case let (l?, r?) where l != r:
                    return l < r
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                default:
                    return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
                }
            }

        let alwaysHidden = filtered
            .filter { $0.section == .alwaysHidden }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }

        let filteredSlots: [PositionEntry]
        if trimmedQuery.isEmpty {
            filteredSlots = sortedSlots
        } else {
            filteredSlots = sortedSlots.filter { slot in
                slot.key.lowercased().contains(trimmedQuery)
                    || humanSlotLabel(
                        for: slot.key,
                        separators: config.separators,
                        appDisplayNameProvider: appDisplayNameProvider
                    )
                        .lowercased().contains(trimmedQuery)
            }
        }

        return LayoutBoardSnapshot(
            visible: visible,
            hidden: hidden,
            alwaysHidden: alwaysHidden,
            fineTuneSlots: filteredSlots
        )
    }

    /// Plans the exact `TrailingItemPreferredPositions` reorder step(s) when dragging `draggedID`
    /// onto `destinationID` inside the left-to-right `visibleItems` tray.
    ///
    /// - If dragging rightward (sourceIndex < destIndex), `dragged` is placed immediately to the **right** of `destination`.
    /// - If dragging leftward (sourceIndex > destIndex), `dragged` is placed immediately to the **left** of `destination`.
    public static func planVisibleChipReorder(
        draggedID: String,
        ontoDestinationID destinationID: String,
        visibleItems: [LayoutBoardItem],
        allPreferredPositions: [PositionEntry]
    ) -> [LayoutSlotReorderStep] {
        guard draggedID != destinationID else { return [] }
        let orderable = visibleItems.filter(\.canReorderOnMenuBar)
        guard let sourceIndex = orderable.firstIndex(where: { $0.id == draggedID }),
              let destIndex = orderable.firstIndex(where: { $0.id == destinationID })
        else {
            return []
        }

        let dragged = orderable[sourceIndex]
        var remaining = orderable
        remaining.remove(at: sourceIndex)

        // When moving right (sourceIndex < destIndex), removing source shifts dest left by 1,
        // so inserting at `destIndex` places `dragged` visually to the right of `destination`.
        // When moving left (sourceIndex > destIndex), inserting at `destIndex` places `dragged` visually to the left.
        let insertIndex = min(destIndex, remaining.count)

        let leftNeighborItem: LayoutBoardItem? = insertIndex > 0 ? remaining[insertIndex - 1] : nil
        let rightNeighborItem: LayoutBoardItem? = insertIndex < remaining.count ? remaining[insertIndex] : nil

        let leftNeighborKey = leftNeighborItem?.positionKeys.last
        let fallbackRightAnchor: String? = allPreferredPositions
            .first(where: { $0.key == "module:BentoBox-0" })?.key
            ?? allPreferredPositions.first(where: { $0.key == "module:Clock" })?.key
        let rightNeighborKey = rightNeighborItem?.positionKeys.first ?? fallbackRightAnchor

        // Move each slot owned by `dragged` (left-to-right) so multi-icon apps travel together cleanly.
        var steps: [LayoutSlotReorderStep] = []
        var rollingLeft = leftNeighborKey
        for slotKey in dragged.positionKeys {
            guard slotKey != "module:Clock" else { continue }
            steps.append(
                LayoutSlotReorderStep(
                    movedKey: slotKey,
                    rightNeighbor: rightNeighborKey,
                    leftNeighbor: rollingLeft
                )
            )
            rollingLeft = slotKey
        }
        return steps
    }

    /// Plans a single-slot reorder when dragging `draggedKey` onto `destinationKey` inside the
    /// left-to-right `fineTuneSlots` list (higher index = closer to right edge / Clock).
    public static func planFineTuneSlotReorder(
        draggedKey: String,
        ontoDestinationKey destinationKey: String,
        fineTuneSlots: [PositionEntry]
    ) -> LayoutSlotReorderStep? {
        guard draggedKey != destinationKey, draggedKey != "module:Clock" else { return nil }
        guard let sourceIndex = fineTuneSlots.firstIndex(where: { $0.key == draggedKey }),
              let destIndex = fineTuneSlots.firstIndex(where: { $0.key == destinationKey })
        else {
            return nil
        }

        var remaining = fineTuneSlots
        remaining.remove(at: sourceIndex)

        // Never drop to the right of module:Clock.
        let clockIndex = remaining.firstIndex(where: { $0.key == "module:Clock" })
        var insertIndex = min(destIndex, remaining.count)
        if let clockIndex, insertIndex > clockIndex {
            insertIndex = clockIndex
        }

        let leftNeighbor = insertIndex > 0 ? remaining[insertIndex - 1].key : nil
        let rightNeighbor = insertIndex < remaining.count ? remaining[insertIndex].key : nil
        return LayoutSlotReorderStep(
            movedKey: draggedKey,
            rightNeighbor: rightNeighbor,
            leftNeighbor: leftNeighbor
        )
    }

    /// Plans an updated `LayoutConfig.barwiseBarOrder` when dragging `draggedID` onto `destinationID`
    /// inside the Layout Editor's `Hidden (Barwise Bar)` tray (supporting both hidden apps/controls
    /// and passive Barwise Bar separators while preserving any multi-icon slot order & always-hidden IDs).
    public static func planHiddenBarChipReorder(
        draggedID: String,
        ontoDestinationID destinationID: String,
        hiddenItems: [LayoutBoardItem],
        existingBarwiseBarOrder: [String]
    ) -> [String]? {
        guard draggedID != destinationID,
              let sourceIndex = hiddenItems.firstIndex(where: { $0.id == draggedID }),
              let destIndex = hiddenItems.firstIndex(where: { $0.id == destinationID })
        else {
            return nil
        }

        var reordered = hiddenItems
        let moved = reordered.remove(at: sourceIndex)
        let insertIndex = min(destIndex, reordered.count)
        reordered.insert(moved, at: insertIndex)

        var emitted: [String] = []
        var consumed = Set<String>()
        for chip in reordered {
            let key = chip.barwiseOrderCanonicalKey
            if chip.isSeparator {
                emitted.append(key)
                consumed.insert(key)
            } else {
                // Preserve any existing per-slot IDs (e.g., `app:com.example.stats#0`, `#1`) in order.
                let slotMatches = existingBarwiseBarOrder.filter {
                    $0 == key || $0.hasPrefix("\(key)#") || $0.hasPrefix("\(key)::")
                }
                if slotMatches.isEmpty {
                    emitted.append(key)
                    consumed.insert(key)
                } else {
                    for slotID in slotMatches where consumed.insert(slotID).inserted {
                        emitted.append(slotID)
                    }
                }
            }
        }

        // Preserve any unrelated entries (e.g., Always Hidden items) at the tail.
        for existingID in existingBarwiseBarOrder where !consumed.contains(existingID) {
            emitted.append(existingID)
        }
        return emitted
    }

    /// Produces a friendly human-readable label for a `TrailingItemPreferredPositions` key.
    public static func humanSlotLabel(
        for key: String,
        separators: [MenuBarSeparator] = [],
        appDisplayNameProvider: (String) -> String = { BarwiseItemCatalog.defaultDisplayName(forBundleID: $0) }
    ) -> String {
        if key == "module:Clock" { return "Clock (Anchored)" }
        if key == "module:BentoBox-0" { return "Control Center" }
        if key.hasPrefix("status:com.apple.campo::") { return "Spotlight" }
        if key.hasPrefix("status:com.apple.TextInputMenuAgent::") { return "Text Input" }
        if let range = key.range(of: "::barwise-sep-") {
            let sepID = String(key[range.upperBound...])
            if let sep = separators.first(where: { $0.id == sepID }) {
                let name = BarwiseCoreBindings.separatorDisplayName(separator: sep)
                let badge = BarwiseCoreBindings.separatorShortBadge(id: sep.id)
                let style = separatorStyleTitle(sep.style)
                return "\(name) (\(badge) · \(style))"
            }
            let badge = BarwiseCoreBindings.separatorShortBadge(id: sepID)
            return "Separator \(badge)"
        }

        if key.hasPrefix("status:") {
            let body = String(key.dropFirst("status:".count))
            let parts = body.components(separatedBy: "::")
            let owner = parts.first ?? body
            let appName = owner.contains(".") ? appDisplayNameProvider(owner) : owner
            if let suffix = BarwiseBarItem.labelFromPositionKey(key), !suffix.isEmpty {
                return "\(appName) — \(suffix)"
            }
            if parts.count > 1, !parts[1].isEmpty {
                return "\(appName) (\(parts[1]))"
            }
            return appName
        }

        if key.hasPrefix("module:") {
            return String(key.dropFirst("module:".count))
        }
        return key
    }

    public static func canonicalBoardID(for target: VisibilityTarget) -> String {
        switch target {
        case .app(let id):
            return "app:\(id)"
        case .systemControl(let control):
            return "sys:\(control)"
        }
    }

    private static func effectiveSection(
        for target: VisibilityTarget,
        protected: Bool,
        config: LayoutConfig
    ) -> MenuBarSection {
        if protected { return .visible }
        if let rule = config.rules.first(where: { $0.target == target }) {
            return rule.section
        }
        switch target {
        case .app:
            return config.newAppDefault == .hidden ? .hidden : .visible
        case .systemControl:
            return .visible
        }
    }

    private static func matchingSlots(
        forAppEntry entry: TrackedAppEntry,
        appID: String,
        displayName: String,
        in sortedSlots: [PositionEntry]
    ) -> [PositionEntry] {
        var candidateOwners = Set<String>([appID.lowercased(), displayName.lowercased()])
        for loc in entry.menuItemLocations {
            if let locID = loc.canonicalID {
                candidateOwners.insert(locID.lowercased())
            }
        }
        if let lastSegment = appID.split(separator: ".").last {
            candidateOwners.insert(String(lastSegment).lowercased())
        }

        return sortedSlots.filter { slot in
            guard slot.key.hasPrefix("status:") else { return false }
            // Keep Barwise's own passive separator slots separate from Barwise's anchor chip.
            if slot.key.contains("::barwise-sep-") { return false }
            let body = String(slot.key.dropFirst("status:".count))
            let owner = (body.components(separatedBy: "::").first ?? body).lowercased()
            return candidateOwners.contains(owner)
        }
    }

    public static func separatorStyleTitle(_ style: SeparatorStyle) -> String {
        switch style {
        case .hairline: return "Hairline"
        case .dot: return "Dot"
        case .blankSpacer: return "Blank Spacer"
        case .slash: return "Slash"
        }
    }

    public static func separatorStyleSymbol(_ style: SeparatorStyle) -> String {
        switch style {
        case .hairline: return "minus"
        case .dot: return "circle.fill"
        case .blankSpacer: return "arrow.left.and.right"
        case .slash: return "line.diagonal"
        }
    }

    private static func barwiseOrderRank(for item: LayoutBoardItem, in order: [String]) -> Int? {
        let key = item.barwiseOrderCanonicalKey
        if let exact = order.firstIndex(of: key) {
            return exact
        }
        guard !item.isSeparator else { return nil }
        return order.firstIndex {
            $0.hasPrefix("\(key)#") || $0.hasPrefix("\(key)::")
        }
    }

    private static func matchingSlots(
        forBundleID appID: String,
        displayName: String,
        in sortedSlots: [PositionEntry]
    ) -> [PositionEntry] {
        var candidateOwners = Set<String>([appID.lowercased(), displayName.lowercased()])
        if let lastSegment = appID.split(separator: ".").last {
            candidateOwners.insert(String(lastSegment).lowercased())
        }
        return sortedSlots.filter { slot in
            guard slot.key.hasPrefix("status:") else { return false }
            if slot.key.contains("::barwise-sep-") { return false }
            let body = String(slot.key.dropFirst("status:".count))
            let owner = (body.components(separatedBy: "::").first ?? body).lowercased()
            return candidateOwners.contains(owner)
        }
    }

    private static func matchingSlots(
        forSystemControl control: SystemControlId,
        in sortedSlots: [PositionEntry]
    ) -> [PositionEntry] {
        let prefixes: [String]
        switch control {
        case .spotlight:
            prefixes = ["status:com.apple.campo::", "status:com.apple.Spotlight::"]
        case .textInput:
            prefixes = ["status:com.apple.TextInputMenuAgent::"]
        case .wifi:
            prefixes = ["module:WiFi", "status:com.apple.controlcenter::WiFi"]
        case .bluetooth:
            prefixes = ["module:Bluetooth", "status:com.apple.controlcenter::Bluetooth"]
        case .sound:
            prefixes = ["module:Sound", "status:com.apple.controlcenter::Sound"]
        case .focusModes:
            prefixes = ["module:FocusModes", "status:com.apple.controlcenter::FocusModes"]
        case .screenMirroring:
            prefixes = ["module:ScreenMirroring", "status:com.apple.controlcenter::ScreenMirroring"]
        case .display:
            prefixes = ["module:Display", "status:com.apple.controlcenter::Display"]
        case .nowPlaying:
            prefixes = ["module:NowPlaying", "status:com.apple.controlcenter::NowPlaying"]
        case .battery:
            prefixes = ["module:Battery", "status:com.apple.controlcenter::Battery", "status:com.apple.menuextra.battery"]
        case .airDrop:
            prefixes = ["module:AirDrop", "status:com.apple.controlcenter::AirDrop"]
        case .userSwitcher:
            prefixes = ["module:UserSwitcher", "status:com.apple.controlcenter::UserSwitcher"]
        case .timer:
            prefixes = ["module:Timer", "status:com.apple.controlcenter::Timer"]
        case .timeMachine:
            prefixes = ["module:TimeMachine", "status:com.apple.controlcenter::TimeMachine"]
        case .vpn:
            prefixes = ["module:VPN", "status:com.apple.controlcenter::VPN"]
        case .accessibilityShortcuts:
            prefixes = ["module:AccessibilityShortcuts", "status:com.apple.controlcenter::AccessibilityShortcuts"]
        case .hearing:
            prefixes = ["module:Hearing", "status:com.apple.controlcenter::Hearing"]
        case .keyboardBrightness:
            prefixes = ["module:KeyboardBrightness", "status:com.apple.controlcenter::KeyboardBrightness"]
        case .voiceControl:
            prefixes = ["module:VoiceControl", "status:com.apple.controlcenter::VoiceControl"]
        case .weather:
            prefixes = ["module:Weather", "status:com.apple.controlcenter::Weather"]
        }

        return sortedSlots.filter { slot in
            prefixes.contains(where: { slot.key.hasPrefix($0) })
        }
    }
}
