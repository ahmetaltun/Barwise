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

    public init(bundleID: String, pid: Int32, title: String? = nil) {
        self.bundleID = bundleID
        self.pid = pid
        self.title = title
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
