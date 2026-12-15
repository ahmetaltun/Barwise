import BarwiseKit
import SwiftUI

/// Pane 6: Backup & Troubleshooting — `.barwise.json` Export / Preview-Before-Import,
/// Crash-Recovery Journal, Emergency Restore All, Support Diagnostics, and collapsed Developer Probes.
struct BackupAndTroubleshootingView: View {
    @ObservedObject var model: BarwiseSettingsModel
    @Binding var confirmEmergencyRestore: Bool

    @State private var showDeveloperProbes: Bool = false
    @State private var copiedLogCommand: Bool = false

    var body: some View {
        Form {
            SwiftUI.Section {
                Text("Export your layout rules, separators, triggers, shortcuts, spacing, and themes as a schema-versioned .barwise.json file. Importing validates and previews the file before applying any changes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button("Export Backup (.barwise.json)…") {
                        model.exportConfigBundleInteractive()
                    }
                    Button("Import Backup…") {
                        model.beginImportConfigBundleInteractive(defaultMode: .fullConfig)
                    }
                    .buttonStyle(.borderedProminent)
                }
            } header: {
                Text("Configuration Backup & Restore")
            }

            SwiftUI.Section {
                if let snap = model.journalSnapshot {
                    LabeledContent(
                        "Recovery Journal",
                        value: snap.status == .open
                            ? "Active (\(snap.entryCount) tracked baseline item(s))"
                            : "Cleanly Closed"
                    )
                    if snap.recentCrashCount > 0 {
                        LabeledContent("Recent Crash Recoveries (60s)", value: "\(snap.recentCrashCount)")
                    }
                } else {
                    Text("No active menu bar switch mutations recorded yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Emergency Restore All")
                            .font(.subheadline.weight(.medium))
                        Text("Restores every app and system control Barwise hid back to its original pre-Barwise state and pauses Barwise.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Restore All…", role: .destructive) {
                        confirmEmergencyRestore = true
                    }
                }
                .padding(.top, 2)
            } header: {
                Text("Safety & Crash-Recovery Journal")
            }

            SwiftUI.Section {
                LabeledContent(
                    "Permission Health",
                    value: model.permissionSnapshot.isHealthy
                        ? "Healthy (3/3)"
                        : model.permissionSnapshot.degradedBannerTitle
                )
                LabeledContent("Active Overlays", value: model.activeOverlaySummary)
                LabeledContent("System Appearance", value: model.isSystemDarkMode ? "Dark Mode" : "Light Mode")
                LabeledContent("Reduce Transparency", value: model.isReduceTransparencyEnabled ? "Enabled" : "Off")
                LabeledContent("Connected Displays", value: "\(model.connectedDisplays.count)")
                LabeledContent("Barwise Version", value: "\(model.appVersionDisplay) (Core \(model.coreBridge.version()))")
            } header: {
                Text("System Status")
            }

            SwiftUI.Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Diagnostic Support Report")
                            .font(.subheadline.weight(.medium))
                        Text("Exports recent com.barwise.app Unified Logs and a path-redacted state summary.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Export Report…") {
                        model.exportDiagnosticReport()
                    }
                }

                HStack(spacing: 10) {
                    Button("Rebuild AX Bounds Cache") {
                        model.rebuildBoundsCache()
                    }
                    Button("Re-sync MenuBarAgent") {
                        model.resyncMenuBar()
                    }
                    Spacer()
                    Button(copiedLogCommand ? "Copied Log Command" : "Copy Log Command") {
                        model.onCopyLogCommand?()
                        copiedLogCommand = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            copiedLogCommand = false
                        }
                    }
                }
            } header: {
                Text("Support & Troubleshooting")
            }

            SwiftUI.Section {
                DisclosureGroup(
                    "Developer & Verification Probes",
                    isExpanded: $showDeveloperProbes
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Internal verification utilities used during macOS 27 VM testing.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)

                        HStack(spacing: 10) {
                            Button("Overlay Level Probe HUD…") {
                                model.onOpenOverlayProbeHUD?()
                            }
                            Button("Export Sanitized Plist Fixtures…") {
                                model.onExportSanitizedPlists?()
                            }
                            Button("Run UniFFI Round-Trip Check") {
                                model.onRunUniFFIRoundTrip?()
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .formStyle(.grouped)
    }
}
