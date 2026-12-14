import AppKit
import ApplicationServices
import BarwiseKit
import Foundation
import os

/// Thin macOS 27 Accessibility (`AXUIElement`) adapter (`L-003`, `L-004`):
/// - Checks/prompts Accessibility permission (`AXIsProcessTrustedWithOptions`).
/// - Subscribes to `kAXLayoutChangedNotification` on `MenuBarAgent`'s application element.
/// - Watches `MenuBarAgent`'s PID with `DispatchSourceProcess` to reattach after restarts.
/// - Queries running apps' `AXExtrasMenuBar` items for stall detection & discovery.
final class AccessibilityBridge: AccessibilityClient, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.barwise.app", category: "accessibility")
    private let lock = NSLock()

    private var axObserver: AXObserver?
    private var observedMenuBarAgentPID: pid_t?
    private var processExitSource: DispatchSourceProcess?
    private var trustPollTimer: DispatchSourceTimer?
    private var onLayoutChangedCallback: (@Sendable () -> Void)?
    private var onRestartedCallback: (@Sendable () -> Void)?
    private var isObserving = false

    func isTrusted(prompt: Bool) -> Bool {
        let trusted: Bool
        if prompt {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            trusted = AXIsProcessTrustedWithOptions(options)
        } else {
            trusted = AXIsProcessTrusted()
        }
        if trusted {
            DispatchQueue.main.async { [weak self] in
                self?.attachIfObservingAndDetachedOnMain()
            }
        }
        return trusted
    }

    func visibleExtraMenuBarItems() -> [AXMenuBarItemInfo] {
        guard AXIsProcessTrusted() else {
            return []
        }

        var results: [AXMenuBarItemInfo] = []
        for app in NSWorkspace.shared.runningApplications {
            guard !app.isTerminated, let bundleID = app.bundleIdentifier else {
                continue
            }
            let pid = app.processIdentifier
            let appElement = AXUIElementCreateApplication(pid)

            var extrasRef: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(
                appElement,
                "AXExtrasMenuBar" as CFString,
                &extrasRef
            )
            guard err == .success, let extrasRef else { continue }
            guard CFGetTypeID(extrasRef) == AXUIElementGetTypeID() else { continue }
            let extrasBar = unsafeDowncast(extrasRef, to: AXUIElement.self)

            var childrenRef: CFTypeRef?
            let childErr = AXUIElementCopyAttributeValue(
                extrasBar,
                kAXChildrenAttribute as CFString,
                &childrenRef
            )
            guard childErr == .success, let children = childrenRef as? [AXUIElement] else {
                continue
            }

            for child in children {
                var sizeValue: CFTypeRef?
                let sizeErr = AXUIElementCopyAttributeValue(
                    child,
                    kAXSizeAttribute as CFString,
                    &sizeValue
                )
                var size = CGSize.zero
                if sizeErr == .success,
                   let sizeValue,
                   CFGetTypeID(sizeValue) == AXValueGetTypeID() {
                    let axVal = unsafeDowncast(sizeValue, to: AXValue.self)
                    AXValueGetValue(axVal, .cgSize, &size)
                }

                // Items hidden via trackedApplications typically report zero width or disappear
                // from the active rendered bar; only report drawn items with positive geometry.
                guard size.width > 0 && size.height > 0 else { continue }

                var titleRef: CFTypeRef?
                let titleErr = AXUIElementCopyAttributeValue(
                    child,
                    kAXTitleAttribute as CFString,
                    &titleRef
                )
                let title = (titleErr == .success) ? (titleRef as? String) : nil

                results.append(AXMenuBarItemInfo(bundleID: bundleID, pid: pid, title: title))
            }
        }
        return results
    }

    func startObservingMenuBarLayout(
        onLayoutChanged: @escaping @Sendable () -> Void,
        onMenuBarAgentRestarted: @escaping @Sendable () -> Void
    ) {
        lock.lock()
        onLayoutChangedCallback = onLayoutChanged
        onRestartedCallback = onMenuBarAgentRestarted
        isObserving = true
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.attachToMenuBarAgentOnMain()
        }
    }

    func stopObservingMenuBarLayout() {
        lock.lock()
        isObserving = false
        onLayoutChangedCallback = nil
        onRestartedCallback = nil
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.detachOnMain()
        }
    }

    // MARK: - Main-RunLoop AXObserver & PID Watcher

    private func attachToMenuBarAgentOnMain() {
        lock.lock()
        let active = isObserving
        lock.unlock()
        guard active else {
            detachOnMain()
            return
        }

        guard AXIsProcessTrusted() else {
            detachOnMain()
            logger.info("Accessibility permission not granted yet; waiting for grant to attach MenuBarAgent AXObserver")
            scheduleTrustPollOnMain()
            return
        }
        cancelTrustPollOnMain()

        guard let pid = findMenuBarAgentPID() else {
            detachOnMain()
            logger.warning("MenuBarAgent PID not found; retrying in 1.5s")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.attachToMenuBarAgentOnMain()
            }
            return
        }

        // Already attached to this live MenuBarAgent PID; avoid redundant detach/reattach churn.
        if axObserver != nil && observedMenuBarAgentPID == pid {
            return
        }

        detachOnMain()

        var observer: AXObserver?
        let createErr = AXObserverCreate(pid, axLayoutChangedTrampoline, &observer)
        guard createErr == .success, let observer else {
            logger.error("AXObserverCreate failed for MenuBarAgent PID \(pid, privacy: .public): \(createErr.rawValue, privacy: .public)")
            return
        }

        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let addErr = AXObserverAddNotification(
            observer,
            appElement,
            kAXLayoutChangedNotification as CFString,
            refcon
        )
        if addErr != .success && addErr != .notificationAlreadyRegistered {
            logger.warning("AXObserverAddNotification(AXLayoutChanged) returned \(addErr.rawValue, privacy: .public)")
        }

        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .defaultMode
        )

        axObserver = observer
        observedMenuBarAgentPID = pid
        watchMenuBarAgentExit(pid: pid)
        logger.info("Attached AXLayoutChanged observer to MenuBarAgent (PID \(pid, privacy: .public))")
    }

    private func watchMenuBarAgentExit(pid: pid_t) {
        let source = DispatchSource.makeProcessSource(
            identifier: pid,
            eventMask: .exit,
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.logger.info("Detected MenuBarAgent exit (PID \(pid, privacy: .public)); scheduling reattach")
            self.detachOnMain()

            self.lock.lock()
            let restartedCallback = self.onRestartedCallback
            let stillObserving = self.isObserving
            self.lock.unlock()

            restartedCallback?()
            if stillObserving {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.attachToMenuBarAgentOnMain()
                }
            }
        }
        processExitSource = source
        source.resume()
    }

    private func attachIfObservingAndDetachedOnMain() {
        lock.lock()
        let active = isObserving
        lock.unlock()
        guard active, axObserver == nil, AXIsProcessTrusted() else { return }
        attachToMenuBarAgentOnMain()
    }

    private func scheduleTrustPollOnMain() {
        guard trustPollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if AXIsProcessTrusted() {
                self.cancelTrustPollOnMain()
                self.attachToMenuBarAgentOnMain()
            }
        }
        trustPollTimer = timer
        timer.resume()
    }

    private func cancelTrustPollOnMain() {
        trustPollTimer?.cancel()
        trustPollTimer = nil
    }

    private func detachOnMain() {
        cancelTrustPollOnMain()
        processExitSource?.cancel()
        processExitSource = nil

        if let observer = axObserver {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                .defaultMode
            )
            axObserver = nil
        }
        observedMenuBarAgentPID = nil
    }

    fileprivate func handleAXLayoutChanged() {
        lock.lock()
        let callback = onLayoutChangedCallback
        lock.unlock()
        callback?()
    }

    private func findMenuBarAgentPID() -> pid_t? {
        NSWorkspace.shared.runningApplications.first { app in
            !app.isTerminated
                && (app.bundleIdentifier == "com.apple.MenuBarAgent"
                    || app.localizedName == "MenuBarAgent")
        }?.processIdentifier
    }
}

private func axLayoutChangedTrampoline(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let bridge = Unmanaged<AccessibilityBridge>.fromOpaque(refcon).takeUnretainedValue()
    bridge.handleAXLayoutChanged()
}
