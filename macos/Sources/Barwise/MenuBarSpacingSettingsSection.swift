import AppKit
import BarwiseKit
import SwiftUI

/// Horizontal (left/right) top menu bar item spacing section hosted in **Appearance**.
///
/// Offers 4 curated presets (`Tiny`, `Small`, `Normal`, `Wide`) plus fully user-customizable
/// `Custom` sliders (`NSStatusItemSpacing` and optional independent `NSStatusItemSelectionPadding`),
/// paired with a single live proportional preview strip and safe baseline restore controls.
struct MenuBarSpacingSettingsSection: View {
    @ObservedObject var model: BarwiseSettingsModel

    @State private var draftSpacingPt: Double = 16
    @State private var draftSelectionPaddingPt: Double = 16
    @State private var isDraggingSlider: Bool = false
    @State private var copiedUndoCommand: Bool = false

    private static let sampleThirdPartySymbols: [String] = [
        "cube.fill",
        "sparkle",
        "waveform",
        "cpu",
        "paperplane.fill",
    ]

    private var activePreset: MenuBarSpacingPreset {
        model.menuBarSpacingConfig.preset
    }

    private var previewSpacingPt: Double {
        if isDraggingSlider && activePreset == .custom {
            return draftSpacingPt
        }
        return Double(model.menuBarSpacingPlan.effectivePreviewSpacingPt)
    }

    private var previewSelectionPaddingPt: Double {
        if isDraggingSlider && activePreset == .custom {
            return model.menuBarSpacingConfig.linkSelectionPadding
                ? draftSpacingPt
                : draftSelectionPaddingPt
        }
        return Double(model.menuBarSpacingPlan.effectivePreviewSelectionPaddingPt)
    }

    var body: some View {
        SwiftUI.Section("Menu Bar Item Spacing") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Adjust horizontal left and right space around third-party menu bar items.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(currentValueBadge)
                        .font(.caption.monospacedDigit().weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }

                // Single live proportional menu bar preview strip
                liveSpacingPreviewStrip

                // 5-mode selector: Tiny | Small | Normal | Wide | Custom
                Picker(
                    "Spacing Preset",
                    selection: Binding(
                        get: { model.menuBarSpacingConfig.preset },
                        set: { preset in
                            model.selectMenuBarSpacingPreset(preset)
                        }
                    )
                ) {
                    Text("Tiny").tag(MenuBarSpacingPreset.tiny)
                    Text("Small").tag(MenuBarSpacingPreset.small)
                    Text("Normal").tag(MenuBarSpacingPreset.normal)
                    Text("Wide").tag(MenuBarSpacingPreset.wide)
                    Text("Custom").tag(MenuBarSpacingPreset.custom)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                HStack {
                    Text("Tiny (4 pt)")
                    Spacer()
                    Text("Small (8 pt)")
                    Spacer()
                    Text("Normal (Default)")
                    Spacer()
                    Text("Wide (24 pt)")
                    Spacer()
                    Text("Custom (0–32 pt)")
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 2)

                if activePreset == .custom {
                    customSpacingControls
                }

                statusBanner

                actionRow
            }
            .padding(.vertical, 4)
        }
        .onAppear {
            syncDraftsFromModel()
        }
        .onChange(of: model.menuBarSpacingConfig) { _, _ in
            if !isDraggingSlider {
                syncDraftsFromModel()
            }
        }
    }

    // MARK: - Single Live Preview Strip

    private var liveSpacingPreviewStrip: some View {
        let isDark = model.isSystemDarkMode
        let itemHorizontalPadding = max(0, previewSpacingPt / 2.0)
        let highlightHorizontalPadding = max(1, previewSelectionPaddingPt / 2.0)

        return ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isDark
                        ? Color(red: 0.13, green: 0.14, blue: 0.16)
                        : Color(red: 0.93, green: 0.94, blue: 0.96)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                            lineWidth: 0.75
                        )
                )

            HStack(spacing: 0) {
                HStack(spacing: 9) {
                    Image(systemName: "apple.logo")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Finder")
                        .font(.system(size: 11, weight: .semibold))
                    Text("File")
                        .font(.system(size: 11))
                    Text("Edit")
                        .font(.system(size: 11))
                }
                .foregroundStyle(isDark ? Color.white.opacity(0.72) : Color.black.opacity(0.70))

                Spacer(minLength: 12)

                // Third-party status items (respond to NSStatusItemSpacing / SelectionPadding)
                HStack(spacing: 0) {
                    ForEach(Array(Self.sampleThirdPartySymbols.enumerated()), id: \.offset) { index, symbol in
                        let isSelectedSample = (index == 2)
                        ZStack {
                            if isSelectedSample {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.accentColor.opacity(isDark ? 0.42 : 0.28))
                                    .padding(.horizontal, max(0, itemHorizontalPadding - highlightHorizontalPadding))
                                    .frame(height: 20)
                            }
                            Image(systemName: symbol)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.88))
                                .frame(width: 15, height: 18)
                                .padding(.horizontal, itemHorizontalPadding)
                        }
                    }
                }
                .animation(.easeOut(duration: 0.14), value: itemHorizontalPadding)
                .animation(.easeOut(duration: 0.14), value: highlightHorizontalPadding)

                // Apple built-in cluster (fixed native spacing on macOS 27)
                HStack(spacing: 12) {
                    Image(systemName: "switch.2")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("9:41")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(isDark ? Color.white.opacity(0.88) : Color.black.opacity(0.82))
                .padding(.leading, 12)
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 30)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Menu bar item spacing preview: \(currentValueBadge)")
    }

    // MARK: - Custom Controls

    private var customSpacingControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Left & Right Item Spacing")
                        .font(.subheadline.weight(.medium))
                    Text("NSStatusItemSpacing (\(Int(draftSpacingPt.rounded())) pt total, \(formattedHalf(draftSpacingPt)) pt each side)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Slider(
                    value: $draftSpacingPt,
                    in: 0...32,
                    step: 1,
                    onEditingChanged: { editing in
                        isDraggingSlider = editing
                        if editing {
                            pushLiveFloatingPreviewIfMatched()
                        } else {
                            model.previewLiveBarwiseBarSpacing(nil)
                            commitCustomValues()
                        }
                    }
                )
                .frame(width: 170)
                .onChange(of: draftSpacingPt) { _, newVal in
                    if model.menuBarSpacingConfig.linkSelectionPadding {
                        draftSelectionPaddingPt = newVal
                    }
                    if isDraggingSlider {
                        pushLiveFloatingPreviewIfMatched()
                    }
                }

                Stepper(
                    value: Binding(
                        get: { Int(draftSpacingPt.rounded()) },
                        set: { newVal in
                            draftSpacingPt = Double(min(max(0, newVal), 32))
                            if model.menuBarSpacingConfig.linkSelectionPadding {
                                draftSelectionPaddingPt = draftSpacingPt
                            }
                            commitCustomValues()
                        }
                    ),
                    in: 0...32,
                    step: 1
                ) {
                    Text("\(Int(draftSpacingPt.rounded())) pt")
                        .font(.caption.monospacedDigit())
                        .frame(width: 34, alignment: .trailing)
                }
                .controlSize(.small)
            }

            Toggle(
                "Match Selection Highlight Padding",
                isOn: Binding(
                    get: { model.menuBarSpacingConfig.linkSelectionPadding },
                    set: { linked in
                        if linked {
                            draftSelectionPaddingPt = draftSpacingPt
                        }
                        model.applyCustomMenuBarSpacing(
                            spacingPt: UInt32(draftSpacingPt.rounded()),
                            linkSelectionPadding: linked,
                            selectionPaddingPt: UInt32(draftSelectionPaddingPt.rounded())
                        )
                    }
                )
            )
            .font(.subheadline)

            if !model.menuBarSpacingConfig.linkSelectionPadding {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Selection Highlight Padding")
                            .font(.subheadline.weight(.medium))
                        Text("NSStatusItemSelectionPadding (\(Int(draftSelectionPaddingPt.rounded())) pt)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Slider(
                        value: $draftSelectionPaddingPt,
                        in: 0...32,
                        step: 1,
                        onEditingChanged: { editing in
                            isDraggingSlider = editing
                            if editing {
                                pushLiveFloatingPreviewIfMatched()
                            } else {
                                model.previewLiveBarwiseBarSpacing(nil)
                                commitCustomValues()
                            }
                        }
                    )
                    .frame(width: 170)
                    .onChange(of: draftSelectionPaddingPt) { _, _ in
                        if isDraggingSlider {
                            pushLiveFloatingPreviewIfMatched()
                        }
                    }

                    Stepper(
                        value: Binding(
                            get: { Int(draftSelectionPaddingPt.rounded()) },
                            set: { newVal in
                                draftSelectionPaddingPt = Double(min(max(0, newVal), 32))
                                commitCustomValues()
                            }
                        ),
                        in: 0...32,
                        step: 1
                    ) {
                        Text("\(Int(draftSelectionPaddingPt.rounded())) pt")
                            .font(.caption.monospacedDigit())
                            .frame(width: 34, alignment: .trailing)
                    }
                    .controlSize(.small)
                }
            }

            if Int(draftSpacingPt.rounded()) < 4 {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                    Text("Values below 4 pt pack icons tightly and may make neighboring items harder to click.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Status Banner & Actions

    private var statusBanner: some View {
        let status = model.menuBarSpacingStatus
        let tint: Color
        let icon: String
        switch status.kind {
        case .systemDefault:
            tint = .secondary
            icon = "checkmark.circle"
        case .applied:
            tint = .blue
            icon = "checkmark.circle.fill"
        case .outOfSync:
            tint = .orange
            icon = "arrow.triangle.2.circlepath.circle.fill"
        case .globalShadowWarning:
            tint = .orange
            icon = "exclamationmark.triangle.fill"
        }

        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .font(.caption)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(status.headline)
                    .font(.caption.weight(.semibold))
                Text(status.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if status.kind == .outOfSync {
                Button("Sync Now") {
                    model.applyCurrentMenuBarSpacingToSystem()
                }
                .font(.caption)
                .controlSize(.small)
            }
        }
        .padding(8)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            if model.menuBarSpacingStatus.hasSavedBaseline && !model.menuBarSpacingBaselineMatchesDefault {
                let baselineLabel = model.menuBarSpacingBaselineLabel ?? "Original"
                Button("Restore Pre-Barwise (\(baselineLabel))") {
                    model.restorePreBarwiseMenuBarSpacing()
                }
                .controlSize(.small)
                .help("Restore the exact pre-Barwise spacing (\(baselineLabel)) captured before Barwise's first edit")
            }

            if activePreset != .normal || !model.menuBarSpacingStatus.matchesDesired {
                Button("macOS Default (~16 pt)") {
                    if model.menuBarSpacingBaselineMatchesDefault {
                        model.restorePreBarwiseMenuBarSpacing()
                    } else {
                        model.resetMenuBarSpacingToNormal()
                    }
                }
                .controlSize(.small)
                .help("Remove per-Mac spacing overrides to restore native macOS default spacing (~16 pt)")
            }

            if model.hasUnappliedSpacingChanges {
                Button("Relaunch Barwise") {
                    model.relaunchBarwise()
                }
                .controlSize(.small)
                .help("Relaunch Barwise to preview updated spacing on Barwise's own icon immediately; other apps adopt it when they relaunch or after Log Out")
            }

            Spacer()

            Button(copiedUndoCommand ? "Copied Undo Command" : "Copy Undo Command") {
                let cmd = "defaults -currentHost delete -g NSStatusItemSpacing; defaults -currentHost delete -g NSStatusItemSelectionPadding"
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(cmd, forType: .string)
                copiedUndoCommand = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    copiedUndoCommand = false
                }
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
            .help("Copy the Terminal command that removes Barwise's currentHost spacing keys")
        }
    }

    // MARK: - Helpers

    private var currentValueBadge: String {
        switch activePreset {
        case .normal:
            return "Normal (~16 pt)"
        case .tiny:
            return "Tiny (4 pt)"
        case .small:
            return "Small (8 pt)"
        case .wide:
            return "Wide (24 pt)"
        case .custom:
            let s = Int(previewSpacingPt.rounded())
            let p = Int(previewSelectionPaddingPt.rounded())
            if model.menuBarSpacingConfig.linkSelectionPadding || s == p {
                return "Custom (\(s) pt)"
            }
            return "Custom (\(s) pt / \(p) pt)"
        }
    }

    private func formattedHalf(_ total: Double) -> String {
        let half = total / 2.0
        if half.rounded() == half {
            return "\(Int(half))"
        }
        return String(format: "%.1f", half)
    }

    private func syncDraftsFromModel() {
        let cfg = model.menuBarSpacingConfig
        draftSpacingPt = Double(cfg.customSpacingPt)
        draftSelectionPaddingPt = Double(cfg.linkSelectionPadding ? cfg.customSpacingPt : cfg.customSelectionPaddingPt)
    }

    private func pushLiveFloatingPreviewIfMatched() {
        guard model.barwiseBarConfig.spacingMode == .matchMenuBar else { return }
        let spacing = UInt32(min(max(0, Int(draftSpacingPt.rounded())), 32))
        let linked = model.menuBarSpacingConfig.linkSelectionPadding
        let padding = linked
            ? spacing
            : UInt32(min(max(0, Int(draftSelectionPaddingPt.rounded())), 32))
        model.previewLiveBarwiseBarSpacing(
            ResolvedBarwiseBarSpacing(
                effectiveSpacingPt: spacing,
                effectiveHoverPaddingPt: padding,
                matchesMenuBar: true,
                activePreset: .custom
            )
        )
    }

    private func commitCustomValues() {
        let spacing = UInt32(min(max(0, Int(draftSpacingPt.rounded())), 32))
        let linked = model.menuBarSpacingConfig.linkSelectionPadding
        let padding = linked
            ? spacing
            : UInt32(min(max(0, Int(draftSelectionPaddingPt.rounded())), 32))
        model.applyCustomMenuBarSpacing(
            spacingPt: spacing,
            linkSelectionPadding: linked,
            selectionPaddingPt: padding
        )
    }
}
