import Foundation

/// A required macOS 27 permission that is currently missing or revoked (`4.1`).
public enum MissingPermission: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case accessibility
    case controlCenterPlist
    case menuBarLayoutPlist

    public var id: String { rawValue }

    public var displayName: String {
        displayName(for: MacOSVersion(major: 27, minor: 0))
    }

    public func displayName(for osVersion: MacOSVersion) -> String {
        switch self {
        case .accessibility:
            return osVersion.isMacOS27_3OrLater
                ? "System & App Protection Override"
                : "Accessibility"
        case .controlCenterPlist:
            return "Control Center Menu Bar File"
        case .menuBarLayoutPlist:
            return "Menu Bar Layout File"
        }
    }

    public var shortName: String {
        shortName(for: MacOSVersion(major: 27, minor: 0))
    }

    public func shortName(for osVersion: MacOSVersion) -> String {
        switch self {
        case .accessibility:
            return osVersion.isMacOS27_3OrLater
                ? "Protection Override"
                : "Accessibility"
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
    public var accessibilityTrustState: AccessibilityTrustState
    public var hasControlCenterPlistAccess: Bool
    public var hasMenuBarLayoutPlistAccess: Bool
    public var hasCompletedOnboarding: Bool
    public var macOSVersion: MacOSVersion

    public init(
        isAccessibilityGranted: Bool,
        hasControlCenterPlistAccess: Bool,
        hasMenuBarLayoutPlistAccess: Bool,
        hasCompletedOnboarding: Bool,
        accessibilityTrustState: AccessibilityTrustState? = nil,
        macOSVersion: MacOSVersion = MacOSVersion(major: 27, minor: 0)
    ) {
        let resolved = accessibilityTrustState ?? (isAccessibilityGranted ? .fullOverride : .missing)
        self.accessibilityTrustState = resolved
        self.isAccessibilityGranted = resolved.isGranted
        self.hasControlCenterPlistAccess = hasControlCenterPlistAccess
        self.hasMenuBarLayoutPlistAccess = hasMenuBarLayoutPlistAccess
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.macOSVersion = macOSVersion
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

    /// `true` when macOS 27.3+ "Choose Apps" scoped access omits `MenuBarAgent` or target menu bar apps (`M-028`).
    public var isPartiallyScopedAccessibility: Bool {
        accessibilityTrustState.isPartiallyScoped
    }

    public var isHealthy: Bool {
        missingPermissions.isEmpty && !isPartiallyScopedAccessibility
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
            if isPartiallyScopedAccessibility {
                return macOSVersion.isMacOS27_3OrLater
                    ? "Limited Protection Override — Choose 'Override System Protections'"
                    : "Limited Accessibility Scope Detected"
            }
            return "All Permissions Active"
        }
        if count == 1, let only = missingPermissions.first {
            return "Degraded Mode — \(only.displayName(for: macOSVersion)) Needed"
        }
        return "Degraded Mode — \(count) Permissions Needed"
    }

    public var degradedBannerDetail: String {
        guard isDegraded else {
            let axName = MissingPermission.accessibility.displayName(for: macOSVersion)
            return "\(axName) and both macOS 27 menu bar files are connected."
        }
        if missingPermissions.isEmpty,
           case .scopedPartial(let menuBarAgentAttached, let deniedBundleIDs, _) = accessibilityTrustState
        {
            var gaps: [String] = []
            if !menuBarAgentAttached {
                gaps.append("MenuBarAgent layout observation is blocked")
            }
            if !deniedBundleIDs.isEmpty {
                gaps.append("\(deniedBundleIDs.count) menu bar app(s) denied AX access")
            }
            let detail = gaps.isEmpty ? "Some menu bar targets are restricted" : gaps.joined(separator: "; ")
            if macOSVersion.isMacOS27_3OrLater {
                return "\(detail). In System Settings → Privacy & Security → System & App Protection Override, remove and re-add Barwise choosing 'Override System Protections' instead of 'Choose Apps'."
            }
            return "\(detail). Re-enable full Accessibility permission for Barwise in System Settings."
        }
        let missingNames = missingPermissions
            .map { $0.shortName(for: macOSVersion) }
            .joined(separator: ", ")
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
        if count == 0 && isPartiallyScopedAccessibility {
            return "⚠ Limited Protection Override — Setup Assistant..."
        }
        if count == 1, let only = missingPermissions.first {
            return "⚠ Grant \(only.displayName(for: macOSVersion)) — Setup Assistant..."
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
    public let macOSVersion: MacOSVersion

    public private(set) var snapshot: PermissionHealthSnapshot
    public var onHealthChanged: ((PermissionHealthSnapshot) -> Void)?

    public init(
        accessibility: any AccessibilityClient,
        fileAccess: any FileAccessProviding,
        onboardingStore: any OnboardingStateStoring,
        macOSVersion: MacOSVersion = MacOSVersion(major: 27, minor: 0)
    ) {
        self.accessibility = accessibility
        self.fileAccess = fileAccess
        self.onboardingStore = onboardingStore
        self.macOSVersion = macOSVersion
        let diagnostics = accessibility.accessibilityDiagnostics()
        self.snapshot = PermissionHealthSnapshot(
            isAccessibilityGranted: diagnostics.isGloballyTrusted,
            hasControlCenterPlistAccess: fileAccess.hasBookmark(for: .controlCenter),
            hasMenuBarLayoutPlistAccess: fileAccess.hasBookmark(for: .menuBarLayout),
            hasCompletedOnboarding: onboardingStore.hasCompletedOnboarding,
            accessibilityTrustState: diagnostics.resolvedTrustState,
            macOSVersion: macOSVersion
        )
    }

    /// Re-evaluates all permission grants and fires `onHealthChanged` if anything changed.
    @discardableResult
    public func refresh() -> PermissionHealthSnapshot {
        let diagnostics = accessibility.accessibilityDiagnostics()
        let next = PermissionHealthSnapshot(
            isAccessibilityGranted: diagnostics.isGloballyTrusted,
            hasControlCenterPlistAccess: fileAccess.hasBookmark(for: .controlCenter),
            hasMenuBarLayoutPlistAccess: fileAccess.hasBookmark(for: .menuBarLayout),
            hasCompletedOnboarding: onboardingStore.hasCompletedOnboarding,
            accessibilityTrustState: diagnostics.resolvedTrustState,
            macOSVersion: macOSVersion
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
