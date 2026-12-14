import AppKit
import BarwiseKit
import CoreGraphics
import Foundation
import os

/// Thin `NSWorkspace` observer feeding frontmost app and launch/termination events
/// into `FrontmostAppCoordinator`.
final class SystemWorkspaceObserver: WorkspaceObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []

    func currentFrontmostBundleID() -> String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    func startObserving(
        onFrontmostAppChanged: @escaping @Sendable (String?) -> Void,
        onAppLaunched: @escaping @Sendable (String?) -> Void,
        onAppTerminated: @escaping @Sendable (String?) -> Void
    ) {
        stopObserving()
        let center = NSWorkspace.shared.notificationCenter

        let activateToken = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            onFrontmostAppChanged(app?.bundleIdentifier)
        }

        let launchToken = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            onAppLaunched(app?.bundleIdentifier)
        }

        let terminateToken = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            onAppTerminated(app?.bundleIdentifier)
        }

        lock.lock()
        tokens = [activateToken, launchToken, terminateToken]
        lock.unlock()
    }

    func stopObserving() {
        lock.lock()
        let current = tokens
        tokens = []
        lock.unlock()

        let center = NSWorkspace.shared.notificationCenter
        for token in current {
            center.removeObserver(token)
        }
    }
}

/// Detects display mirroring (`CGDisplayIsInMirrorSet`) and active macOS Screen Sharing
/// sessions without requiring Screen Recording permission (`P0-5`, `ADR-010`).
final class SystemPresentationSignalProvider: PresentationSignalProvider, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.barwise.app", category: "presentation")
    private let lock = NSLock()
    private var screenObserver: NSObjectProtocol?
    private var lastReportedState: Bool = false
    private var onSignalChanged: (@Sendable (Bool) -> Void)?

    func isPresentationSignalActive() -> Bool {
        isAnyDisplayMirrored() || isScreenSharingSessionActive()
    }

    func startObserving(onSignalChanged: @escaping @Sendable (Bool) -> Void) {
        stopObserving()

        let initial = isPresentationSignalActive()
        lock.lock()
        self.onSignalChanged = onSignalChanged
        self.lastReportedState = initial
        lock.unlock()

        let token = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reevaluate()
        }

        lock.lock()
        screenObserver = token
        lock.unlock()
    }

    func stopObserving() {
        lock.lock()
        let token = screenObserver
        screenObserver = nil
        onSignalChanged = nil
        lock.unlock()

        if let token {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func reevaluate() {
        let active = isPresentationSignalActive()
        lock.lock()
        let changed = (active != lastReportedState)
        lastReportedState = active
        let callback = onSignalChanged
        lock.unlock()

        if changed {
            logger.info("Auto-presentation signal changed: \(active, privacy: .public)")
            callback?(active)
        }
    }

    private func isAnyDisplayMirrored() -> Bool {
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return false
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        guard CGGetActiveDisplayList(displayCount, &displays, &displayCount) == .success else {
            return false
        }
        return displays.prefix(Int(displayCount)).contains { CGDisplayIsInMirrorSet($0) != 0 }
    }

    private func isScreenSharingSessionActive() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        // Check standard Quartz session keys indicating remote screen sharing/VNC control
        if let remote = session["kCGSSessionOnConsoleKey"] as? Bool, remote == false {
            return true
        }
        if let shared = session["CGSSessionScreenIsShared"] as? Bool, shared == true {
            return true
        }
        return false
    }
}
