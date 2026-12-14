import AppKit
import BarwiseKit
import Foundation
import os

/// AppKit observer tracking macOS Light/Dark mode transitions, Reduce Transparency,
/// display configuration changes, and active Space switches (`3.2` / `C4` / `C8`).
final class SystemAppearanceObserver: AppearanceObserving, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.barwise.app", category: "appearance")
    private let lock = NSLock()

    private var distributedTokens: [NSObjectProtocol] = []
    private var workspaceTokens: [NSObjectProtocol] = []
    private var appTokens: [NSObjectProtocol] = []
    private var appearanceObservation: NSKeyValueObservation?

    func isDarkMode() -> Bool {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { Self.readEffectiveDarkMode() }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { Self.readEffectiveDarkMode() }
        }
    }

    func isReduceTransparencyEnabled() -> Bool {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
        }
    }

    func startObserving(
        onAppearanceChanged: @escaping @Sendable () -> Void,
        onScreensOrSpacesChanged: @escaping @Sendable () -> Void
    ) {
        stopObserving()

        let distCenter = DistributedNotificationCenter.default()
        let themeToken = distCenter.addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.logger.info("System appearance theme changed (AppleInterfaceThemeChangedNotification)")
            onAppearanceChanged()
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        let accessToken = wsCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.logger.info("Accessibility display options changed (Reduce Transparency refresh)")
            onAppearanceChanged()
        }
        let spaceToken = wsCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            onScreensOrSpacesChanged()
        }

        let screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.logger.info("Display configuration changed; recomputing menu bar overlays")
            onScreensOrSpacesChanged()
        }

        var kvo: NSKeyValueObservation?
        let installKVO: @MainActor () -> NSKeyValueObservation? = {
            NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
                onAppearanceChanged()
            }
        }
        if Thread.isMainThread {
            kvo = MainActor.assumeIsolated(installKVO)
        } else {
            kvo = DispatchQueue.main.sync { MainActor.assumeIsolated(installKVO) }
        }

        lock.lock()
        distributedTokens = [themeToken]
        workspaceTokens = [accessToken, spaceToken]
        appTokens = [screenToken]
        appearanceObservation = kvo
        lock.unlock()
    }

    func stopObserving() {
        lock.lock()
        let dist = distributedTokens
        let ws = workspaceTokens
        let app = appTokens
        let kvo = appearanceObservation
        distributedTokens = []
        workspaceTokens = []
        appTokens = []
        appearanceObservation = nil
        lock.unlock()

        kvo?.invalidate()
        let distCenter = DistributedNotificationCenter.default()
        for token in dist {
            distCenter.removeObserver(token)
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in ws {
            wsCenter.removeObserver(token)
        }
        for token in app {
            NotificationCenter.default.removeObserver(token)
        }
    }

    @MainActor
    private static func readEffectiveDarkMode() -> Bool {
        let appearance = NSApp.effectiveAppearance
        let match = appearance.bestMatch(from: [.darkAqua, .aqua])
        return match == .darkAqua
    }
}
