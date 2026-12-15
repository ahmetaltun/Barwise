import BarwiseKit
import Carbon.HIToolbox
import Foundation
import os

/// Global shortcut manager backed by Carbon `RegisterEventHotKey` (zero Input Monitoring permission, `P0-6`).
final class CarbonHotkeyManager: HotkeyRegistering, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.barwise.app", category: "hotkeys")
    private let lock = NSLock()

    // 4-char OSType signature 'BWIS'
    private static let signature: OSType = 0x42574953
    private static let escapeHotkeyID: UInt32 = 999

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var idToAction: [UInt32: HotkeyAction] = [:]
    private var callback: (@Sendable (HotkeyAction) -> Void)?
    private var escapeHotKeyRef: EventHotKeyRef?
    private var escapeCallback: (@Sendable () -> Void)?
    private var registrationStatuses: [HotkeyAction: HotkeyRegistrationStatus] = [:]
    private var statusChangedHandler: (@Sendable ([HotkeyAction: HotkeyRegistrationStatus]) -> Void)?

    func setOnRegistrationStatusChanged(
        _ handler: @escaping @Sendable ([HotkeyAction: HotkeyRegistrationStatus]) -> Void
    ) {
        lock.lock()
        statusChangedHandler = handler
        let snapshot = registrationStatuses
        lock.unlock()
        if !snapshot.isEmpty {
            handler(snapshot)
        }
    }

    func latestRegistrationStatuses() -> [HotkeyAction: HotkeyRegistrationStatus] {
        lock.lock()
        defer { lock.unlock() }
        return registrationStatuses
    }

    func registerHotkeys(
        _ bindings: [HotkeyBinding],
        onTriggered: @escaping @Sendable (HotkeyAction) -> Void
    ) {
        lock.lock()
        callback = onTriggered
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.registerOnMain(bindings)
        }
    }

    func unregisterAllHotkeys() {
        lock.lock()
        callback = nil
        escapeCallback = nil
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.unregisterEscapeOnMain()
            self?.unregisterOnMain()
        }
    }

    /// Dynamically registers/unregisters a global `Esc` hotkey (`kVK_Escape`, modifiers=0) ONLY while
    /// a non-activating panel (Barwise Bar) or drag session is active (`M-020`).
    func setEscapeDismissEnabled(
        _ enabled: Bool,
        onEscape: (@Sendable () -> Void)? = nil
    ) {
        lock.lock()
        if enabled {
            escapeCallback = onEscape
        } else {
            escapeCallback = nil
        }
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            if enabled {
                self?.registerEscapeOnMain()
            } else {
                self?.unregisterEscapeOnMain()
            }
        }
    }

    private func registerEscapeOnMain() {
        guard escapeHotKeyRef == nil else { return }
        installHandlerIfNeededOnMain()
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.escapeHotkeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(kVK_Escape),
            0,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            escapeHotKeyRef = ref
        }
    }

    private func unregisterEscapeOnMain() {
        if let ref = escapeHotKeyRef {
            UnregisterEventHotKey(ref)
            escapeHotKeyRef = nil
        }
    }

    private func registerOnMain(_ bindings: [HotkeyBinding]) {
        unregisterOnMain()
        installHandlerIfNeededOnMain()

        var statuses: [HotkeyAction: HotkeyRegistrationStatus] = [:]

        for (idx, binding) in bindings.enumerated() {
            guard binding.enabled else {
                statuses[binding.action] = .disabled
                continue
            }
            guard binding.modifiers != 0 else {
                statuses[binding.action] = .invalid("Enabled shortcut must include at least one modifier key.")
                continue
            }

            let numericID = UInt32(idx + 1)
            let carbonMods = carbonModifiers(from: binding.modifiers)
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: numericID)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                binding.keyCode,
                carbonMods,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeyRefs[numericID] = ref
                idToAction[numericID] = binding.action
                statuses[binding.action] = .registered
                logger.info("Registered global hotkey \(binding.displayLabel, privacy: .public) (id=\(numericID, privacy: .public))")
            } else {
                statuses[binding.action] = .conflict(osStatus: status)
                logger.warning("Failed to register global hotkey \(binding.displayLabel, privacy: .public): OSStatus \(status, privacy: .public)")
            }
        }

        lock.lock()
        registrationStatuses = statuses
        let handler = statusChangedHandler
        lock.unlock()
        handler?(statuses)
    }

    private func unregisterOnMain() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        idToAction.removeAll()
    }

    private func installHandlerIfNeededOnMain() {
        guard eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            carbonHotkeyTrampoline,
            1,
            &eventSpec,
            refcon,
            &eventHandlerRef
        )
        if status != noErr {
            logger.error("InstallEventHandler for Carbon hotkeys failed: OSStatus \(status, privacy: .public)")
        }
    }

    fileprivate func handleHotkeyPressed(id: UInt32) {
        if id == Self.escapeHotkeyID {
            lock.lock()
            let escHandler = escapeCallback
            lock.unlock()
            escHandler?()
            return
        }
        guard let action = idToAction[id] else { return }
        lock.lock()
        let handler = callback
        lock.unlock()
        handler?(action)
    }

    private func carbonModifiers(from mask: UInt32) -> UInt32 {
        var result: UInt32 = 0
        if (mask & (1 << 0)) != 0 { result |= UInt32(cmdKey) }
        if (mask & (1 << 1)) != 0 { result |= UInt32(optionKey) }
        if (mask & (1 << 2)) != 0 { result |= UInt32(controlKey) }
        if (mask & (1 << 3)) != 0 { result |= UInt32(shiftKey) }
        return result
    }
}

private func carbonHotkeyTrampoline(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return noErr }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    if status == noErr {
        let manager = Unmanaged<CarbonHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
        manager.handleHotkeyPressed(id: hotKeyID.id)
    }
    return noErr
}
