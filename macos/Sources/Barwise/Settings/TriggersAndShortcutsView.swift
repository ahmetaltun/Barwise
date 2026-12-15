import BarwiseKit
import SwiftUI

/// Pane 5: Triggers & Shortcuts — Anchor Hover (with its own hover delay!), Empty Menu Bar Space triggers
/// with Accessibility gating, and Global Keyboard Shortcuts with live OS conflict diagnostics.
struct TriggersAndShortcutsView: View {
    @ObservedObject var model: BarwiseSettingsModel

    @State private var confirmResetHotkeys = false

    private var hasAnyShortcutConflict: Bool {
        model.hotkeyRegistrationStatuses.values.contains(where: \.hasProblem)
    }

    var body: some View {
        Form {
            if !model.isAccessibilityTrusted {
                SwiftUI.Section {
                    PermissionInlineGate(
                        title: "\(model.accessibilityPermissionDisplayName) Required for Pointer & Empty-Space Triggers",
                        detail: "Hover Barwise Icon, Empty Menu Bar Space click/hover, and ⌘-drag require \(model.accessibilityPermissionDisplayName) to read menu bar item bounds. Global Keyboard Shortcuts below continue working without it.",
                        buttonTitle: model.isMacOS27_3OrLater ? "Open Protection Override…" : "Grant Accessibility…",
                        action: { model.requestAccessibility() }
                    )
                }
            }

            SwiftUI.Section {
                Toggle(
                    "Hover Barwise Icon to Reveal",
                    isOn: Binding(
                        get: { model.barwiseBarConfig.hoverAnchorToReveal },
                        set: { val in model.updateBarwiseBar { $0.hoverAnchorToReveal = val } }
                    )
                )
                .disabled(!model.isAccessibilityTrusted || model.hideMenuBarIcon)

                if model.barwiseBarConfig.hoverAnchorToReveal {
                    DebouncedSliderRow(
                        title: "Barwise Icon Hover Delay",
                        subtitle: "How long your pointer rests over Barwise's icon before revealing",
                        value: Double(model.barwiseBarConfig.hoverDelayMs),
                        range: 50...1000,
                        step: 50,
                        valueText: { "\(Int($0.rounded())) ms" },
                        onCommit: { val in
                            model.updateBarwiseBar { $0.hoverDelayMs = UInt64(val.rounded()) }
                        }
                    )
                    .disabled(!model.isAccessibilityTrusted || model.hideMenuBarIcon)
                }
            } header: {
                Text("Barwise Menu Bar Icon")
            } footer: {
                Text(
                    model.hideMenuBarIcon
                        ? "Barwise's menu bar icon is currently hidden in General settings. Re-enable it there to click or hover the icon."
                        : "Left-click Barwise's icon anytime to toggle reveal, ⌥-click to include Always Hidden items, or right-click for the management menu."
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SwiftUI.Section {
                Toggle(
                    "Enable ⌘-Drag Direct to Barwise Bar",
                    isOn: Binding(
                        get: { model.commandDragToDrawerEnabled },
                        set: { model.setCommandDragToDrawerEnabled($0) }
                    )
                )
                .disabled(!model.isAccessibilityTrusted)

                Toggle(
                    "Click Empty Menu Bar Space to Reveal",
                    isOn: Binding(
                        get: { model.emptySpaceTriggers.clickEnabled },
                        set: { val in model.updateEmptySpaceTriggers { $0.clickEnabled = val } }
                    )
                )
                .disabled(!model.isAccessibilityTrusted)

                Toggle(
                    "Hover Empty Menu Bar Space to Reveal",
                    isOn: Binding(
                        get: { model.emptySpaceTriggers.hoverEnabled },
                        set: { val in model.updateEmptySpaceTriggers { $0.hoverEnabled = val } }
                    )
                )
                .disabled(!model.isAccessibilityTrusted)

                if model.emptySpaceTriggers.hoverEnabled {
                    DebouncedSliderRow(
                        title: "Empty-Space Hover Delay",
                        subtitle: "How long your pointer rests in empty menu bar space before revealing",
                        value: Double(model.emptySpaceTriggers.hoverDelayMs),
                        range: 50...1000,
                        step: 50,
                        valueText: { "\(Int($0.rounded())) ms" },
                        onCommit: { val in
                            model.updateEmptySpaceTriggers { $0.hoverDelayMs = UInt64(val.rounded()) }
                        }
                    )
                    .disabled(!model.isAccessibilityTrusted)
                }
            } header: {
                Text("Empty Menu Bar Space Triggers")
            } footer: {
                Text("Right-clicking (or ⌃-clicking) empty menu bar space opens Barwise's menu automatically; click and hover reveal are opt-in. All empty-space triggers exclude app menus, status icons, system indicators, and the notch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SwiftUI.Section {
                if hasAnyShortcutConflict {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("One or more shortcuts could not be registered with macOS because another app or system shortcut already uses that key combination. Select an alternate shortcut below.")
                            .font(.caption)
                            .foregroundStyle(.primary)
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                ForEach(model.hotkeys, id: \.action) { binding in
                    let status = registrationStatus(for: binding)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 10) {
                            Toggle(
                                hotkeyActionTitle(binding.action),
                                isOn: Binding(
                                    get: { binding.enabled },
                                    set: { model.setHotkeyEnabled(binding.action, enabled: $0) }
                                )
                            )

                            Spacer()

                            statusBadge(for: status)

                            Picker(
                                "",
                                selection: Binding(
                                    get: { binding.displayLabel },
                                    set: { newLabel in
                                        if let preset = HotkeyPresetOption.presets(for: binding.action)
                                            .first(where: { $0.label == newLabel })
                                        {
                                            model.setHotkeyPreset(binding.action, preset: preset)
                                        }
                                    }
                                )
                            ) {
                                let presets = HotkeyPresetOption.presets(for: binding.action)
                                if !presets.contains(where: { $0.label == binding.displayLabel }) {
                                    Text(binding.displayLabel).tag(binding.displayLabel)
                                }
                                ForEach(presets, id: \.label) { preset in
                                    Text(preset.label).tag(preset.label)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 112)
                            .disabled(!binding.enabled)
                        }

                        if status.hasProblem {
                            Text(status.detailMessage)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .padding(.leading, 22)
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack {
                    Button("Reset Default Shortcuts…") {
                        confirmResetHotkeys = true
                    }
                    Spacer()
                    Text("Defaults: ⌃⌥B, ⌃⌥⇧B, ⌃⌥⌘K, ⌃⌥P")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            } header: {
                Text("Global Keyboard Shortcuts")
            } footer: {
                Text("Registered natively via macOS hotkeys — requires zero Input Monitoring permission.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Reset Keyboard Shortcuts to Defaults?",
            isPresented: $confirmResetHotkeys,
            titleVisibility: .visible
        ) {
            Button("Reset Shortcuts", role: .destructive) {
                model.resetDefaultHotkeys()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All four global shortcuts will be re-enabled and reset to ⌃⌥B, ⌃⌥⇧B, ⌃⌥⌘K, and ⌃⌥P.")
        }
    }

    // MARK: - Helpers

    private func registrationStatus(for binding: HotkeyBinding) -> HotkeyRegistrationStatus {
        if !binding.enabled {
            return .disabled
        }
        return model.hotkeyRegistrationStatuses[binding.action] ?? .registered
    }

    @ViewBuilder
    private func statusBadge(for status: HotkeyRegistrationStatus) -> some View {
        switch status {
        case .registered:
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
                .help(status.detailMessage)
        case .disabled:
            Text("Off")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        case .conflict, .invalid:
            HStack(spacing: 3) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(status.shortLabel)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.15), in: Capsule())
            .help(status.detailMessage)
        }
    }

    private func hotkeyActionTitle(_ action: HotkeyAction) -> String {
        switch action {
        case .toggleReveal: return "Toggle Barwise Bar / Reveal"
        case .toggleRevealAlwaysHidden: return "Reveal + Always Hidden"
        case .quickSearch: return "Open Quick Keyboard Search"
        case .togglePresentationMode: return "Toggle Presentation Mode"
        }
    }
}
