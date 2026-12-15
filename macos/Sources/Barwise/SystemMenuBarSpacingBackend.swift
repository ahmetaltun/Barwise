import BarwiseKit
import CoreFoundation
import Foundation
import os

/// Concrete macOS 27 `MenuBarSpacingBackend` operating on the current user's per-Mac
/// `NSGlobalDomain` (`kCFPreferencesAnyApplication` + `kCFPreferencesCurrentUser` + `kCFPreferencesCurrentHost`,
/// persisted in `~/Library/Preferences/ByHost/.GlobalPreferences.<UUID>.plist`).
///
/// Requires zero Accessibility, Full Disk Access, Screen Recording, or file-picker permissions.
final class SystemMenuBarSpacingBackend: MenuBarSpacingBackend, @unchecked Sendable {
    private static let spacingKey = "NSStatusItemSpacing"
    private static let selectionPaddingKey = "NSStatusItemSelectionPadding"

    private let logger = Logger(subsystem: "com.barwise.app", category: "spacing")

    func readSystemSpacing() -> SystemSpacingSnapshot {
        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )

        let currentHostSpacing = readIntegerPreference(
            key: Self.spacingKey as CFString,
            host: kCFPreferencesCurrentHost
        )
        let currentHostPadding = readIntegerPreference(
            key: Self.selectionPaddingKey as CFString,
            host: kCFPreferencesCurrentHost
        )
        let anyHostSpacing = readIntegerPreference(
            key: Self.spacingKey as CFString,
            host: kCFPreferencesAnyHost
        )
        let anyHostPadding = readIntegerPreference(
            key: Self.selectionPaddingKey as CFString,
            host: kCFPreferencesAnyHost
        )

        return SystemSpacingSnapshot(
            currentHostSpacing: currentHostSpacing,
            currentHostSelectionPadding: currentHostPadding,
            anyHostSpacing: anyHostSpacing,
            anyHostSelectionPadding: anyHostPadding
        )
    }

    func applySystemSpacing(
        spacingPt: Int64?,
        selectionPaddingPt: Int64?
    ) throws -> SystemSpacingSnapshot {
        let cfSpacing: CFPropertyList? = spacingPt.map { NSNumber(value: $0) }
        let cfPadding: CFPropertyList? = selectionPaddingPt.map { NSNumber(value: $0) }

        CFPreferencesSetValue(
            Self.spacingKey as CFString,
            cfSpacing,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
        CFPreferencesSetValue(
            Self.selectionPaddingKey as CFString,
            cfPadding,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )

        let synced = CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
        if !synced {
            logger.error("CFPreferencesSynchronize returned false when updating NSStatusItemSpacing")
            throw MenuBarSpacingBackendError.syncFailed(
                detail: "CFPreferencesSynchronize returned false for kCFPreferencesAnyApplication (currentHost)"
            )
        }

        let verified = readSystemSpacing()
        if verified.currentHostSpacing != spacingPt
            || verified.currentHostSelectionPadding != selectionPaddingPt
        {
            logger.error(
                "Spacing verification mismatch: expected spacing=\(spacingPt.map(String.init) ?? "unset", privacy: .public)/padding=\(selectionPaddingPt.map(String.init) ?? "unset", privacy: .public), got spacing=\(verified.currentHostSpacing.map(String.init) ?? "unset", privacy: .public)/padding=\(verified.currentHostSelectionPadding.map(String.init) ?? "unset", privacy: .public)"
            )
            throw MenuBarSpacingBackendError.verificationMismatch(
                expectedSpacing: spacingPt,
                actualSpacing: verified.currentHostSpacing,
                expectedPadding: selectionPaddingPt,
                actualPadding: verified.currentHostSelectionPadding
            )
        }

        logger.info(
            "Updated currentHost menu bar spacing: spacing=\(spacingPt.map(String.init) ?? "unset", privacy: .public), selectionPadding=\(selectionPaddingPt.map(String.init) ?? "unset", privacy: .public)"
        )
        return verified
    }

    private func readIntegerPreference(key: CFString, host: CFString) -> Int64? {
        guard let raw = CFPreferencesCopyValue(
            key,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            host
        ) else {
            return nil
        }
        if let number = raw as? NSNumber {
            return number.int64Value
        }
        if let string = raw as? String, let parsed = Int64(string.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return parsed
        }
        return nil
    }
}
