import AppKit
import BarwiseKit
import CoreFoundation
import Foundation
import os

/// macOS 27 Option A `VisibilityBackend` (ADR-001):
/// - Synchronizes `cfprefsd` before every read (`M-003`).
/// - Delegates all binary plist parsing and surgical patching to Rust `barwise-core`.
/// - Writes back via file-path `CFPreferencesSetAppValue` + `CFPreferencesAppSynchronize`.
/// - Manages built-in system menu extras via `com.apple.controlcenter`, `com.apple.Spotlight`,
///   and `com.apple.TextInputMenu` (`L-002`).
final class SystemSwitchVisibilityBackend: VisibilityBackend, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.barwise.app", category: "visibility-backend")
    private let core: CoreBridge
    private let fileAccess: any FileAccessProviding

    init(core: CoreBridge = CoreBridge(), fileAccess: any FileAccessProviding) {
        self.core = core
        self.fileAccess = fileAccess
    }

    // MARK: - trackedApplications (group.com.apple.controlcenter.plist)

    func readTrackedApplications() throws -> [TrackedAppEntry] {
        try withTargetURL(.controlCenter) { url in
            let appID = url.path as CFString
            CFPreferencesAppSynchronize(appID)

            if let cfValue = CFPreferencesCopyAppValue("trackedApplications" as CFString, appID),
               let blob = cfValue as? Data {
                return try core.parseTrackedApplicationsBlob(blob)
            }

            let rawBytes = try Data(contentsOf: url)
            return try core.parseControlCenterPlist(rawBytes)
        }
    }

    func applyTrackedAppPatches(_ patches: [TrackedAppPatch]) throws -> TrackedPatchResult {
        guard !patches.isEmpty else {
            return TrackedPatchResult(
                patchedBytes: Data(),
                changedKeys: [],
                unchangedKeys: [],
                notFoundTargets: []
            )
        }

        return try withTargetURL(.controlCenter) { url in
            let appID = url.path as CFString
            CFPreferencesAppSynchronize(appID)

            let result: TrackedPatchResult
            if let cfValue = CFPreferencesCopyAppValue("trackedApplications" as CFString, appID),
               let blob = cfValue as? Data {
                result = try core.patchTrackedApplicationsBlob(blob, patches: patches)
            } else {
                // Fallback: extract trackedApplications from full plist bytes
                let rawBytes = try Data(contentsOf: url)
                let plistObject = try PropertyListSerialization.propertyList(
                    from: rawBytes,
                    options: [],
                    format: nil
                )
                guard let dict = plistObject as? [String: Any],
                      let blob = dict["trackedApplications"] as? Data else {
                    throw VisibilityBackendError.preferenceReadFailed(
                        target: MenuBarPlistTarget.controlCenter.fileName,
                        detail: "Missing Data key 'trackedApplications'"
                    )
                }
                result = try core.patchTrackedApplicationsBlob(blob, patches: patches)
            }

            if !result.changedKeys.isEmpty {
                CFPreferencesSetAppValue(
                    "trackedApplications" as CFString,
                    result.patchedBytes as CFData,
                    appID
                )
                let synced = CFPreferencesAppSynchronize(appID)
                if !synced {
                    logger.warning("CFPreferencesAppSynchronize returned false after patching trackedApplications")
                }
                logger.info("Patched trackedApplications: changed=\(result.changedKeys.count, privacy: .public), notFound=\(result.notFoundTargets.count, privacy: .public)")
            }

            return result
        }
    }

    // MARK: - TrailingItemPreferredPositions (com.apple.MenuBar.plist)

    func readPreferredPositions() throws -> [PositionEntry] {
        try withTargetURL(.menuBarLayout) { url in
            let appID = url.path as CFString
            CFPreferencesAppSynchronize(appID)

            if let cfValue = CFPreferencesCopyAppValue("TrailingItemPreferredPositions" as CFString, appID),
               let dict = cfValue as? [String: Any] {
                let blob = try PropertyListSerialization.data(
                    fromPropertyList: dict,
                    format: .binary,
                    options: 0
                )
                return try core.parsePreferredPositionsDictBlob(blob)
            }

            if let rawBytes = try? Data(contentsOf: url), !rawBytes.isEmpty {
                return try core.parsePreferredPositionsPlist(rawBytes)
            }
            return []
        }
    }

    func applyPreferredPositionPatches(_ patches: [PositionEntry]) throws {
        guard !patches.isEmpty else { return }

        try withTargetURL(.menuBarLayout) { url in
            let appID = url.path as CFString
            CFPreferencesAppSynchronize(appID)

            let existingBlob: Data
            if let cfValue = CFPreferencesCopyAppValue("TrailingItemPreferredPositions" as CFString, appID),
               let dict = cfValue as? [String: Any] {
                existingBlob = try PropertyListSerialization.data(
                    fromPropertyList: dict,
                    format: .binary,
                    options: 0
                )
            } else {
                existingBlob = Data()
            }

            let patchedBlob = try core.patchPreferredPositionsDictBlob(existingBlob, patches: patches)
            let patchedObject = try PropertyListSerialization.propertyList(
                from: patchedBlob,
                options: [],
                format: nil
            )
            guard let patchedDict = patchedObject as? NSDictionary else {
                throw VisibilityBackendError.preferenceWriteFailed(
                    target: MenuBarPlistTarget.menuBarLayout.fileName,
                    detail: "Decoded patched positions blob was not a dictionary"
                )
            }

            CFPreferencesSetAppValue(
                "TrailingItemPreferredPositions" as CFString,
                patchedDict,
                appID
            )
            let synced = CFPreferencesAppSynchronize(appID)
            if !synced {
                logger.warning("CFPreferencesAppSynchronize returned false after patching TrailingItemPreferredPositions")
            }
            logger.info("Patched \(patches.count, privacy: .public) TrailingItemPreferredPositions key(s)")
        }
    }

    // MARK: - System Menu Controls (L-002)

    func readSystemControlBaseline(_ control: SystemControlId) throws -> SystemControlBaseline {
        let descriptor = descriptorFor(control)
        let domain = descriptor.preferenceDomain as CFString
        let key = descriptor.preferenceKey as CFString
        let host = descriptor.usesCurrentHost ? kCFPreferencesCurrentHost : kCFPreferencesAnyHost

        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, host)
        let raw = CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, host)

        switch control {
        case .spotlight:
            let boolVal = (raw as? NSNumber)?.boolValue
            return .spotlightHidden(value: boolVal)
        case .textInput:
            let boolVal = (raw as? NSNumber)?.boolValue
            return .textInputVisible(value: boolVal)
        default:
            let intVal = (raw as? NSNumber)?.int64Value
            return .controlCenterInt(value: intVal)
        }
    }

    func setSystemControl(_ control: SystemControlId, visible: Bool) throws {
        let descriptor = descriptorFor(control)
        let domain = descriptor.preferenceDomain as CFString
        let key = descriptor.preferenceKey as CFString
        let host = descriptor.usesCurrentHost ? kCFPreferencesCurrentHost : kCFPreferencesAnyHost

        let cfValue: CFPropertyList
        switch control {
        case .spotlight:
            cfValue = (!visible) as CFBoolean
        case .textInput:
            cfValue = visible as CFBoolean
        default:
            cfValue = NSNumber(value: visible ? 18 : 8)
        }

        CFPreferencesSetValue(key, cfValue, domain, kCFPreferencesCurrentUser, host)
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, host)
        notifyControlCenterIfNeeded(for: control)
    }

    func restoreSystemControl(_ action: SystemControlRestoreAction) throws {
        let descriptor = descriptorFor(action.control)
        let domain = descriptor.preferenceDomain as CFString
        let key = descriptor.preferenceKey as CFString
        let host = descriptor.usesCurrentHost ? kCFPreferencesCurrentHost : kCFPreferencesAnyHost

        let cfValue: CFPropertyList?
        switch action.baseline {
        case .controlCenterInt(let value):
            cfValue = value.map { NSNumber(value: $0) }
        case .spotlightHidden(let value):
            cfValue = value.map { $0 as CFBoolean }
        case .textInputVisible(let value):
            cfValue = value.map { $0 as CFBoolean }
        }

        CFPreferencesSetValue(key, cfValue, domain, kCFPreferencesCurrentUser, host)
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, host)
        notifyControlCenterIfNeeded(for: action.control)
    }

    // MARK: - MenuBarAgent Re-Sync (Manual / Opt-in Rate-Limited)

    func resyncMenuBarAgent() throws {
        let running = NSWorkspace.shared.runningApplications.filter { app in
            app.bundleIdentifier == "com.apple.MenuBarAgent"
                || app.localizedName == "MenuBarAgent"
        }
        guard !running.isEmpty else {
            throw VisibilityBackendError.resyncFailed(
                detail: "MenuBarAgent process was not found in NSWorkspace.runningApplications"
            )
        }
        for app in running {
            let terminated = app.terminate()
            if !terminated {
                _ = app.forceTerminate()
            }
        }
        logger.info("Triggered MenuBarAgent re-sync (launchd will relaunch MenuBarAgent automatically)")
    }

    // MARK: - Helpers

    private func withTargetURL<T>(
        _ target: MenuBarPlistTarget,
        _ body: (URL) throws -> T
    ) throws -> T {
        guard let url = fileAccess.resolveURL(for: target, promptIfMissing: false) else {
            throw VisibilityBackendError.missingFileAccess(target)
        }
        let didStart = url.startAccessingSecurityScopedResource()
        defer {
            if didStart {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return try body(url)
    }

    private func descriptorFor(_ control: SystemControlId) -> SystemControlDescriptor {
        if let found = core.allSystemControls().first(where: { $0.id == control }) {
            return found
        }
        // Fallback descriptor (unreachable because Rust covers all enum cases)
        return SystemControlDescriptor(
            id: control,
            displayName: control.stableKey,
            preferenceDomain: "com.apple.controlcenter",
            preferenceKey: control.stableKey,
            usesCurrentHost: true
        )
    }

    private func notifyControlCenterIfNeeded(for control: SystemControlId) {
        switch control {
        case .spotlight, .textInput:
            return
        default:
            DistributedNotificationCenter.default().postNotificationName(
                NSNotification.Name("com.apple.controlcenter.preferencesChanged"),
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
        }
    }
}
