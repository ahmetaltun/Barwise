import Foundation

/// Top-level 6-pane sidebar architecture for the native macOS 27 Barwise Settings window.
public enum BarwiseSettingsPane: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general
    case menuBarLayout
    case barwiseBar
    case appearance
    case triggersAndShortcuts
    case backupAndTroubleshooting

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "General"
        case .menuBarLayout: return "Menu Bar Layout"
        case .barwiseBar: return "Barwise Bar"
        case .appearance: return "Appearance"
        case .triggersAndShortcuts: return "Triggers & Shortcuts"
        case .backupAndTroubleshooting: return "Backup & Troubleshooting"
        }
    }

    public var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .menuBarLayout: return "menubar.rectangle"
        case .barwiseBar: return "rectangle.dock"
        case .appearance: return "paintbrush"
        case .triggersAndShortcuts: return "command"
        case .backupAndTroubleshooting: return "externaldrive.badge.checkmark"
        }
    }

    public var isMaintenanceGroup: Bool {
        self == .backupAndTroubleshooting
    }

    public static var corePanes: [BarwiseSettingsPane] {
        [.general, .menuBarLayout, .barwiseBar, .appearance, .triggersAndShortcuts]
    }

    public static var maintenancePanes: [BarwiseSettingsPane] {
        [.backupAndTroubleshooting]
    }

    public var shortcutDigit: String {
        switch self {
        case .general: return "1"
        case .menuBarLayout: return "2"
        case .barwiseBar: return "3"
        case .appearance: return "4"
        case .triggersAndShortcuts: return "5"
        case .backupAndTroubleshooting: return "6"
        }
    }
}

/// One searchable entry in Barwise Settings, enabling instant cross-pane navigation from the sidebar search field.
public struct SettingsSearchItem: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var pane: BarwiseSettingsPane
    public var title: String
    public var subtitle: String
    public var keywords: [String]

    public init(
        id: String,
        pane: BarwiseSettingsPane,
        title: String,
        subtitle: String,
        keywords: [String]
    ) {
        self.id = id
        self.pane = pane
        self.title = title
        self.subtitle = subtitle
        self.keywords = keywords
    }
}

/// Deterministic, host-testable cross-pane Settings search catalog.
public enum SettingsSearchCatalog {
    public static let allItems: [SettingsSearchItem] = [
        // General
        SettingsSearchItem(
            id: "general.startup",
            pane: .general,
            title: "Launch Barwise at Login",
            subtitle: "Start Barwise automatically when you sign in to macOS",
            keywords: ["startup", "login", "boot", "launch", "auto start", "smappservice"]
        ),
        SettingsSearchItem(
            id: "general.menubaricon",
            pane: .general,
            title: "Hide Barwise Icon from Menu Bar",
            subtitle: "Hide Barwise's own status icon and use empty-space right-click for the menu",
            keywords: ["hide", "icon", "barwise icon", "menu bar icon", "status item", "anchor", "stealth", "right-click"]
        ),
        SettingsSearchItem(
            id: "general.permissions",
            pane: .general,
            title: "Permissions & Setup Assistant",
            subtitle: "Accessibility and macOS 27 menu bar preference file access",
            keywords: ["accessibility", "plist", "controlcenter", "permission", "privacy", "onboarding", "setup", "degraded"]
        ),
        SettingsSearchItem(
            id: "general.presentation",
            pane: .general,
            title: "Presentation Mode",
            subtitle: "Auto-enable during display mirroring or Screen Sharing",
            keywords: ["presentation", "clean mode", "screen share", "mirroring", "projector", "pause"]
        ),
        SettingsSearchItem(
            id: "general.updates",
            pane: .general,
            title: "Software Updates",
            subtitle: "Check for Barwise updates and configure automatic update downloads",
            keywords: ["update", "updates", "sparkle", "version", "release", "upgrade", "automatic", "download"]
        ),

        // Menu Bar Layout
        SettingsSearchItem(
            id: "layout.sections",
            pane: .menuBarLayout,
            title: "Visible, Hidden & Always Hidden",
            subtitle: "Drag apps and system controls between sections or reorder top bar",
            keywords: ["hide", "visible", "always hidden", "apps", "wifi", "bluetooth", "spotlight", "clock", "frontmost", "reorder", "drag"]
        ),
        SettingsSearchItem(
            id: "layout.separators",
            pane: .menuBarLayout,
            title: "Passive Visual Separators",
            subtitle: "Hairline, dot, slash, and blank spacer dividers",
            keywords: ["separator", "divider", "spacer", "hairline", "dot", "slash", "gap"]
        ),
        SettingsSearchItem(
            id: "layout.finetune",
            pane: .menuBarLayout,
            title: "Fine-Tune Individual Menu Bar Slots",
            subtitle: "Reorder individual icons inside multi-icon apps",
            keywords: ["multi-icon", "slot", "stats", "position", "fine tune", "order"]
        ),
        SettingsSearchItem(
            id: "layout.displays",
            pane: .menuBarLayout,
            title: "New App Default & Per-Display Reveal Mode",
            subtitle: "Choose Barwise Bar vs. Inline Expand per connected monitor",
            keywords: ["display", "monitor", "inline expand", "notch", "new app", "auto-tuck", "reveal mode"]
        ),

        // Barwise Bar
        SettingsSearchItem(
            id: "bar.position",
            pane: .barwiseBar,
            title: "Barwise Bar Position & Auto-Hide",
            subtitle: "Under Icon, Under Notch, Right Edge, At Cursor, and auto-hide delay",
            keywords: ["position", "notch", "cursor", "auto-hide", "pointer leave", "timer", "manual", "panel", "floating", "preview"]
        ),
        SettingsSearchItem(
            id: "bar.density",
            pane: .barwiseBar,
            title: "Icon Size, Labels & Padding",
            subtitle: "Customize Barwise Bar icon size, app labels, and horizontal/vertical padding",
            keywords: ["icon size", "labels", "padding", "width", "height", "compact", "dense"]
        ),
        SettingsSearchItem(
            id: "bar.spacing",
            pane: .barwiseBar,
            title: "Barwise Bar Item Spacing",
            subtitle: "Match Menu Bar or configure independent horizontal tile spacing",
            keywords: ["spacing", "hover highlight", "tiny", "small", "wide", "tile", "independent"]
        ),
        SettingsSearchItem(
            id: "bar.theme",
            pane: .barwiseBar,
            title: "Barwise Bar Surface, Text Color & Brightness",
            subtitle: "Match Menu Bar or customize fill, custom text/symbol color, and icon brightness",
            keywords: ["bar theme", "liquid glass", "border", "corner radius", "dark mode", "light mode", "text color", "brightness", "dim", "dimming", "contrast", "icon brightness", "foreground"]
        ),

        // Appearance
        SettingsSearchItem(
            id: "appearance.presets",
            pane: .appearance,
            title: "Menu Bar Themes & Presets",
            subtitle: "Clear Glass, Frosted, Notch Stealth Black, Split Pills, Soft Gradient, Minimal Hairline",
            keywords: ["theme", "preset", "glass", "frosted", "stealth", "black", "split pills", "gradient", "hairline", "custom theme", "reduce transparency"]
        ),
        SettingsSearchItem(
            id: "appearance.editor",
            pane: .appearance,
            title: "Light & Dark Menu Bar Style Studio",
            subtitle: "Shape, fill material, foreground brightness, tint, border, shadow, and WCAG contrast",
            keywords: ["light mode", "dark mode", "color", "tint", "opacity", "shadow", "border", "wcag", "contrast", "rounded", "full width", "brightness", "dim", "dimming", "glare", "foreground", "text"]
        ),
        SettingsSearchItem(
            id: "appearance.spacing",
            pane: .appearance,
            title: "Top Menu Bar Item Spacing",
            subtitle: "Tiny, Small, Normal, Wide, or Custom NSStatusItemSpacing (0–32 pt)",
            keywords: ["menu bar spacing", "nsstatusitemspacing", "selection padding", "relaunch", "log out", "tight", "restore original"]
        ),

        // Triggers & Shortcuts
        SettingsSearchItem(
            id: "triggers.hover",
            pane: .triggersAndShortcuts,
            title: "Hover Barwise Icon & Empty Menu Bar Space",
            subtitle: "Click or hover empty menu bar space or anchor icon with custom delays",
            keywords: ["hover", "empty space", "click", "delay", "anchor", "trigger"]
        ),
        SettingsSearchItem(
            id: "triggers.shortcuts",
            pane: .triggersAndShortcuts,
            title: "Global Keyboard Shortcuts",
            subtitle: "Toggle Reveal, Always Hidden, Quick Keyboard Search, and Presentation Mode",
            keywords: ["hotkey", "shortcut", "keyboard", "quick search", "conflict", "reset shortcuts"]
        ),

        // Backup & Troubleshooting
        SettingsSearchItem(
            id: "backup.json",
            pane: .backupAndTroubleshooting,
            title: "Export & Import Backup (.barwise.json)",
            subtitle: "Preview and restore Full Config or Themes Only backups",
            keywords: ["backup", "export", "import", "json", "restore", "migrate", "sync"]
        ),
        SettingsSearchItem(
            id: "backup.safety",
            pane: .backupAndTroubleshooting,
            title: "Crash-Recovery Journal & Emergency Restore All",
            subtitle: "Inspect active recovery journal or restore every hidden menu bar item",
            keywords: ["emergency", "panic", "restore all", "journal", "crash", "recovery", "wal"]
        ),
        SettingsSearchItem(
            id: "backup.diagnostics",
            pane: .backupAndTroubleshooting,
            title: "Diagnostics, Logs & Developer Probes",
            subtitle: "Export Diagnostic Report, rebuild AX cache, re-sync MenuBarAgent, VM probes",
            keywords: ["diagnostic", "log", "support", "report", "resync", "menubaragent", "probe", "uniffi", "overlay hud", "cache"]
        ),
    ]

    /// Returns ranked matching settings items for `query`, or an empty list when `query` is blank.
    public static func search(_ query: String) -> [SettingsSearchItem] {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !tokens.isEmpty else { return [] }

        let scored: [(item: SettingsSearchItem, score: Int)] = allItems.compactMap { item in
            let titleLower = item.title.lowercased()
            let subtitleLower = item.subtitle.lowercased()
            let paneLower = item.pane.title.lowercased()
            let keywordsLower = item.keywords.map { $0.lowercased() }

            var totalScore = 0
            for token in tokens {
                if titleLower.contains(token) {
                    totalScore += (titleLower.hasPrefix(token) ? 30 : 20)
                } else if keywordsLower.contains(where: { $0.contains(token) }) {
                    totalScore += 14
                } else if paneLower.contains(token) {
                    totalScore += 10
                } else if subtitleLower.contains(token) {
                    totalScore += 8
                } else {
                    return nil
                }
            }
            return (item, totalScore)
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                return lhs.item.title < rhs.item.title
            }
            .map(\.item)
    }
}
