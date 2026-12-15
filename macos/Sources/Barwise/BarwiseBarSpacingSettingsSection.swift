import BarwiseKit
import SwiftUI

/// Horizontal (left/right) item spacing controls for the floating Barwise Bar,
/// embedded inside **Appearance → Barwise Bar Floating Panel Styling**.
///
/// Supports **Match Menu Bar** (default) or **Independent** (`Tiny` / `Small` / `Normal` / `Wide` / `Custom`),
/// with a single live proportional preview strip and instant real-time updates to any open Barwise Bar.
struct BarwiseBarSpacingSettingsSection: View {
    @ObservedObject var model: BarwiseSettingsModel

    @State private var draftSpacingPt: Double = 16
    @State private var draftHoverPaddingPt: Double = 16
    @State private var isDraggingSlider: Bool = false

    private static let sampleFloatingSymbols: [String] = [
        "wifi",
        "bolt.fill",
        "waveform",
        "tray.full.fill",
        "gearshape.fill",
    ]

    private var spacingMode: BarwiseBarSpacingMode {
        model.barwiseBarConfig.spacingMode
    }

    private var independentConfig: MenuBarSpacingConfig {
        model.barwiseBarConfig.independentSpacing
    }

    private var previewSpacingPt: Double {
        if isDraggingSlider && spacingMode == .independent && independentConfig.preset == .custom {
            return draftSpacingPt
        }
        return Double(model.resolvedBarwiseBarSpacing.effectiveSpacingPt)
    }

    private var previewHoverPaddingPt: Double {
        if isDraggingSlider && spacingMode == .independent && independentConfig.preset == .custom {
            return independentConfig.linkSelectionPadding
                ? draftSpacingPt
                : draftHoverPaddingPt
        }
        return Double(model.resolvedBarwiseBarSpacing.effectiveHoverPaddingPt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Barwise Bar Item Spacing")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(currentValueBadge)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }

            Picker(
                "Barwise Bar Spacing Mode",
                selection: Binding(
                    get: { model.barwiseBarConfig.spacingMode },
                    set: { mode in
                        model.setBarwiseBarSpacingMode(mode)
                    }
                )
            ) {
                Text("Match Menu Bar").tag(BarwiseBarSpacingMode.matchMenuBar)
                Text("Independent").tag(BarwiseBarSpacingMode.independent)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            // Single live proportional floating bar preview strip
            liveFloatingPreviewStrip

            if spacingMode == .matchMenuBar {
                Text("Automatically mirrors Menu Bar Item Spacing (\(model.resolvedBarwiseBarSpacing.effectiveSpacingPt) pt) and updates the floating Barwise Bar immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Picker(
                    "Floating Bar Preset",
                    selection: Binding(
                        get: { model.barwiseBarConfig.independentSpacing.preset },
                        set: { preset in
                            model.selectBarwiseBarSpacingPreset(preset)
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
                    Text("Normal (16 pt)")
                    Spacer()
                    Text("Wide (24 pt)")
                    Spacer()
                    Text("Custom (0–32 pt)")
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 2)

                if independentConfig.preset == .custom {
                    customFloatingSpacingControls
                }

                HStack(spacing: 8) {
                    Text("Updates the floating Barwise Bar instantaneously — no relaunch required.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if independentConfig.preset != .normal {
                        Button("Reset to Normal") {
                            model.selectBarwiseBarSpacingPreset(.normal)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .onAppear {
            syncDraftsFromModel()
        }
        .onChange(of: model.barwiseBarConfig.independentSpacing) { _, _ in
            if !isDraggingSlider {
                syncDraftsFromModel()
            }
        }
    }

    // MARK: - Single Live Floating Bar Preview Strip

    private var liveFloatingPreviewStrip: some View {
        let isDark = model.isSystemDarkMode
        let iconSize: CGFloat = 17
        let tileWidth = iconSize + CGFloat(previewSpacingPt)
        let hoverWidth = iconSize + CGFloat(previewHoverPaddingPt)

        return HStack {
            Spacer(minLength: 0)

            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    ForEach(Array(Self.sampleFloatingSymbols.enumerated()), id: \.offset) { index, symbol in
                        let isHoveredSample = (index == 2)
                        ZStack {
                            if isHoveredSample {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.accentColor.opacity(isDark ? 0.36 : 0.24))
                                    .frame(width: hoverWidth, height: 24)
                            }
                            Image(systemName: symbol)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(isDark ? Color.white.opacity(0.94) : Color.black.opacity(0.86))
                                .frame(width: iconSize, height: iconSize)
                        }
                        .frame(width: tileWidth, height: 26)
                    }
                }
                .animation(.easeOut(duration: 0.12), value: tileWidth)
                .animation(.easeOut(duration: 0.12), value: hoverWidth)

                Divider()
                    .frame(height: 16)

                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        isDark
                            ? Color(red: 0.14, green: 0.15, blue: 0.18)
                            : Color(red: 0.94, green: 0.95, blue: 0.97)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.11),
                        lineWidth: 0.75
                    )
            )

            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Floating Barwise Bar item spacing preview: \(currentValueBadge)")
    }

    // MARK: - Custom Floating Spacing Controls

    private var customFloatingSpacingControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Left & Right Item Spacing")
                        .font(.subheadline.weight(.medium))
                    Text("\(Int(draftSpacingPt.rounded())) pt total (\(formattedHalf(draftSpacingPt)) pt each side)")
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
                            pushLivePreview()
                        } else {
                            commitCustomValues()
                        }
                    }
                )
                .frame(width: 170)
                .onChange(of: draftSpacingPt) { _, newValue in
                    if independentConfig.linkSelectionPadding {
                        draftHoverPaddingPt = newValue
                    }
                    if isDraggingSlider {
                        pushLivePreview()
                    }
                }

                Stepper(
                    value: Binding(
                        get: { Int(draftSpacingPt.rounded()) },
                        set: { newVal in
                            draftSpacingPt = Double(min(max(0, newVal), 32))
                            if independentConfig.linkSelectionPadding {
                                draftHoverPaddingPt = draftSpacingPt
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
                "Match Hover Highlight Padding",
                isOn: Binding(
                    get: { independentConfig.linkSelectionPadding },
                    set: { linked in
                        if linked {
                            draftHoverPaddingPt = draftSpacingPt
                        }
                        model.applyCustomBarwiseBarSpacing(
                            spacingPt: UInt32(draftSpacingPt.rounded()),
                            linkHoverPadding: linked,
                            hoverPaddingPt: UInt32(draftHoverPaddingPt.rounded())
                        )
                    }
                )
            )
            .font(.subheadline)

            if !independentConfig.linkSelectionPadding {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Hover Highlight Padding")
                            .font(.subheadline.weight(.medium))
                        Text("\(Int(draftHoverPaddingPt.rounded())) pt horizontal highlight pill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Slider(
                        value: $draftHoverPaddingPt,
                        in: 0...32,
                        step: 1,
                        onEditingChanged: { editing in
                            isDraggingSlider = editing
                            if editing {
                                pushLivePreview()
                            } else {
                                commitCustomValues()
                            }
                        }
                    )
                    .frame(width: 170)
                    .onChange(of: draftHoverPaddingPt) { _, _ in
                        if isDraggingSlider {
                            pushLivePreview()
                        }
                    }

                    Stepper(
                        value: Binding(
                            get: { Int(draftHoverPaddingPt.rounded()) },
                            set: { newVal in
                                draftHoverPaddingPt = Double(min(max(0, newVal), 32))
                                commitCustomValues()
                            }
                        ),
                        in: 0...32,
                        step: 1
                    ) {
                        Text("\(Int(draftHoverPaddingPt.rounded())) pt")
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
                    Text("Values below 4 pt pack icons tightly and may make neighboring tiles harder to click.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Helpers

    private var currentValueBadge: String {
        if spacingMode == .matchMenuBar {
            let s = model.resolvedBarwiseBarSpacing.effectiveSpacingPt
            let p = model.resolvedBarwiseBarSpacing.effectiveHoverPaddingPt
            if s == p {
                return "Match Menu Bar (\(s) pt)"
            }
            return "Match Menu Bar (\(s) / \(p) pt)"
        }

        switch independentConfig.preset {
        case .tiny:
            return "Tiny (4 pt)"
        case .small:
            return "Small (8 pt)"
        case .normal:
            return "Normal (16 pt)"
        case .wide:
            return "Wide (24 pt)"
        case .custom:
            let s = Int(previewSpacingPt.rounded())
            let p = Int(previewHoverPaddingPt.rounded())
            if independentConfig.linkSelectionPadding || s == p {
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
        let cfg = independentConfig
        draftSpacingPt = Double(cfg.customSpacingPt)
        draftHoverPaddingPt = Double(cfg.linkSelectionPadding ? cfg.customSpacingPt : cfg.customSelectionPaddingPt)
    }

    private func pushLivePreview() {
        let spacing = UInt32(min(max(0, Int(draftSpacingPt.rounded())), 32))
        let linked = independentConfig.linkSelectionPadding
        let hover = linked
            ? spacing
            : UInt32(min(max(0, Int(draftHoverPaddingPt.rounded())), 32))
        model.previewLiveBarwiseBarSpacing(
            ResolvedBarwiseBarSpacing(
                effectiveSpacingPt: spacing,
                effectiveHoverPaddingPt: hover,
                matchesMenuBar: false,
                activePreset: .custom
            )
        )
    }

    private func commitCustomValues() {
        let spacing = UInt32(min(max(0, Int(draftSpacingPt.rounded())), 32))
        let linked = independentConfig.linkSelectionPadding
        let hover = linked
            ? spacing
            : UInt32(min(max(0, Int(draftHoverPaddingPt.rounded())), 32))
        model.previewLiveBarwiseBarSpacing(nil)
        model.applyCustomBarwiseBarSpacing(
            spacingPt: spacing,
            linkHoverPadding: linked,
            hoverPaddingPt: hover
        )
    }
}
