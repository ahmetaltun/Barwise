import Foundation

/// Immutable snapshot of software update state surfaced in Barwise Settings and menus.
public struct UpdateStatusSnapshot: Equatable, Sendable {
    public var currentVersion: String
    public var currentBuild: String
    public var feedURLString: String?
    public var isConfigured: Bool
    public var canCheckForUpdates: Bool
    public var automaticallyChecksForUpdates: Bool
    public var automaticallyDownloadsUpdates: Bool
    public var lastUpdateCheckDate: Date?
    public var statusNote: String?

    public init(
        currentVersion: String,
        currentBuild: String,
        feedURLString: String? = nil,
        isConfigured: Bool,
        canCheckForUpdates: Bool,
        automaticallyChecksForUpdates: Bool,
        automaticallyDownloadsUpdates: Bool,
        lastUpdateCheckDate: Date? = nil,
        statusNote: String? = nil
    ) {
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
        self.feedURLString = feedURLString
        self.isConfigured = isConfigured
        self.canCheckForUpdates = canCheckForUpdates
        self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        self.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates
        self.lastUpdateCheckDate = lastUpdateCheckDate
        self.statusNote = statusNote
    }

    public var versionSummary: String {
        if currentBuild.isEmpty {
            return "v\(currentVersion)"
        }
        return "v\(currentVersion) (\(currentBuild))"
    }
}

/// Pure, host-testable validator for Sparkle `Info.plist` update configuration.
public enum UpdateConfigurationValidator {
    public enum ValidationResult: Equatable, Sendable {
        case valid(feedURL: URL, publicKeyBase64: String)
        case invalid(reason: String)

        public var isValid: Bool {
            if case .valid = self { return true }
            return false
        }
    }

    /// Validates `SUFeedURL` (strict HTTPS URL) and `SUPublicEDKey` (valid base64-encoded 32-byte Ed25519 key).
    public static func validate(feedURLString: String?, publicEDKey: String?) -> ValidationResult {
        let trimmedFeed = (feedURLString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFeed.isEmpty,
              let url = URL(string: trimmedFeed),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty
        else {
            return .invalid(reason: "Automatic updates require a valid HTTPS SUFeedURL in Info.plist.")
        }

        let trimmedKey = (publicEDKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return .invalid(reason: "Automatic updates are disabled in this build because SUPublicEDKey is not configured in Info.plist.")
        }

        guard let decoded = Data(base64Encoded: trimmedKey), decoded.count == 32 else {
            return .invalid(reason: "SUPublicEDKey in Info.plist is not a valid base64-encoded 32-byte Ed25519 public key.")
        }

        return .valid(feedURL: url, publicKeyBase64: trimmedKey)
    }
}

/// Protocol boundary for Sparkle software updates so `BarwiseKit` and unit tests remain Sparkle-free.
@MainActor
public protocol UpdateChecking: AnyObject {
    var snapshot: UpdateStatusSnapshot { get }
    var onSnapshotChanged: ((UpdateStatusSnapshot) -> Void)? { get set }

    func checkForUpdates()
    func setAutomaticallyChecksForUpdates(_ enabled: Bool)
    func setAutomaticallyDownloadsUpdates(_ enabled: Bool)
}
