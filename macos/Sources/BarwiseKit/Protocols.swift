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
    public var frame: BarwiseRect?
    public var isVisibleOnBar: Bool

    public init(
        bundleID: String,
        pid: Int32,
        title: String? = nil,
        itemIndex: Int = 0,
        autosaveName: String? = nil,
        accessibilityDescription: String? = nil,
        frame: BarwiseRect? = nil,
        isVisibleOnBar: Bool = true
    ) {
        self.bundleID = bundleID
        self.pid = pid
        self.title = title
        self.itemIndex = itemIndex
        self.autosaveName = autosaveName
        self.accessibilityDescription = accessibilityDescription
        self.frame = frame
        self.isVisibleOnBar = isVisibleOnBar
    }

    /// Best human-readable label for this individual status item (used for multi-item badges & tooltips).
    public var displayLabel: String? {
        for candidate in [title, accessibilityDescription, autosaveName] {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }
}

/// Snapshot of a single mirrored `AXMenuItem` entry (supports nested submenus, `2.2` / `B5`).
public struct MirroredMenuEntry: Equatable, Hashable, Sendable {
    public var title: String
    public var isEnabled: Bool
    public var isSeparator: Bool
    public var markChar: String?
    public var children: [MirroredMenuEntry]
    /// Zero-based index path through `AXMenu` -> `AXMenuItem` children used to invoke `AXPress`.
    public var axPath: [Int]

    public init(
        title: String,
        isEnabled: Bool = true,
        isSeparator: Bool = false,
        markChar: String? = nil,
        children: [MirroredMenuEntry] = [],
        axPath: [Int]
    ) {
        self.title = title
        self.isEnabled = isEnabled
        self.isSeparator = isSeparator
        self.markChar = markChar
        self.children = children
        self.axPath = axPath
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
    case leftMouseDragged
    case leftMouseUp
    case escapePressed
}

public struct GlobalPointerEvent: Equatable, Sendable {
    public var kind: GlobalEventKind
    public var location: BarwisePoint
    public var commandPressed: Bool
    public var optionPressed: Bool

    public init(
        kind: GlobalEventKind,
        location: BarwisePoint,
        commandPressed: Bool = false,
        optionPressed: Bool = false
    ) {
        self.kind = kind
        self.location = location
        self.commandPressed = commandPressed
        self.optionPressed = optionPressed
    }
}

/// Protocol wrapping passive `CGEventTap` monitoring (`B6`, `A5`).
public protocol GlobalEventMonitoring: Sendable {
    func startMonitoring(onEvent: @escaping @Sendable (GlobalPointerEvent) -> Void)
    func stopMonitoring()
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
