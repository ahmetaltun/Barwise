import Foundation

/// A required macOS 27 permission that is currently missing or revoked (`4.1`).
public enum MissingPermission: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case accessibility
    case controlCenterPlist
    case menuBarLayoutPlist

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .accessibility:
            return "Accessibility"
        case .controlCenterPlist:
            return "Control Center Menu Bar File"
        case .menuBarLayoutPlist:
            return "Menu Bar Layout File"
        }
    }

    public var shortName: String {
        switch self {
        case .accessibility:
            return "Accessibility"
        case .controlCenterPlist:
            return "controlcenter.plist"
        case .menuBarLayoutPlist:
            return "MenuBar.plist"
        }
    }

    public var impactSummary: String {
        switch self {
        case .accessibility:
            return "Needed for menu mirroring, empty-space triggers, ⌘-drag, and content-hugging Split Pills."
        case .controlCenterPlist:
            return "Needed to hide and reveal third-party menu bar apps."
        case .menuBarLayoutPlist:
            return "Needed to reorder menu bar icons without moving the mouse cursor."
        }
    }
}

/// Immutable snapshot of Barwise's permission & onboarding health (`4.1`).
///
/// Supports partial Degraded Mode: missing one permission degrades only the capabilities
/// that depend on it while unaffected features (such as menu bar overlays) keep working.
public struct PermissionHealthSnapshot: Equatable, Sendable {
    public var isAccessibilityGranted: Bool
    public var hasControlCenterPlistAccess: Bool
    public var hasMenuBarLayoutPlistAccess: Bool
    public var hasCompletedOnboarding: Bool

    public init(
        isAccessibilityGranted: Bool,
        hasControlCenterPlistAccess: Bool,
        hasMenuBarLayoutPlistAccess: Bool,
        hasCompletedOnboarding: Bool
    ) {
        self.isAccessibilityGranted = isAccessibilityGranted
        self.hasControlCenterPlistAccess = hasControlCenterPlistAccess
        self.hasMenuBarLayoutPlistAccess = hasMenuBarLayoutPlistAccess
        self.hasCompletedOnboarding = hasCompletedOnboarding
    }

    public var missingPermissions: [MissingPermission] {
        var missing: [MissingPermission] = []
        if !isAccessibilityGranted {
            missing.append(.accessibility)
        }
        if !hasControlCenterPlistAccess {
            missing.append(.controlCenterPlist)
        }
        if !hasMenuBarLayoutPlistAccess {
            missing.append(.menuBarLayoutPlist)
        }
        return missing
    }

    public var isHealthy: Bool {
        missingPermissions.isEmpty
    }

    public var isDegraded: Bool {
        !isHealthy
    }

    public var grantedCount: Int {
        3 - missingPermissions.count
    }

    /// Hiding third-party apps works as long as `group.com.apple.controlcenter.plist` access is granted.
    public var canHideItems: Bool {
        hasControlCenterPlistAccess
    }

    /// Reordering menu bar slots works as long as `com.apple.MenuBar.plist` access is granted.
    public var canReorderItems: Bool {
        hasMenuBarLayoutPlistAccess
    }

    /// AX menu mirroring, empty-space triggers, ⌘-drag, and Split Pill content bounds require Accessibility.
    public var canUseAccessibilityFeatures: Bool {
        isAccessibilityGranted
    }

    /// Auto-show Setup Assistant strictly on first launch when any required permission is missing.
    public var shouldAutoPresentOnboardingOnLaunch: Bool {
        !hasCompletedOnboarding && isDegraded
    }

    public var degradedBannerTitle: String {
        let count = missingPermissions.count
        if count == 0 {
            return "All Permissions Active"
        }
        if count == 1, let only = missingPermissions.first {
            return "Degraded Mode — \(only.displayName) Needed"
        }
        return "Degraded Mode — \(count) Permissions Needed"
    }

    public var degradedBannerDetail: String {
        guard isDegraded else {
            return "Accessibility and both macOS 27 menu bar files are connected."
        }
        let missingNames = missingPermissions.map(\.shortName).joined(separator: ", ")
        var stillWorking: [String] = ["menu bar visual styling"]
        if canHideItems {
            stillWorking.append("hiding apps")
        }
        if canReorderItems {
            stillWorking.append("reordering slots")
        }
        if canUseAccessibilityFeatures {
            stillWorking.append("menu mirroring")
        }
        return "Missing: \(missingNames). Unaffected features (\(stillWorking.joined(separator: ", "))) continue working."
    }

    public var menuActionTitle: String {
        let count = missingPermissions.count
        if count == 1, let only = missingPermissions.first {
            return "⚠ Grant \(only.displayName) — Setup Assistant..."
        }
        return "⚠ Permissions Needed (\(count)) — Setup Assistant..."
    }
}

/// Pure `@MainActor` coordinator tracking onboarding completion and partial Degraded Mode (`4.1`).
@MainActor
public final class PermissionHealthCoordinator {
    private let accessibility: any AccessibilityClient
    private let fileAccess: any FileAccessProviding
    private var onboardingStore: any OnboardingStateStoring

    public private(set) var snapshot: PermissionHealthSnapshot
    public var onHealthChanged: ((PermissionHealthSnapshot) -> Void)?

    public init(
        accessibility: any AccessibilityClient,
        fileAccess: any FileAccessProviding,
        onboardingStore: any OnboardingStateStoring
    ) {
        self.accessibility = accessibility
        self.fileAccess = fileAccess
        self.onboardingStore = onboardingStore
        self.snapshot = PermissionHealthSnapshot(
            isAccessibilityGranted: accessibility.isTrusted(prompt: false),
            hasControlCenterPlistAccess: fileAccess.hasBookmark(for: .controlCenter),
            hasMenuBarLayoutPlistAccess: fileAccess.hasBookmark(for: .menuBarLayout),
            hasCompletedOnboarding: onboardingStore.hasCompletedOnboarding
        )
    }

    /// Re-evaluates all permission grants and fires `onHealthChanged` if anything changed.
    @discardableResult
    public func refresh() -> PermissionHealthSnapshot {
        let next = PermissionHealthSnapshot(
            isAccessibilityGranted: accessibility.isTrusted(prompt: false),
            hasControlCenterPlistAccess: fileAccess.hasBookmark(for: .controlCenter),
            hasMenuBarLayoutPlistAccess: fileAccess.hasBookmark(for: .menuBarLayout),
            hasCompletedOnboarding: onboardingStore.hasCompletedOnboarding
        )
        let changed = (next != snapshot)
        snapshot = next
        if changed {
            onHealthChanged?(next)
        }
        return next
    }

    /// Marks the Setup Assistant as completed or dismissed so it will not auto-popup on future launches.
    public func markOnboardingCompleted() {
        onboardingStore.hasCompletedOnboarding = true
        _ = refresh()
    }

    /// Resets the onboarding completion flag (used when testing or explicitly resetting setup state).
    public func resetOnboardingCompletion() {
        onboardingStore.hasCompletedOnboarding = false
        _ = refresh()
    }
}
