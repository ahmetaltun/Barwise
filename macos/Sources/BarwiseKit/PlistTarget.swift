import Foundation

/// One of the two system menu bar plists Barwise reads (read-only) in Phase 0.
public enum MenuBarPlistTarget: String, CaseIterable, Sendable, Identifiable, Codable {
    case controlCenter
    case menuBarLayout

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .controlCenter:
            return "Control Center tracked applications"
        case .menuBarLayout:
            return "Menu bar layout"
        }
    }

    public var fileName: String {
        switch self {
        case .controlCenter:
            return "group.com.apple.controlcenter.plist"
        case .menuBarLayout:
            return "com.apple.MenuBar.plist"
        }
    }

    /// Directory relative to the user home directory.
    public var relativeDirectoryPath: String {
        switch self {
        case .controlCenter:
            return "Library/Group Containers/group.com.apple.controlcenter/Library/Preferences"
        case .menuBarLayout:
            return "Library/Group Containers/com.apple.MenuBar/Library/Preferences"
        }
    }

    /// The top-level key Phase 0 expects to find in this plist.
    public var expectedKey: String {
        switch self {
        case .controlCenter:
            return "trackedApplications"
        case .menuBarLayout:
            return "TrailingItemPreferredPositions"
        }
    }

    /// `UserDefaults` key under which the security-scoped bookmark is stored.
    public var bookmarkKey: String {
        switch self {
        case .controlCenter:
            return "barwise.bookmark.controlCenter"
        case .menuBarLayout:
            return "barwise.bookmark.menuBarLayout"
        }
    }

    /// Canonical relative path suffix expected for this plist target inside `~/Library/Group Containers`.
    public var expectedPathSuffix: String {
        "/\(relativeDirectoryPath)/\(fileName)"
    }

    /// Validates both the exact filename and its macOS 27 `Group Containers` directory location so
    /// accidental copies on Desktop or Downloads cannot be mistakenly granted.
    public func matches(url: URL) -> Bool {
        guard url.lastPathComponent == fileName else {
            return false
        }
        let standardized = url.standardizedFileURL.path
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        return standardized.hasSuffix(expectedPathSuffix) || resolved.hasSuffix(expectedPathSuffix)
    }
}
