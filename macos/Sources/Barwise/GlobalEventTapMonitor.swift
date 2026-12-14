import AppKit
import BarwiseKit
import CoreGraphics
import Foundation
import os

/// Passive (`listenOnly`) `CGEventTap` monitor (`B6` / `A5`) with automatic `NSEvent` fallback
/// when Accessibility has not yet been granted, delivering pointer events in top-left display coordinates.
final class GlobalEventTapMonitor: GlobalEventMonitoring, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.barwise.app", category: "events")
    private let lock = NSLock()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var fallbackGlobalMonitor: Any?
    private var localKeyMonitor: Any?
    private var callback: (@Sendable (GlobalPointerEvent) -> Void)?
    private var forwardMouseMoved = false

    /// Controls whether high-frequency `.mouseMoved` events are forwarded onto `@MainActor`.
    /// Keep `false` when hover triggers and drags are inactive so mouse movement has zero CPU cost (`M-017`).
    func setTrackMouseMoved(_ enabled: Bool) {
        lock.lock()
        forwardMouseMoved = enabled
        lock.unlock()
    }

    func startMonitoring(onEvent: @escaping @Sendable (GlobalPointerEvent) -> Void) {
        lock.lock()
        callback = onEvent
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.installOnMain()
        }
    }

    func stopMonitoring() {
        lock.lock()
        callback = nil
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.removeOnMain()
        }
    }

    /// Attempts to upgrade from `NSEvent` fallback to passive `CGEventTap` once Accessibility is granted,
    /// or re-enable/reinstall an invalidated tap after wake, screen unlock, or permission changes (`4.3`).
    func refreshMonitorMode() {
        ensureTapActive()
    }

    func ensureTapActive() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let active = self.callback != nil
            self.lock.unlock()
            guard active else { return }

            let trusted = AXIsProcessTrusted()
            if let tap = self.eventTap {
                if !trusted {
                    self.logger.info("Accessibility revoked; switching pointer monitor to NSEvent fallback")
                    self.removeOnMain()
                    self.installOnMain()
                } else if !CGEvent.tapIsEnabled(tap: tap) {
                    CGEvent.tapEnable(tap: tap, enable: true)
                    self.logger.info("Re-enabled passive CGEventTap after sleep/unlock")
                }
            } else if trusted {
                self.removeOnMain()
                self.installOnMain()
            }
        }
    }

    // MARK: - Main-Thread Setup

    private func installOnMain() {
        removeOnMain()

        let mask: CGEventMask =
            (1 << CGEventType.mouseMoved.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: passiveEventTapCallback,
            userInfo: refcon
        ) {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            eventTap = tap
            runLoopSource = source
            logger.info("Installed passive CGEventTap for empty-space triggers and ⌘-drag")
        } else {
            // Safe fallback before Accessibility is granted: NSEvent global mouse monitor.
            fallbackGlobalMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
            ) { [weak self] event in
                self?.handleNSEvent(event)
            }
            logger.info("Installed NSEvent global pointer fallback (passive CGEventTap awaiting Accessibility)")
        }

        // Local Esc key monitor for cancelling active drags / dismissing panels cleanly.
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // kVK_Escape
                let loc = MainActor.assumeIsolated {
                    ScreenGeometryProvider.cocoaToTopLeft(NSEvent.mouseLocation)
                }
                self?.emit(GlobalPointerEvent(kind: .escapePressed, location: loc))
            }
            return event
        }
    }

    private func removeOnMain() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            eventTap = nil
        }
        if let monitor = fallbackGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            fallbackGlobalMonitor = nil
        }
        if let local = localKeyMonitor {
            NSEvent.removeMonitor(local)
            localKeyMonitor = nil
        }
    }

    fileprivate func handleCGEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        let kind: GlobalEventKind
        switch type {
        case .mouseMoved:
            lock.lock()
            let shouldForward = forwardMouseMoved
            lock.unlock()
            guard shouldForward else { return }
            kind = .mouseMoved
        case .leftMouseDown:
            kind = .leftMouseDown
        case .leftMouseDragged:
            kind = .leftMouseDragged
        case .leftMouseUp:
            kind = .leftMouseUp
        default:
            return
        }

        let cgLoc = event.location
        let flags = event.flags
        emit(
            GlobalPointerEvent(
                kind: kind,
                location: BarwisePoint(x: Double(cgLoc.x), y: Double(cgLoc.y)),
                commandPressed: flags.contains(.maskCommand),
                optionPressed: flags.contains(.maskAlternate)
            )
        )
    }

    private func handleNSEvent(_ event: NSEvent) {
        let kind: GlobalEventKind
        switch event.type {
        case .mouseMoved:
            lock.lock()
            let shouldForward = forwardMouseMoved
            lock.unlock()
            guard shouldForward else { return }
            kind = .mouseMoved
        case .leftMouseDown:
            kind = .leftMouseDown
        case .leftMouseDragged:
            kind = .leftMouseDragged
        case .leftMouseUp:
            kind = .leftMouseUp
        default:
            return
        }

        let loc = MainActor.assumeIsolated {
            ScreenGeometryProvider.cocoaToTopLeft(NSEvent.mouseLocation)
        }
        let flags = event.modifierFlags
        emit(
            GlobalPointerEvent(
                kind: kind,
                location: loc,
                commandPressed: flags.contains(.command),
                optionPressed: flags.contains(.option)
            )
        )
    }

    private func emit(_ pointerEvent: GlobalPointerEvent) {
        lock.lock()
        let handler = callback
        lock.unlock()
        handler?(pointerEvent)
    }
}

private func passiveEventTapCallback(
    _ proxy: CGEventTapProxy,
    _ type: CGEventType,
    _ event: CGEvent,
    _ refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let refcon {
        let monitor = Unmanaged<GlobalEventTapMonitor>.fromOpaque(refcon).takeUnretainedValue()
        monitor.handleCGEvent(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}
