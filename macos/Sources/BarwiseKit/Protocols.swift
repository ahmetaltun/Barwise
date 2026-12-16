import Foundation

/// Errors thrown by macOS 27 visibility / bookmark adapters.
public enum VisibilityBackendError: Error, LocalizedError, Equatable, Sendable {
    case missingFileAccess(MenuBarPlistTarget)
    case preferenceReadFailed(target: String, detail: String)
    case preferenceWriteFailed(target: String, detail: String)
    case resyncFailed(detail: String)

    public var errorDescription: String? {
        switch self {
        case .missingFileAccess(let target):
            return "Missing file access permission for \(target.fileName). Grant access via the two-file picker."
        case .preferenceReadFailed(let target, let detail):
            return "Failed to read \(target): \(detail)"
        case .preferenceWriteFailed(let target, let detail):
            return "Failed to write \(target): \(detail)"
        case .resyncFailed(let detail):
            return "Failed to re-sync MenuBarAgent: \(detail)"
        }
    }
}

/// Manages one-time `NSOpenPanel` + security-scoped bookmark grants for the two macOS 27 plists.
public protocol FileAccessProviding: Sendable {
    func hasBookmark(for target: MenuBarPlistTarget) -> Bool
    func resolveURL(for target: MenuBarPlistTarget, promptIfMissing: Bool) -> URL?
    func clearBookmarks()
}

/// Swappable backend protocol isolating macOS 27 menu bar switch & order mutations (ADR-001 / P1-14).
public protocol VisibilityBackend: Sendable {
    func readTrackedApplications() throws -> [TrackedAppEntry]
    func applyTrackedAppPatches(_ patches: [TrackedAppPatch]) throws -> TrackedPatchResult

    func readPreferredPositions() throws -> [PositionEntry]
    func applyPreferredPositionPatches(_ patches: [PositionEntry]) throws

    func readSystemControlBaseline(_ control: SystemControlId) throws -> SystemControlBaseline
    func setSystemControl(_ control: SystemControlId, visible: Bool) throws
    func restoreSystemControl(_ action: SystemControlRestoreAction) throws

    func resyncMenuBarAgent() throws
}

/// Lightweight metadata describing one status item discovered through `AXExtrasMenuBar`.
public struct AXMenuBarItemInfo: Equatable, Hashable, Sendable {
    public var bundleID: String
    public var pid: Int32
    public var title: String?
    public var itemIndex: Int
    public var autosaveName: String?
    public var accessibilityDescription: String?
    public var helpText: String?
    public var liveText: String?
    public var frame: BarwiseRect?
    public var isVisibleOnBar: Bool

    public init(
        bundleID: String,
        pid: Int32,
        title: String? = nil,
        itemIndex: Int = 0,
        autosaveName: String? = nil,
        accessibilityDescription: String? = nil,
        helpText: String? = nil,
        liveText: String? = nil,
        frame: BarwiseRect? = nil,
        isVisibleOnBar: Bool = true
    ) {
        self.bundleID = bundleID
        self.pid = pid
        self.title = title
        self.itemIndex = itemIndex
        self.autosaveName = autosaveName
        self.accessibilityDescription = accessibilityDescription
        self.helpText = helpText
        self.liveText = liveText
        self.frame = frame
        self.isVisibleOnBar = isVisibleOnBar
    }

    /// Best human-readable label for this individual status item (used for multi-item badges & tooltips).
    public var displayLabel: String? {
        for candidate in [title, accessibilityDescription, helpText, autosaveName] {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }
}

/// Magic `CGEventField.eventSourceUserData` tag attached to synthetic clicks posted by Barwise
/// so `GlobalEventTapMonitor` ignores Barwise's own HID clicks instead of re-triggering empty-space reveal.
public enum BarwiseSyntheticEventTag {
    public static let userData: Int64 = 0x4257_4953 // "BWIS"
}

/// Snapshot of a single mirrored `AXMenuItem` entry (supports nested submenus, `2.2` / `B5`).
public struct MirroredMenuEntry: Equatable, Hashable, Sendable {
    public var title: String
    public var isEnabled: Bool
    public var isSeparator: Bool
    public var markChar: String?
    public var keyEquivalent: String?
    public var keyEquivalentModifierMask: UInt?
    public var children: [MirroredMenuEntry]
    /// Zero-based index path through `AXMenu` -> `AXMenuItem` children used to invoke `AXPress`.
    public var axPath: [Int]

    public init(
        title: String,
        isEnabled: Bool = true,
        isSeparator: Bool = false,
        markChar: String? = nil,
        keyEquivalent: String? = nil,
        keyEquivalentModifierMask: UInt? = nil,
        children: [MirroredMenuEntry] = [],
        axPath: [Int]
    ) {
        self.title = title
        self.isEnabled = isEnabled
        self.isSeparator = isSeparator
        self.markChar = markChar
        self.keyEquivalent = keyEquivalent
        self.keyEquivalentModifierMask = keyEquivalentModifierMask
        self.children = children
        self.axPath = axPath
    }
}

/// Tri-state Accessibility / macOS 27.3+ System & App Protection Override trust model (`M-028`).
public enum AccessibilityTrustState: Equatable, Sendable {
    /// No Accessibility / System & App Protection Override grant.
    case missing
    /// Process is partially trusted (e.g., macOS 27.3 "Choose Apps" without `MenuBarAgent` or all apps).
    case scopedPartial(
        menuBarAgentAttached: Bool,
        deniedBundleIDs: [String],
        lastObserverErrorCode: Int32?
    )
    /// Full override / unrestricted Accessibility access with `MenuBarAgent` observer healthy.
    case fullOverride

    public var isGranted: Bool {
        switch self {
        case .missing:
            return false
        case .scopedPartial, .fullOverride:
            return true
        }
    }

    public var isPartiallyScoped: Bool {
        if case .scopedPartial = self {
            return true
        }
        return false
    }

    public var isFullOverride: Bool {
        self == .fullOverride
    }

    public var diagnosticSummary: String {
        switch self {
        case .missing:
            return "Missing"
        case .scopedPartial(let attached, let denied, let errCode):
            var parts: [String] = []
            parts.append("MenuBarAgent observer: \(attached ? "attached" : "not attached")")
            if let errCode {
                parts.append("AXError=\(errCode)")
            }
            if !denied.isEmpty {
                parts.append("denied targets=\(denied.count)")
            }
            return "Partially Scoped (\(parts.joined(separator: ", ")))"
        case .fullOverride:
            return "Full Override / Granted"
        }
    }
}

/// Live runtime diagnostics reported by `AccessibilityClient` to distinguish missing vs partial 27.3 grants.
public struct AccessibilityRuntimeDiagnostics: Equatable, Sendable {
    public var isGloballyTrusted: Bool
    public var isMenuBarAgentAttached: Bool
    public var hasAttemptedMenuBarAgentAttach: Bool
    public var lastObserverErrorCode: Int32?
    public var deniedBundleIDs: [String]

    public init(
        isGloballyTrusted: Bool,
        isMenuBarAgentAttached: Bool,
        hasAttemptedMenuBarAgentAttach: Bool = false,
        lastObserverErrorCode: Int32? = nil,
        deniedBundleIDs: [String] = []
    ) {
        self.isGloballyTrusted = isGloballyTrusted
        self.isMenuBarAgentAttached = isMenuBarAgentAttached
        self.hasAttemptedMenuBarAgentAttach = hasAttemptedMenuBarAgentAttach
        self.lastObserverErrorCode = lastObserverErrorCode
        self.deniedBundleIDs = deniedBundleIDs.sorted()
    }

    /// Resolves the canonical tri-state trust classification.
    public var resolvedTrustState: AccessibilityTrustState {
        guard isGloballyTrusted else {
            return .missing
        }
        let observerBlocked = hasAttemptedMenuBarAgentAttach
            && !isMenuBarAgentAttached
            && lastObserverErrorCode != nil
        if observerBlocked || !deniedBundleIDs.isEmpty {
            return .scopedPartial(
                menuBarAgentAttached: isMenuBarAgentAttached,
                deniedBundleIDs: deniedBundleIDs,
                lastObserverErrorCode: lastObserverErrorCode
            )
        }
        return .fullOverride
    }
}

/// Protocol wrapping `AXUIElement` observation of `MenuBarAgent` and running apps' `AXExtrasMenuBar`.
public protocol AccessibilityClient: Sendable {
    func isTrusted(prompt: Bool) -> Bool
    func visibleExtraMenuBarItems() -> [AXMenuBarItemInfo]
    func startObservingMenuBarLayout(
        onLayoutChanged: @escaping @Sendable () -> Void,
        onMenuBarAgentRestarted: @escaping @Sendable () -> Void
    )
    func stopObservingMenuBarLayout()

    // Phase 2 extensions (with safe defaults so Phase 1 mocks stay non-breaking)
    func allExtraMenuBarItems() -> [AXMenuBarItemInfo]
    func extraMenuBarItem(at point: BarwisePoint) -> AXMenuBarItemInfo?
    func frontmostAppMenuFrames() -> [BarwiseRect]
    func readMirroredMenu(bundleID: String, pid: Int32, itemIndex: Int) -> [MirroredMenuEntry]?
    func pressMirroredMenuItem(bundleID: String, pid: Int32, itemIndex: Int, axPath: [Int]) -> Bool
    func sendHIDClick(at point: BarwisePoint) -> Bool

    // Phase 4.3 macOS 27.3+ runtime diagnostics extension
    func accessibilityDiagnostics() -> AccessibilityRuntimeDiagnostics

    // Targeted live invocation verification extensions (prevents stale L-017 transient-reveal clicks)
    func menuBarLayoutGeneration() -> UInt64
    func liveExtraMenuBarItems(forBundleIDs bundleIDs: [String], preferredPID: Int32?) -> [AXMenuBarItemInfo]
    func isMenuBarItemSelected(bundleID: String, pid: Int32, itemIndex: Int) -> Bool
    func scheduleSnapshotRefresh()
    /// Live single-point AX hit-test returning `.emptySpace`, `.overAppMenu`, or `.overStatusItem`
    /// when Accessibility can inspect the exact element under `point`, or `nil` to fall back to cached geometry.
    func liveEmptySpaceCheck(at point: BarwisePoint) -> EmptySpaceHitResult?
}

public extension AccessibilityClient {
    func allExtraMenuBarItems() -> [AXMenuBarItemInfo] {
        visibleExtraMenuBarItems()
    }

    func extraMenuBarItem(at point: BarwisePoint) -> AXMenuBarItemInfo? {
        nil
    }

    func frontmostAppMenuFrames() -> [BarwiseRect] {
        []
    }

    func readMirroredMenu(bundleID: String, pid: Int32, itemIndex: Int) -> [MirroredMenuEntry]? {
        nil
    }

    func pressMirroredMenuItem(bundleID: String, pid: Int32, itemIndex: Int, axPath: [Int]) -> Bool {
        false
    }

    func sendHIDClick(at point: BarwisePoint) -> Bool {
        false
    }

    func accessibilityDiagnostics() -> AccessibilityRuntimeDiagnostics {
        let trusted = isTrusted(prompt: false)
        return AccessibilityRuntimeDiagnostics(
            isGloballyTrusted: trusted,
            isMenuBarAgentAttached: trusted
        )
    }

    func menuBarLayoutGeneration() -> UInt64 {
        0
    }

    func liveExtraMenuBarItems(forBundleIDs bundleIDs: [String], preferredPID: Int32?) -> [AXMenuBarItemInfo] {
        let bundleSet = Set(bundleIDs)
        return visibleExtraMenuBarItems().filter { item in
            if let preferredPID, preferredPID > 0, item.pid == preferredPID {
                return true
            }
            return bundleSet.contains(item.bundleID)
        }
    }

    func isMenuBarItemSelected(bundleID: String, pid: Int32, itemIndex: Int) -> Bool {
        false
    }

    func scheduleSnapshotRefresh() {}

    func liveEmptySpaceCheck(at point: BarwisePoint) -> EmptySpaceHitResult? {
        nil
    }
}

/// Protocol wrapping `CGWindowListCopyWindowInfo` for popover detection (`2.2`) and drag fallback (`2.4`).
public protocol WindowListProviding: Sendable {
    func listWindows() -> [WindowSnapshot]
}

/// Protocol wrapping `NSScreen` and Barwise anchor frame geometry in top-left display coordinates.
public protocol ScreenProviding: Sendable {
    func activeDisplayGeometry() -> DisplayMenuBarGeometry
    func displayGeometry(containing point: BarwisePoint) -> DisplayMenuBarGeometry
    func allDisplayGeometries() -> [DisplayMenuBarGeometry]
    func anchorStatusItemFrame() -> BarwiseRect?
    func currentMouseLocation() -> BarwisePoint
}

public extension ScreenProviding {
    func allDisplayGeometries() -> [DisplayMenuBarGeometry] {
        [activeDisplayGeometry()]
    }
}

/// Protocol wrapping macOS Light/Dark appearance, Reduce Transparency, display, and active-Space changes (`3.2`).
public protocol AppearanceObserving: Sendable {
    func isDarkMode() -> Bool
    func isReduceTransparencyEnabled() -> Bool
    func startObserving(
        onAppearanceChanged: @escaping @Sendable () -> Void,
        onScreensOrSpacesChanged: @escaping @Sendable () -> Void
    )
    func stopObserving()
}

/// Passive pointer/key events delivered from `CGEventTap` for empty-space triggers (`2.3`) & ⌘-drag (`2.4`).
public enum GlobalEventKind: Equatable, Hashable, Sendable {
    case mouseMoved
    case leftMouseDown
    case rightMouseDown
    case rightMouseUp
    case leftMouseDragged
    case leftMouseUp
    case escapePressed
}

public struct GlobalPointerEvent: Equatable, Sendable {
    public var kind: GlobalEventKind
    public var location: BarwisePoint
    public var commandPressed: Bool
    public var optionPressed: Bool
    public var controlPressed: Bool

    public init(
        kind: GlobalEventKind,
        location: BarwisePoint,
        commandPressed: Bool = false,
        optionPressed: Bool = false,
        controlPressed: Bool = false
    ) {
        self.kind = kind
        self.location = location
        self.commandPressed = commandPressed
        self.optionPressed = optionPressed
        self.controlPressed = controlPressed
    }
}

/// Protocol wrapping passive `CGEventTap` monitoring (`B6`, `A5`, `M-027`).
public protocol GlobalEventMonitoring: Sendable {
    func startMonitoring(onEvent: @escaping @Sendable (GlobalPointerEvent) -> Void)
    func stopMonitoring()
    func setDemand(_ demand: EventTapDemand)
    func setLocalEscapeMonitorEnabled(_ enabled: Bool)
}

public extension GlobalEventMonitoring {
    func setDemand(_ demand: EventTapDemand) {}
    func setLocalEscapeMonitorEnabled(_ enabled: Bool) {}
}

/// Live OS registration status for a single global hotkey binding.
public enum HotkeyRegistrationStatus: Equatable, Hashable, Sendable {
    case registered
    case disabled
    case conflict(osStatus: Int32)
    case invalid(String)

    public var hasProblem: Bool {
        switch self {
        case .conflict, .invalid:
            return true
        case .registered, .disabled:
            return false
        }
    }

    public var shortLabel: String {
        switch self {
        case .registered:
            return "Active"
        case .disabled:
            return "Off"
        case .conflict:
            return "Conflict"
        case .invalid:
            return "Invalid"
        }
    }

    public var detailMessage: String {
        switch self {
        case .registered:
            return "Registered with macOS and ready to use."
        case .disabled:
            return "Shortcut is turned off."
        case .conflict(let status):
            return "macOS rejected this shortcut (code \(status)) — it is likely in use by macOS or another app. Pick a different shortcut."
        case .invalid(let reason):
            return reason
        }
    }
}

/// Protocol wrapping Carbon `RegisterEventHotKey` global shortcuts (zero Input Monitoring permission).
public protocol HotkeyRegistering: Sendable {
    func registerHotkeys(
        _ bindings: [HotkeyBinding],
        onTriggered: @escaping @Sendable (HotkeyAction) -> Void
    )
    func unregisterAllHotkeys()
}

/// Protocol wrapping `NSWorkspace` frontmost app and lifecycle notifications.
public protocol WorkspaceObserver: Sendable {
    func currentFrontmostBundleID() -> String?
    func startObserving(
        onFrontmostAppChanged: @escaping @Sendable (String?) -> Void,
        onAppLaunched: @escaping @Sendable (String?) -> Void,
        onAppTerminated: @escaping @Sendable (String?) -> Void
    )
    func stopObserving()
}

/// Protocol wrapping display mirroring and macOS Screen Sharing detection (`D3` Auto-Presentation).
///
/// Strictly zero Screen Recording permission in v1.
public protocol PresentationSignalProvider: Sendable {
    func isPresentationSignalActive() -> Bool
    func startObserving(onSignalChanged: @escaping @Sendable (Bool) -> Void)
    func stopObserving()
}

/// Metadata describing a connected display for Per-Display Reveal Mode configuration (`A4`).
public struct ConnectedDisplayInfo: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { displayID }
    public var displayID: String
    public var localizedName: String
    public var widthPt: Int
    public var heightPt: Int
    public var hasNotch: Bool
    public var isMain: Bool

    public init(
        displayID: String,
        localizedName: String,
        widthPt: Int,
        heightPt: Int,
        hasNotch: Bool,
        isMain: Bool
    ) {
        self.displayID = displayID
        self.localizedName = localizedName
        self.widthPt = widthPt
        self.heightPt = heightPt
        self.hasNotch = hasNotch
        self.isMain = isMain
    }
}

/// Launch-at-Login registration state wrapping `SMAppService.mainApp` (`D6`).
public enum LoginItemStatus: Equatable, Sendable {
    case enabled
    case notRegistered
    case requiresApproval
    case unavailable(String)

    public var isEnabled: Bool {
        self == .enabled
    }

    public var displaySummary: String {
        switch self {
        case .enabled:
            return "Enabled"
        case .notRegistered:
            return "Off"
        case .requiresApproval:
            return "Needs approval in System Settings → Login Items"
        case .unavailable(let reason):
            return reason
        }
    }
}

/// Protocol abstracting `SMAppService` Launch at Login for host unit testing (`D6`).
public protocol LoginItemManaging: Sendable {
    func currentStatus() -> LoginItemStatus
    func setEnabled(_ enabled: Bool) throws -> LoginItemStatus
    func openLoginItemsSettings()
}

/// Persists whether the user has completed or dismissed first-launch onboarding (`4.1`).
public protocol OnboardingStateStoring: Sendable {
    var hasCompletedOnboarding: Bool { get set }
}

/// Protocol observing macOS sleep/wake and screen lock/unlock lifecycle transitions (`4.3`).
public protocol PowerSessionObserving: Sendable {
    func startObserving(
        onWillSleepOrLock: @escaping @Sendable () -> Void,
        onDidWakeOrUnlock: @escaping @Sendable () -> Void
    )
    func stopObserving()
}

/// Errors thrown by the macOS `ByHost/.GlobalPreferences` menu bar spacing adapter.
public enum MenuBarSpacingBackendError: Error, LocalizedError, Equatable, Sendable {
    case syncFailed(detail: String)
    case verificationMismatch(
        expectedSpacing: Int64?,
        actualSpacing: Int64?,
        expectedPadding: Int64?,
        actualPadding: Int64?
    )

    public var errorDescription: String? {
        switch self {
        case .syncFailed(let detail):
            return "Failed to synchronize macOS menu bar spacing preferences: \(detail)"
        case .verificationMismatch(
            let expectedSpacing,
            let actualSpacing,
            let expectedPadding,
            let actualPadding
        ):
            let expS = expectedSpacing.map { "\($0) pt" } ?? "unset"
            let actS = actualSpacing.map { "\($0) pt" } ?? "unset"
            let expP = expectedPadding.map { "\($0) pt" } ?? "unset"
            let actP = actualPadding.map { "\($0) pt" } ?? "unset"
            return "macOS did not retain the updated menu bar spacing (expected spacing=\(expS)/padding=\(expP), read back spacing=\(actS)/padding=\(actP)). Check available disk space or preference file permissions."
        }
    }
}

/// Protocol isolating per-host `NSGlobalDomain` (`NSStatusItemSpacing` & `NSStatusItemSelectionPadding`)
/// reads and writes so host unit tests never touch host macOS preferences (`P0-2`).
public protocol MenuBarSpacingBackend: Sendable {
    func readSystemSpacing() -> SystemSpacingSnapshot
    func applySystemSpacing(
        spacingPt: Int64?,
        selectionPaddingPt: Int64?
    ) throws -> SystemSpacingSnapshot
}
