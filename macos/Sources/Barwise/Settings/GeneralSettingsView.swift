import BarwiseKit
import SwiftUI

/// Pane 1: General — Runtime Status, Startup (Launch at Login), Permissions & Privacy, and Presentation Mode.
struct GeneralSettingsView: View {
    @ObservedObject var model: BarwiseSettingsModel

    var body: some View {
        Form {
            SwiftUI.Section {
                HStack(spacing: 12) {
                    statusIcon
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusHeadline)
                            .font(.headline)
                        Text(statusSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.isPaused ? "Resume Barwise" : "Pause") {
                        model.togglePaused()
                    }
                    .controlSize(.regular)

                    Button(model.isManualPresentation ? "Exit Presentation" : "Presentation Mode") {
                        model.togglePresentation()
                    }
                    .controlSize(.regular)
                }
                .padding(.vertical, 2)
            } header: {
                Text("Status")
            }

            SwiftUI.Section {
                let isUnavailable: Bool = {
                    if case .unavailable = model.loginItemStatus { return true }
                    return false
                }()

                Toggle(
                    "Launch Barwise at Login",
                    isOn: Binding(
                        get: { model.loginItemStatus.isEnabled },
                        set: { model.setLaunchAtLogin($0) }
                    )
                )
                .disabled(isUnavailable)

                if model.loginItemStatus == .requiresApproval {
                    PermissionInlineGate(
                        icon: "person.badge.clock.fill",
                        tint: .orange,
                        title: "Approval required in System Settings",
                        detail: "macOS requires your confirmation in General → Login Items & Extensions before Barwise can start at login.",
                        buttonTitle: "Open Login Items…",
                        action: { model.openLoginItemsSettings() }
                    )
                } else if case .unavailable(let reason) = model.loginItemStatus {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    LabeledContent("Login Item Status", value: model.loginItemStatus.displaySummary)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Startup")
            }

            SwiftUI.Section {
                Toggle(
                    "Hide Barwise Icon from Menu Bar",
                    isOn: Binding(
                        get: { model.hideMenuBarIcon },
                        set: { model.setHideMenuBarIcon($0) }
                    )
                )

                if model.hideMenuBarIcon && !model.isAccessibilityTrusted {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.orange)
                        Text("Right-clicking empty menu bar space requires \(model.accessibilityPermissionDisplayName). Until granted, open Barwise from Spotlight or Applications to reopen Settings.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .lineLimit(3)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Menu Bar Icon")
            } footer: {
                Text("Barwise's icon is shown in the menu bar by default. When hidden, right-click (or ⌃-click) empty menu bar space to open Barwise's menu, or open Barwise from Spotlight or Applications anytime to return to Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SwiftUI.Section {
                permissionRow(
                    title: model.accessibilityPermissionDisplayName,
                    purpose: model.isAccessibilityPartiallyScoped
                        ? model.permissionSnapshot.degradedBannerDetail
                        : "Observes menu bar layout, mirrors hidden app menus without flicker, powers enabled pointer triggers, and hugs Split Pill overlays.",
                    granted: model.isAccessibilityTrusted && !model.isAccessibilityPartiallyScoped,
                    actionTitle: model.isAccessibilityTrusted ? "Open Settings…" : "Grant Access…",
                    action: {
                        if model.isAccessibilityTrusted {
                            model.openAccessibilitySystemSettings()
                        } else {
                            model.requestAccessibility()
                        }
                    }
                )

                permissionRow(
                    title: "App Visibility File (group.com.apple.controlcenter.plist)",
                    purpose: "Toggles per-app menu bar visibility safely without breaking Clock, Notification Center, or Focus.",
                    granted: model.hasControlCenterGrant,
                    actionTitle: model.hasControlCenterGrant ? "Re-select…" : "Grant Access…",
                    action: { model.grantSpecificPlist(.controlCenter) }
                )

                permissionRow(
                    title: "Menu Bar Order File (com.apple.MenuBar.plist)",
                    purpose: "Reads and updates horizontal icon order without hijacking your mouse cursor.",
                    granted: model.hasMenuBarLayoutGrant,
                    actionTitle: model.hasMenuBarLayoutGrant ? "Re-select…" : "Grant Access…",
                    action: { model.grantSpecificPlist(.menuBarLayout) }
                )

                HStack(spacing: 10) {
                    Button("Run Setup Assistant…") {
                        model.openSetupAssistant(step: .welcome)
                    }
                    if !model.hasControlCenterGrant || !model.hasMenuBarLayoutGrant {
                        Button("Grant Missing Files…") {
                            model.grantPlistAccess()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                    Button("Refresh Status") {
                        model.refresh()
                    }
                }
            } header: {
                Text("Permissions & Privacy")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Least-privilege design: Barwise never requests Screen Recording or Full Disk Access.")
                    if model.isMacOS27_3OrLater {
                        Text("macOS 27.3+ note: To silence Apple's menu bar Live Activity badge for Barwise, click (i) next to Barwise in System Settings → Privacy & Security → System & App Protection Override and turn off Live Activities.")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            SwiftUI.Section {
                Toggle(
                    "Auto-Enable Presentation Mode on Display Mirroring or Screen Sharing",
                    isOn: Binding(
                        get: { model.isAutoPresentationEnabled },
                        set: { model.setAutoPresentation($0) }
                    )
                )
            } header: {
                Text("Presentation Mode")
            } footer: {
                Text("Presentation Mode hides all non-protected menu bar items and temporarily suppresses Barwise Bar, separators, Show While Frontmost, and hover triggers while sharing your screen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SwiftUI.Section {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Barwise \(model.updateSnapshot.versionSummary)")
                            .font(.subheadline.weight(.medium))
                        Text(updateStatusSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Check for Updates…") {
                        model.checkForUpdates()
                    }
                    .disabled(!model.updateSnapshot.canCheckForUpdates)
                }
                .padding(.vertical, 2)

                Toggle(
                    "Automatically check for updates",
                    isOn: Binding(
                        get: { model.updateSnapshot.automaticallyChecksForUpdates },
                        set: { model.setAutomaticallyChecksForUpdates($0) }
                    )
                )
                .disabled(!model.updateSnapshot.isConfigured)

                Toggle(
                    "Automatically download updates",
                    isOn: Binding(
                        get: { model.updateSnapshot.automaticallyDownloadsUpdates },
                        set: { model.setAutomaticallyDownloadsUpdates($0) }
                    )
                )
                .disabled(!model.updateSnapshot.isConfigured || !model.updateSnapshot.automaticallyChecksForUpdates)

                if let note = model.updateSnapshot.statusNote {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } header: {
                Text("Software Updates")
            } footer: {
                Text("Updates are delivered over HTTPS from GitHub Releases and verified with EdDSA (Ed25519) signatures via Sparkle. No telemetry or usage data is sent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var updateStatusSubtitle: String {
        if !model.updateSnapshot.isConfigured {
            return "Update feed unavailable in this local development build."
        }
        if let lastCheck = model.updateSnapshot.lastUpdateCheckDate {
            return "Last checked \(lastCheck.formatted(date: .abbreviated, time: .shortened))."
        }
        return "Signed & notarized releases delivered via Sparkle."
    }

    // MARK: - Subviews

    private var statusIcon: some View {
        let (symbol, tint): (String, Color) = {
            if model.permissionSnapshot.isDegraded {
                return ("exclamationmark.triangle.fill", .orange)
            }
            if model.isPaused {
                return ("pause.circle.fill", .orange)
            }
            if model.isPresentationActive {
                return ("eye.slash.circle.fill", .purple)
            }
            return ("checkmark.circle.fill", .green)
        }()

        return Image(systemName: symbol)
            .font(.title2)
            .foregroundStyle(tint)
            .frame(width: 28)
    }

    private var statusHeadline: String {
        if model.permissionSnapshot.isDegraded {
            return "Degraded Mode (\(model.permissionSnapshot.grantedCount)/3 Permissions)"
        }
        if model.isPaused {
            return "Barwise Is Paused"
        }
        if model.isPresentationActive {
            return model.isManualPresentation
                ? "Presentation Mode Active (Manual)"
                : "Presentation Mode Active (Auto-Detected)"
        }
        return "Barwise Is Active"
    }

    private var statusSubtitle: String {
        if model.permissionSnapshot.isDegraded {
            return model.permissionSnapshot.degradedBannerDetail
        }
        if model.isPaused {
            return "All Barwise-hidden items are temporarily visible and overlays are paused."
        }
        if model.isPresentationActive {
            return "Menu bar is in clean presentation state; Barwise Bar and hover triggers are suppressed."
        }
        return "Managing \(model.discoveredApps.count) app(s) across \(model.connectedDisplays.count) display(s)."
    }

    private func permissionRow(
        title: String,
        purpose: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                    Text(granted ? "Granted" : "Missing")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background((granted ? Color.green : Color.orange).opacity(0.15), in: Capsule())
                        .foregroundStyle(granted ? .green : .orange)
                }
                Text(purpose)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(actionTitle, action: action)
                .controlSize(.small)
        }
        .padding(.vertical, 2)
    }
}
