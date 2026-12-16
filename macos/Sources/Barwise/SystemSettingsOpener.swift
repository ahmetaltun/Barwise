import AppKit
import BarwiseKit
import Foundation

/// Centralized, OS-version-aware helper for opening macOS System Settings panes.
@MainActor
enum SystemSettingsOpener {
    /// Opens Privacy & Security → System & App Protection Override (macOS 27.3+) or Accessibility (macOS 27.0–27.2).
    ///
    /// Verified on macOS 27.3 (Build 26C62): `SecurityPrivacyExtension` retains `Privacy_Accessibility`
    /// as the deep-link anchor for System & App Protection Override (while `Privacy_AccessibilityApps`
    /// targets the assistive-entitlement-only Accessibility list). Falls back cleanly to top-level
    /// Privacy & Security if opening the anchored URL fails.
    static func openProtectionOverrideOrAccessibilitySettings() {
        let primary = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        if let url = URL(string: primary), NSWorkspace.shared.open(url) {
            return
        }
        if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(fallback)
        }
    }

    /// Opens Accessibility → Display (for Reduce Transparency advisory; unrelated to TCC Privacy permissions).
    static func openDisplayAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Seeing_Display") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Opens System Settings → Control Center / Menu Bar.
    static func openMenuBarSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Opens Privacy & Security → Screen & System Audio Recording.
    static func openScreenRecordingSettings() {
        let primary = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        if let url = URL(string: primary), NSWorkspace.shared.open(url) {
            return
        }
        if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(fallback)
        }
    }
}
