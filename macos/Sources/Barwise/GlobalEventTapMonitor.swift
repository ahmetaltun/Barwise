import AppKit
import BarwiseKit
import CoreGraphics
import Foundation
import os

/// Demand-driven passive (`listenOnly`) `CGEventTap` monitor (`B6` / `A5` / `M-027`).
///
/// Installs strictly the narrowest event mask required by active features and tears down
/// the tap completely (`CFMachPortInvalidate`) whenever demand is `.disabled` (e.g., when
/// Barwise is Paused, in Presentation Mode, or all pointer triggers are disabled).
final class GlobalEventTapMonitor: GlobalEventMonitoring, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.barwise.app", category: "events")
    private let lock = NSLock()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var fallbackGlobalMonitor: Any?
    private var localKeyMonitor: Any?
    private var callback: (@Sendable (GlobalPointerEvent) -> Void)?

    private var desiredDemand: EventTapDemand = .disabled
    private var installedDemand: EventTapDemand = .disabled
    private var installedUsesCGEventTap = false
    private var desiredLocalEscapeMonitor = false

    /// Human-readable summary for diagnostic support reports.
    var currentDemandSummary: String {
        lock.lock()
        let demand = desiredDemand
        let usesTap = installedUsesCGEventTap
        lock.unlock()
        if demand == .disabled {
            return demand.diagnosticSummary
        }
        return "\(demand.diagnosticSummary) [\(usesTap ? "CGEventTap" : "NSEvent fallback")]"
    }

    func startMonitoring(onEvent: @escaping @Sendable (GlobalPointerEvent) -> Void) {
        lock.lock()
        callback = onEvent
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.syncInstalledMonitorOnMain(forceReinstall: false)
        }
    }

    func stopMonitoring() {
        lock.lock()
        callback = nil
        desiredDemand = .disabled
        desiredLocalEscapeMonitor = false
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.removeAllMonitorsOnMain(logTeardown: true)
        }
    }

    /// Updates the narrowest required global pointer tap mask (`M-027`).
    /// Strictly idempotent when demand is unchanged.
    func setDemand(_ demand: EventTapDemand) {
        lock.lock()
        let changed = (desiredDemand != demand)
        desiredDemand = demand
        lock.unlock()

        guard changed else { return }
        DispatchQueue.main.async { [weak self] in
            self?.syncInstalledMonitorOnMain(forceReinstall: false)
        }
    }

    /// Enables the local `Esc` monitor strictly while a floating Barwise panel or drag drop zone is open.
    func setLocalEscapeMonitorEnabled(_ enabled: Bool) {
        lock.lock()
        let changed = (desiredLocalEscapeMonitor != enabled)
        desiredLocalEscapeMonitor = enabled
        lock.unlock()

        guard changed else { return }
        DispatchQueue.main.async { [weak self] in
            self?.syncLocalEscapeMonitorOnMain()
        }
    }

    /// Re-verifies tap health after wake, screen unlock, or trust transitions while respecting `desiredDemand`.
    func ensureTapActive() {
        DispatchQueue.main.async { [weak self] in
            self?.syncInstalledMonitorOnMain(forceReinstall: false)
        }
    }

    // MARK: - Main-Thread Lifecycle

    private func syncInstalledMonitorOnMain(forceReinstall: Bool) {
        lock.lock()
        let hasCallback = (callback != nil)
        let demand = desiredDemand
        lock.unlock()

        guard hasCallback, demand != .disabled else {
            if installedDemand != .disabled || eventTap != nil || fallbackGlobalMonitor != nil {
                removeGlobalTapOnMain(logTeardown: true)
            }
            syncLocalEscapeMonitorOnMain()
            return
        }

        let trusted = AXIsProcessTrusted()

        if !forceReinstall && installedDemand == demand {
            if trusted, let tap = eventTap {
                if !CGEvent.tapIsEnabled(tap: tap) {
                    CGEvent.tapEnable(tap: tap, enable: true)
                    logger.info("Re-enabled passive CGEventTap (\(demand.diagnosticSummary, privacy: .public)) after sleep/unlock")
                }
                syncLocalEscapeMonitorOnMain()
                return
            }
            if !trusted && !installedUsesCGEventTap && fallbackGlobalMonitor != nil {
                syncLocalEscapeMonitorOnMain()
                return
            }
        }

        installGlobalTapOnMain(demand: demand, trusted: trusted)
        syncLocalEscapeMonitorOnMain()
    }

    private func installGlobalTapOnMain(demand: EventTapDemand, trusted: Bool) {
        removeGlobalTapOnMain(logTeardown: false)

        let cgMask = cgEventMask(for: demand)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        if trusted,
           let tap = CGEvent.tapCreate(
               tap: .cgSessionEventTap,
               place: .tailAppendEventTap,
               options: .listenOnly,
               eventsOfInterest: cgMask,
               callback: passiveEventTapCallback,
               userInfo: refcon
           )
        {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            eventTap = tap
            runLoopSource = source
            installedDemand = demand
            lock.lock()
            installedUsesCGEventTap = true
            lock.unlock()
            logger.info("Installed passive CGEventTap (demand=\(demand.diagnosticSummary, privacy: .public))")
        } else {
            fallbackGlobalMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: nsEventMask(for: demand)
            ) { [weak self] event in
                self?.handleNSEvent(event)
            }
            installedDemand = demand
            lock.lock()
            installedUsesCGEventTap = false
            lock.unlock()
            logger.info("Installed NSEvent global pointer fallback (demand=\(demand.diagnosticSummary, privacy: .public))")
        }
    }

    private func removeGlobalTapOnMain(logTeardown: Bool) {
        let hadTap = (eventTap != nil || fallbackGlobalMonitor != nil)
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let monitor = fallbackGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            fallbackGlobalMonitor = nil
        }
        installedDemand = .disabled
        lock.lock()
        installedUsesCGEventTap = false
        lock.unlock()
        if logTeardown && hadTap {
            logger.info("Tore down passive CGEventTap (demand=disabled)")
        }
    }

    private func syncLocalEscapeMonitorOnMain() {
        lock.lock()
        let shouldInstall = (callback != nil) && desiredLocalEscapeMonitor
        lock.unlock()

        if shouldInstall {
            guard localKeyMonitor == nil else { return }
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                if event.keyCode == 53 { // kVK_Escape
                    let loc = MainActor.assumeIsolated {
                        ScreenGeometryProvider.cocoaToTopLeft(NSEvent.mouseLocation)
                    }
                    self?.emit(GlobalPointerEvent(kind: .escapePressed, location: loc))
                }
                return event
            }
        } else if let local = localKeyMonitor {
            NSEvent.removeMonitor(local)
            localKeyMonitor = nil
        }
    }

    private func removeAllMonitorsOnMain(logTeardown: Bool) {
        removeGlobalTapOnMain(logTeardown: logTeardown)
        if let local = localKeyMonitor {
            NSEvent.removeMonitor(local)
            localKeyMonitor = nil
        }
    }

    private func cgEventMask(for demand: EventTapDemand) -> CGEventMask {
        let down = CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
        let rightDown = CGEventMask(1 << CGEventType.rightMouseDown.rawValue)
        let drag = CGEventMask(1 << CGEventType.leftMouseDragged.rawValue)
        let up = CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
        let move = CGEventMask(1 << CGEventType.mouseMoved.rawValue)
        switch demand {
        case .disabled:
            return 0
        case .clickOnly:
            return down | rightDown
        case .clickAndDrag:
            return down | rightDown | drag | up
        case .fullPointer:
            return down | rightDown | drag | up | move
        }
    }

    private func nsEventMask(for demand: EventTapDemand) -> NSEvent.EventTypeMask {
        switch demand {
        case .disabled:
            return []
        case .clickOnly:
            return [.leftMouseDown, .rightMouseDown]
        case .clickAndDrag:
            return [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .leftMouseUp]
        case .fullPointer:
            return [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .leftMouseUp]
        }
    }

    // MARK: - Event Delivery

    fileprivate func handleCGEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let shouldReenable = (desiredDemand != .disabled)
            lock.unlock()
            if shouldReenable, let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        // Ignore synthetic clicks posted by Barwise itself (e.g. during transient reveal)
        // so they never re-trigger HoverClickController empty-space reveal or outside-click handlers.
        if event.getIntegerValueField(.eventSourceUserData) == BarwiseSyntheticEventTag.userData {
            return
        }

        let kind: GlobalEventKind
        switch type {
        case .mouseMoved:
            kind = .mouseMoved
        case .leftMouseDown:
            kind = .leftMouseDown
        case .rightMouseDown:
            kind = .rightMouseDown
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
                optionPressed: flags.contains(.maskAlternate),
                controlPressed: flags.contains(.maskControl)
            )
        )
    }

    private func handleNSEvent(_ event: NSEvent) {
        // Ignore synthetic clicks posted by Barwise itself (e.g. during transient reveal).
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == BarwiseSyntheticEventTag.userData {
            return
        }

        let kind: GlobalEventKind
        switch event.type {
        case .mouseMoved:
            kind = .mouseMoved
        case .leftMouseDown:
            kind = .leftMouseDown
        case .rightMouseDown:
            kind = .rightMouseDown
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
                optionPressed: flags.contains(.option),
                controlPressed: flags.contains(.control)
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
    guard let refcon else {
        return Unmanaged.passUnretained(event)
    }
    let monitor = Unmanaged<GlobalEventTapMonitor>.fromOpaque(refcon).takeUnretainedValue()
    monitor.handleCGEvent(type: type, event: event)
    return Unmanaged.passUnretained(event)
}
