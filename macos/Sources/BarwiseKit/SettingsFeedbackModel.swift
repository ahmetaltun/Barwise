import Foundation

/// Visual severity for dismissible Settings feedback notices.
public enum SettingsToastSeverity: String, Equatable, Hashable, Sendable {
    case info
    case success
    case warning
    case error
}

/// Optional recovery action attached to a Settings feedback notice.
public enum SettingsToastAction: Equatable, Hashable, Sendable {
    case openSetupAssistant
    case openAppearanceSettings
    case openDisplayAccessibilitySettings
    case resumeBarwise
    case retryRefresh
}

/// A single dismissible, actionable notice displayed in Barwise Settings without being wiped
/// by background coordinator refreshes.
public struct SettingsToast: Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var key: String
    public var severity: SettingsToastSeverity
    public var title: String
    public var detail: String?
    public var technicalDetail: String?
    public var actionTitle: String?
    public var action: SettingsToastAction?

    public init(
        id: UUID = UUID(),
        key: String,
        severity: SettingsToastSeverity,
        title: String,
        detail: String? = nil,
        technicalDetail: String? = nil,
        actionTitle: String? = nil,
        action: SettingsToastAction? = nil
    ) {
        self.id = id
        self.key = key
        self.severity = severity
        self.title = title
        self.detail = detail
        self.technicalDetail = technicalDetail
        self.actionTitle = actionTitle
        self.action = action
    }
}

/// Pure, host-testable queue managing transient user feedback & errors in Settings.
///
/// Guarantees:
/// - Background coordinator syncs never clobber user-action errors (like export or login-item errors).
/// - Every notice can be explicitly dismissed by the user.
/// - Updating a notice with the same `key` replaces it in place without stacking duplicates.
public struct SettingsFeedbackQueue: Equatable, Sendable {
    public private(set) var items: [SettingsToast] = []
    public let maxVisible: Int

    public init(maxVisible: Int = 3) {
        self.maxVisible = max(1, maxVisible)
    }

    public mutating func post(_ toast: SettingsToast) {
        if let idx = items.firstIndex(where: { $0.key == toast.key }) {
            let existingID = items[idx].id
            var updated = toast
            updated.id = existingID
            items[idx] = updated
        } else {
            items.insert(toast, at: 0)
            if items.count > maxVisible {
                items = Array(items.prefix(maxVisible))
            }
        }
    }

    public mutating func dismiss(id: UUID) {
        items.removeAll { $0.id == id }
    }

    public mutating func dismiss(key: String) {
        items.removeAll { $0.key == key }
    }

    public mutating func clearAll() {
        items.removeAll()
    }
}
