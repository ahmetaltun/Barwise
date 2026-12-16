import Foundation

/// A single actionable item rendered in the Barwise Bar or listed in Quick Keyboard Search.
///
/// Multi-item apps (e.g., `FakeItems` with 4 status icons) expand to one `BarwiseBarItem`
/// per live `AXExtrasMenuBar` item while sharing the same bundle-level `VisibilityTarget` (`L-013`).
public struct BarwiseBarItem: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var target: VisibilityTarget
    public var title: String
    public var itemLabel: String?
    public var subtitle: String
    public var section: MenuBarSection
    public var sfSymbolName: String?
    public var bundleID: String?
    public var pid: Int32?
    public var axItemIndex: Int
    public var siblingCount: Int
    public var positionKey: String?
    public var isShowWhileFrontmost: Bool
    /// Live status readout extracted from AX (e.g., "60°C", "80%", timer) for floating bar display.
    public var liveText: String?
    /// Rich hover tooltip text (e.g., AXHelp details from Stats or TG Pro).
    public var helpText: String?
    /// Natural menu bar width in points when known from live AX frame (e.g., 50pt for Stats widgets).
    public var naturalWidthPt: Double?

    public init(
        id: String,
        target: VisibilityTarget,
        title: String,
        itemLabel: String? = nil,
        subtitle: String,
        section: MenuBarSection,
        sfSymbolName: String? = nil,
        bundleID: String? = nil,
        pid: Int32? = nil,
        axItemIndex: Int = 0,
        siblingCount: Int = 1,
        positionKey: String? = nil,
        isShowWhileFrontmost: Bool = false,
        liveText: String? = nil,
        helpText: String? = nil,
        naturalWidthPt: Double? = nil
    ) {
        self.id = id
        self.target = target
        self.title = title
        self.itemLabel = itemLabel
        self.subtitle = subtitle
        self.section = section
        self.sfSymbolName = sfSymbolName
        self.bundleID = bundleID
        self.pid = pid
        self.axItemIndex = axItemIndex
        self.siblingCount = siblingCount
        self.positionKey = positionKey
        self.isShowWhileFrontmost = isShowWhileFrontmost
        self.liveText = liveText
        self.helpText = helpText
        self.naturalWidthPt = naturalWidthPt
    }

    /// Tooltip / primary label combining app name and sub-item label when an app owns multiple icons.
    public var fullDisplayName: String {
        if let label = itemLabel, !label.isEmpty, label.lowercased() != title.lowercased() {
            return "\(title) — \(label)"
        }
        return title
    }

    /// Short badge shown when `siblingCount > 1` so users can distinguish icons from the same app.
    public var multiItemBadge: String? {
        guard siblingCount > 1 else { return nil }
        if let label = itemLabel, !label.isEmpty {
            let words = label.split(separator: " ")
            if let last = words.last, last.count <= 6 {
                return String(last)
            }
            return String(label.prefix(6))
        }
        return "#\(axItemIndex + 1)"
    }

    /// Derives a crisp, human-readable item label from a `TrailingItemPreferredPositions` key
    /// when an app (like Stats) leaves `AXTitle` and `AXDescription` blank.
    public static func labelFromPositionKey(_ key: String?) -> String? {
        guard let key, let range = key.range(of: "::") else { return nil }
        let raw = String(key[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.lowercased().hasPrefix("item-") else { return nil }

        // Strip common Stats/utility suffixes like "_mini", "_speed", "_bar", "Fake"
        var cleaned = raw
            .replacingOccurrences(of: "_mini", with: "")
            .replacingOccurrences(of: "_speed", with: "")
            .replacingOccurrences(of: "_bar", with: "")
            .replacingOccurrences(of: "_label", with: "")
            .replacingOccurrences(of: "_", with: " ")
        if cleaned.hasPrefix("Fake") && cleaned.count > 4 {
            cleaned = String(cleaned.dropFirst(4))
        }
        let lower = cleaned.lowercased()
        switch lower {
        case "network": return "Net"
        case "sensors": return "Temp"
        case "battery": return "Bat"
        case "bluetooth": return "BT"
        default:
            return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

/// A single rendered slot inside the floating Barwise Bar strip: either an interactive menu bar
/// item or a strictly passive visual separator.
public enum BarwiseBarEntry: Identifiable, Equatable, Hashable, Sendable {
    case item(BarwiseBarItem)
    case separator(MenuBarSeparator)

    public var id: String {
        orderID
    }

    /// Canonical identifier stored inside `LayoutConfig.barwiseBarOrder`.
    public var orderID: String {
        switch self {
        case .item(let item):
            return item.id
        case .separator(let separator):
            return "sep:\(separator.id)"
        }
    }

    public var isSeparator: Bool {
        if case .separator = self { return true }
        return false
    }

    public var item: BarwiseBarItem? {
        if case .item(let item) = self { return item }
        return nil
    }

    public var separator: MenuBarSeparator? {
        if case .separator(let separator) = self { return separator }
        return nil
    }
}

/// Pure builder translating `VisibilityCoordinator` state + `AXExtrasMenuBar` items into
/// deterministic `[BarwiseBarItem]` entries and Rust `SearchableItem` records.
public enum BarwiseItemCatalog {
    /// SF Symbol icons for manageable macOS 27 system controls (zero Screen Recording in v1).
    public static func sfSymbol(for control: SystemControlId) -> String {
        switch control {
        case .wifi: return "wifi"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .airDrop: return "airplayaudio"
        case .focusModes: return "moon.fill"
        case .screenMirroring: return "rectangle.on.rectangle"
        case .display: return "sun.max.fill"
        case .sound: return "speaker.wave.2.fill"
        case .nowPlaying: return "play.circle.fill"
        case .battery: return "battery.75percent"
        case .userSwitcher: return "person.crop.circle"
        case .timer: return "timer"
        case .timeMachine: return "clock.arrow.circlepath"
        case .vpn: return "network.badge.shield.half.filled"
        case .accessibilityShortcuts: return "accessibility"
        case .hearing: return "ear"
        case .keyboardBrightness: return "light.max"
        case .voiceControl: return "mic.circle"
        case .weather: return "cloud.sun.fill"
        case .spotlight: return "magnifyingglass"
        case .textInput: return "globe"
        }
    }

    /// Search aliases for built-in system controls.
    public static func searchKeywords(for control: SystemControlId) -> [String] {
        switch control {
        case .wifi: return ["wifi", "wireless", "network", "internet"]
        case .bluetooth: return ["bluetooth", "bt", "headphones", "devices"]
        case .airDrop: return ["airdrop", "share"]
        case .focusModes: return ["focus", "dnd", "do not disturb", "notifications"]
        case .screenMirroring: return ["mirror", "airplay", "screen", "display"]
        case .display: return ["display", "brightness", "monitor", "screen"]
        case .sound: return ["sound", "volume", "audio", "speaker"]
        case .nowPlaying: return ["music", "media", "now playing", "audio"]
        case .battery: return ["battery", "power", "charge", "energy"]
        case .userSwitcher: return ["user", "account", "login", "fast user switching"]
        case .timer: return ["timer", "clock", "countdown"]
        case .timeMachine: return ["backup", "time machine"]
        case .vpn: return ["vpn", "tunnel", "network"]
        case .accessibilityShortcuts: return ["accessibility", "shortcuts", "a11y"]
        case .hearing: return ["hearing", "headphone", "audio", "sound"]
        case .keyboardBrightness: return ["keyboard", "backlight", "brightness"]
        case .voiceControl: return ["voice", "speech", "dictation"]
        case .weather: return ["weather", "temperature", "forecast"]
        case .spotlight: return ["spotlight", "search", "finder"]
        case .textInput: return ["keyboard", "input", "language", "layout"]
        }
    }

    /// Builds the complete catalog of manageable apps (expanded per live AX status item)
    /// and manageable system controls.
    @MainActor
    public static func buildAllItems(
        visibility: VisibilityCoordinator,
        accessibility: any AccessibilityClient,
        appDisplayName: (String) -> String = defaultDisplayName(forBundleID:),
        runningBundleIDs: Set<String>? = nil
    ) -> [BarwiseBarItem] {
        let allAXItems = accessibility.allExtraMenuBarItems()
        var axByBundleID: [String: [AXMenuBarItemInfo]] = [:]
        for ax in allAXItems {
            axByBundleID[ax.bundleID, default: []].append(ax)
        }

        // Index position keys per bundle ID so drag-out can locate the exact slot key.
        var positionsByBundleID: [String: [PositionEntry]] = [:]
        for pos in visibility.preferredPositions {
            if let bundleID = VisibilityCoordinator.extractBundleID(fromPositionKey: pos.key) {
                positionsByBundleID[bundleID, default: []].append(pos)
            }
        }

        var items: [BarwiseBarItem] = []

        // 1. Third-party tracked apps (excluding protected Barwise / system anchors)
        var seenAppIDs = Set<String>()
        for entry in visibility.discoveredApps {
            guard let appID = entry.key.canonicalID
                    ?? entry.location?.canonicalID
                    ?? entry.menuItemLocations.first?.canonicalID,
                  !visibility.core.isProtectedAppID(appID),
                  seenAppIDs.insert(appID).inserted
            else {
                continue
            }

            let target = VisibilityTarget.app(id: appID)
            let section = visibility.effectiveSection(for: target)
            let frontmost = visibility.config.rules
                .first(where: { $0.target == target })?.showWhileFrontmost ?? false
            let displayTitle = appDisplayName(appID)

            // Match AX items directly by appID or via LoginItem helper bundle IDs in menuItemLocations.
            var matchingAX = axByBundleID[appID] ?? []
            if matchingAX.isEmpty {
                for loc in entry.menuItemLocations {
                    if let helperID = loc.canonicalID, let helperAX = axByBundleID[helperID] {
                        matchingAX.append(contentsOf: helperAX)
                    }
                }
            }

            // Omit apps that are not currently running so quit apps disappear immediately from
            // the floating Barwise Bar and Quick Search (even before the background AX cache refreshes).
            // Saved Hidden rules stay intact in config and take effect again automatically on relaunch.
            if let runningBundleIDs {
                var candidateBundles: [String] = [appID]
                if let locID = entry.location?.canonicalID {
                    candidateBundles.append(locID)
                }
                for loc in entry.menuItemLocations {
                    if let helperID = loc.canonicalID {
                        candidateBundles.append(helperID)
                    }
                }
                for ax in matchingAX where !ax.bundleID.isEmpty {
                    candidateBundles.append(ax.bundleID)
                }
                let isRunning = candidateBundles.contains { runningBundleIDs.contains($0) }
                guard isRunning else { continue }
            }

            var candidatePositions = positionsByBundleID[appID] ?? []
            if candidatePositions.isEmpty {
                for loc in entry.menuItemLocations {
                    if let helperID = loc.canonicalID, let helperPos = positionsByBundleID[helperID] {
                        candidatePositions.append(contentsOf: helperPos)
                    }
                }
            }
            let sortedPositions = candidatePositions.sorted { $0.position > $1.position }

            if matchingAX.isEmpty {
                if sortedPositions.count > 1 {
                    // Preserve individual sub-items for multi-item apps (e.g., Stats) even when
                    // macOS 27.2+ SDK tears down AXExtrasMenuBar children while hidden (`L-025`).
                    let count = sortedPositions.count
                    for (offset, pos) in sortedPositions.enumerated() {
                        let resolvedLabel = BarwiseBarItem.labelFromPositionKey(pos.key)
                        items.append(
                            BarwiseBarItem(
                                id: "app:\(appID)::\(offset)",
                                target: target,
                                title: displayTitle,
                                itemLabel: resolvedLabel,
                                subtitle: appID,
                                section: section,
                                sfSymbolName: nil,
                                bundleID: appID,
                                pid: nil,
                                axItemIndex: offset,
                                siblingCount: count,
                                positionKey: pos.key,
                                isShowWhileFrontmost: frontmost
                            )
                        )
                    }
                } else {
                    items.append(
                        BarwiseBarItem(
                            id: "app:\(appID)::fallback",
                            target: target,
                            title: displayTitle,
                            itemLabel: BarwiseBarItem.labelFromPositionKey(sortedPositions.first?.key),
                            subtitle: appID,
                            section: section,
                            sfSymbolName: nil,
                            bundleID: appID,
                            pid: nil,
                            axItemIndex: 0,
                            siblingCount: 1,
                            positionKey: sortedPositions.first?.key,
                            isShowWhileFrontmost: frontmost
                        )
                    )
                }
            } else {
                let count = matchingAX.count
                for (offset, ax) in matchingAX.enumerated() {
                    let matchedPosKey = matchPositionKey(
                        axItem: ax,
                        offset: offset,
                        candidates: sortedPositions
                    )
                    let resolvedLabel = ax.displayLabel
                        ?? BarwiseBarItem.labelFromPositionKey(matchedPosKey)
                    items.append(
                        BarwiseBarItem(
                            id: "app:\(appID)::\(offset)",
                            target: target,
                            title: displayTitle,
                            itemLabel: resolvedLabel,
                            subtitle: ax.bundleID,
                            section: section,
                            sfSymbolName: nil,
                            bundleID: ax.bundleID,
                            pid: ax.pid,
                            axItemIndex: ax.itemIndex,
                            siblingCount: count,
                            positionKey: matchedPosKey,
                            isShowWhileFrontmost: frontmost,
                            liveText: ax.liveText,
                            helpText: ax.helpText,
                            naturalWidthPt: ax.frame?.width
                        )
                    )
                }
            }
        }

        // 2. Manageable System Controls (Wi-Fi, Bluetooth, Sound, Spotlight, etc.)
        for descriptor in visibility.core.allSystemControls() {
            let target = VisibilityTarget.systemControl(control: descriptor.id)
            let section = visibility.effectiveSection(for: target)
            items.append(
                BarwiseBarItem(
                    id: target.canonicalKey,
                    target: target,
                    title: descriptor.displayName,
                    itemLabel: nil,
                    subtitle: "System Control",
                    section: section,
                    sfSymbolName: sfSymbol(for: descriptor.id),
                    bundleID: systemControlBundleID(for: descriptor.id),
                    pid: nil,
                    axItemIndex: 0,
                    siblingCount: 1,
                    positionKey: systemControlPositionKey(for: descriptor.id),
                    isShowWhileFrontmost: false
                )
            )
        }

        let orderIndexByID = Dictionary(
            visibility.config.barwiseBarOrder.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        return items.sorted { lhs, rhs in
            let lhsOrder = orderIndexByID[lhs.id] ?? orderIndexByID[lhs.target.canonicalKey]
            let rhsOrder = orderIndexByID[rhs.id] ?? orderIndexByID[rhs.target.canonicalKey]
            switch (lhsOrder, rhsOrder) {
            case (let l?, let r?) where l != r:
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                let lhsName = lhs.fullDisplayName.lowercased()
                let rhsName = rhs.fullDisplayName.lowercased()
                if lhsName != rhsName { return lhsName < rhsName }
                return lhs.id < rhs.id
            }
        }
    }

    /// Combines filtered Barwise Bar items with `BarwiseBar`-scoped passive visual separators
    /// in deterministic `customOrder` (`LayoutConfig.barwiseBarOrder`) order.
    public static func interleaveSeparators(
        items: [BarwiseBarItem],
        separators: [MenuBarSeparator],
        customOrder: [String]
    ) -> [BarwiseBarEntry] {
        let barSeparators = separators.filter { $0.location == .barwiseBar }
        guard !barSeparators.isEmpty else {
            return items.map { .item($0) }
        }

        let orderIndexByID = Dictionary(
            customOrder.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )

        var indexed: [(entry: BarwiseBarEntry, order: Int?, fallbackRank: Int, fallbackName: String)] = []
        indexed.reserveCapacity(items.count + barSeparators.count)

        for (idx, item) in items.enumerated() {
            let order = orderIndexByID[item.id] ?? orderIndexByID[item.target.canonicalKey]
            indexed.append((.item(item), order, idx, item.fullDisplayName.lowercased()))
        }
        for (idx, sep) in barSeparators.enumerated() {
            let entry = BarwiseBarEntry.separator(sep)
            let order = orderIndexByID[entry.orderID]
            indexed.append((entry, order, items.count + idx, sep.id.lowercased()))
        }

        indexed.sort { lhs, rhs in
            switch (lhs.order, rhs.order) {
            case (let l?, let r?) where l != r:
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                if lhs.fallbackRank != rhs.fallbackRank {
                    return lhs.fallbackRank < rhs.fallbackRank
                }
                return lhs.fallbackName < rhs.fallbackName
            }
        }
        return indexed.map(\.entry)
    }

    /// Resolves any menu bar `AXMenuBarItemInfo` (third-party app, Spotlight, Text Input, or
    /// Control Center module) into its manageable `(VisibilityTarget, displayTitle)` pair,
    /// returning `nil` for permanently protected anchors (Barwise, Clock, Control Center).
    public static func resolveManageableTarget(
        forAXItem axItem: AXMenuBarItemInfo,
        isProtected: (String) -> Bool,
        appDisplayName: (String) -> String = defaultDisplayName(forBundleID:)
    ) -> (target: VisibilityTarget, title: String)? {
        let bundle = axItem.bundleID

        // 0. Permanently protected non-Control-Center bundles MUST short-circuit BEFORE substring
        //    heuristics so macOS 27.3's `AXVisualSupportAgent` (whose AX description mentions
        //    "keyboard and mouse") can never be misclassified as Text Input or a user app (`M-029`).
        if bundle.isEmpty
            || bundle == "com.apple.accessibility.AXVisualSupportAgent"
            || bundle == "AXVisualSupportAgent"
            || bundle == "com.barwise.app"
            || bundle == "Barwise"
        {
            return nil
        }

        let combinedHints = [axItem.autosaveName, axItem.accessibilityDescription, axItem.title]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")

        // 1. Spotlight (owned by Spotlight / campo / Control Center depending on macOS 27 build)
        if bundle == "com.apple.Spotlight"
            || bundle == "com.apple.campo"
            || combinedHints.contains("spotlight")
        {
            return (.systemControl(control: .spotlight), "Spotlight")
        }

        // 2. Text Input / Input Sources
        if bundle == "com.apple.TextInputMenuAgent"
            || combinedHints.contains("text input")
            || combinedHints.contains("input source")
            || combinedHints.contains("keyboard")
        {
            return (.systemControl(control: .textInput), "Text Input")
        }

        // 3. Control Center / MenuBarAgent modules (Wi-Fi, Bluetooth, Sound, Focus, etc.) — protecting Clock & Control Center
        if bundle == "com.apple.controlcenter"
            || bundle == "com.apple.systemuiserver"
            || bundle == "com.apple.MenuBarAgent"
        {
            if combinedHints.contains("clock")
                || combinedHints.contains("bentobox")
                || combinedHints.contains("control center")
                || combinedHints.contains("controlcenter")
            {
                return nil
            }
            if let control = matchSystemControl(hints: combinedHints) {
                return (.systemControl(control: control), controlDisplayName(for: control))
            }
            return nil
        }

        // 4. Third-party apps (excluding Barwise and any protected IDs)
        guard !bundle.isEmpty, !isProtected(bundle) else { return nil }
        return (.app(id: bundle), appDisplayName(bundle))
    }

    private static func matchSystemControl(hints: String) -> SystemControlId? {
        if hints.contains("wi-fi") || hints.contains("wifi") { return .wifi }
        if hints.contains("bluetooth") { return .bluetooth }
        if hints.contains("airdrop") { return .airDrop }
        if hints.contains("focus") || hints.contains("do not disturb") { return .focusModes }
        if hints.contains("screen mirroring") || hints.contains("screenmirroring") || hints.contains("mirror") {
            return .screenMirroring
        }
        if hints.contains("display") || hints.contains("brightness") { return .display }
        if hints.contains("sound") || hints.contains("volume") { return .sound }
        if hints.contains("now playing") || hints.contains("nowplaying") { return .nowPlaying }
        if hints.contains("battery") || hints.contains("com.apple.menuextra.battery") { return .battery }
        if hints.contains("user") || hints.contains("account") { return .userSwitcher }
        if hints.contains("timer") { return .timer }
        if hints.contains("time machine") || hints.contains("timemachine") { return .timeMachine }
        if hints.contains("vpn") { return .vpn }
        if hints.contains("accessibility shortcut") || hints.contains("accessibilityshortcuts") {
            return .accessibilityShortcuts
        }
        if hints.contains("hearing") { return .hearing }
        if hints.contains("keyboard brightness") || hints.contains("keyboardbrightness") {
            return .keyboardBrightness
        }
        if hints.contains("voice control") || hints.contains("voicecontrol") { return .voiceControl }
        if hints.contains("weather") { return .weather }
        return nil
    }

    private static func controlDisplayName(for control: SystemControlId) -> String {
        switch control {
        case .wifi: return "Wi-Fi"
        case .bluetooth: return "Bluetooth"
        case .airDrop: return "AirDrop"
        case .focusModes: return "Focus"
        case .screenMirroring: return "Screen Mirroring"
        case .display: return "Display"
        case .sound: return "Sound"
        case .nowPlaying: return "Now Playing"
        case .battery: return "Battery"
        case .userSwitcher: return "Fast User Switching"
        case .timer: return "Timer"
        case .timeMachine: return "Time Machine"
        case .vpn: return "VPN"
        case .accessibilityShortcuts: return "Accessibility Shortcuts"
        case .hearing: return "Hearing"
        case .keyboardBrightness: return "Keyboard Brightness"
        case .voiceControl: return "Voice Control"
        case .weather: return "Weather"
        case .spotlight: return "Spotlight"
        case .textInput: return "Text Input"
        }
    }

    /// Converts catalog items into Rust `SearchableItem` records for `nucleo-matcher`.
    public static func toSearchableItems(_ items: [BarwiseBarItem]) -> [SearchableItem] {
        items.map { item in
            var keywords: [String] = [sectionKeyword(item.section)]
            if let label = item.itemLabel, !label.isEmpty {
                keywords.append(label)
            }
            if case .systemControl(let control) = item.target {
                keywords.append(contentsOf: searchKeywords(for: control))
            }
            return SearchableItem(
                id: item.id,
                target: item.target,
                title: item.fullDisplayName,
                subtitle: item.subtitle,
                section: item.section,
                keywords: keywords
            )
        }
    }

    public static func defaultDisplayName(forBundleID id: String) -> String {
        if id.contains("/") {
            let last = id.split(separator: "/").last.map(String.init) ?? id
            return last.replacingOccurrences(of: ".app", with: "")
        }
        let components = id.split(separator: ".")
        if let last = components.last, !last.isEmpty {
            let raw = String(last)
            return raw.prefix(1).uppercased() + raw.dropFirst()
        }
        return id
    }

    private static func matchPositionKey(
        axItem: AXMenuBarItemInfo,
        offset: Int,
        candidates: [PositionEntry]
    ) -> String? {
        if let autosave = axItem.autosaveName,
           let exact = candidates.first(where: { $0.key.hasSuffix("::\(autosave)") }) {
            return exact.key
        }
        if let label = axItem.displayLabel?.lowercased(),
           let fuzzy = candidates.first(where: { $0.key.lowercased().contains(label) }) {
            return fuzzy.key
        }
        if offset < candidates.count {
            return candidates[offset].key
        }
        return candidates.first?.key
    }

    private static func sectionKeyword(_ section: MenuBarSection) -> String {
        switch section {
        case .visible: return "visible"
        case .hidden: return "hidden"
        case .alwaysHidden: return "always hidden"
        }
    }

    private static func systemControlBundleID(for control: SystemControlId) -> String {
        switch control {
        case .spotlight: return "com.apple.Spotlight"
        case .textInput: return "com.apple.TextInputMenuAgent"
        default: return "com.apple.controlcenter"
        }
    }

    private static func systemControlPositionKey(for control: SystemControlId) -> String? {
        switch control {
        case .spotlight: return "status:com.apple.campo::Item-0"
        case .textInput: return "status:com.apple.TextInputMenuAgent::Item-0"
        default: return "module:\(control.stableKey)"
        }
    }
}
