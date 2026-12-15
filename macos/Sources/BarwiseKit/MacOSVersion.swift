import Foundation

/// Structured macOS semantic version for deterministic OS-gated behavior and host unit testing.
public struct MacOSVersion: Equatable, Hashable, Comparable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public static func < (lhs: MacOSVersion, rhs: MacOSVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    /// `true` on macOS 27.3 and later, where Apple split Accessibility into assistive-only
    /// *Accessibility* and *System & App Protection Override* (with `AXVisualSupportAgent`).
    public var isMacOS27_3OrLater: Bool {
        (major, minor) >= (27, 3)
    }

    public var displayString: String {
        patch == 0 ? "\(major).\(minor)" : "\(major).\(minor).\(patch)"
    }

    /// Reads the live host/guest macOS version via `ProcessInfo`.
    public static var current: MacOSVersion {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return MacOSVersion(major: v.majorVersion, minor: v.minorVersion, patch: v.patchVersion)
    }
}
