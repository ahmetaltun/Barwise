import AppKit
import BarwiseKit
import SwiftUI

/// Pane 3: Barwise Bar — Single source of truth for the floating secondary menu bar's
/// live preview, position, auto-hide behavior, density/padding, spacing, and surface theme.
struct BarwiseBarSettingsView: View {
    @ObservedObject var model: BarwiseSettingsModel

    @State private var editingBarDarkMode: Bool = false
    @State private var didInitMode = false
    @State private var liveIconSizeDraft: Double?
    @State private var liveHorizontalPaddingDraft: Double?
    @State private var liveVerticalPaddingDraft: Double?
    @State private var liveBarStyleDraft: BarwiseBarStyle?

    private var customTheme: CustomBarwiseBarTheme {
        model.appearanceConfig.customBarwiseBarTheme
    }

    private var editedBarStyle: BarwiseBarStyle {
        if let liveBarStyleDraft {
            return liveBarStyleDraft
        }
        return editingBarDarkMode ? customTheme.dark : customTheme.light
    }

    private var autoHideDelayApplies: Bool {
        switch model.barwiseBarConfig.autoHide {
        case .pointerLeave, .delayedTimer:
            return true
        case .outsideClickOrEscape:
            return model.barwiseBarConfig.hoverAnchorToReveal || model.emptySpaceTriggers.hoverEnabled
        case .manualToggle:
            return false
        }
    }

    var body: some View {
        Form {
            SwiftUI.Section {
                VStack(alignment: .leading, spacing: 10) {
                    liveFloatingBarCard

                    HStack(spacing: 10) {
                        Toggle(
                            "Keep Live Barwise Bar Open While Editing",
                            isOn: Binding(
                                get: { model.isBarwiseBarPreviewPinned },
                                set: { model.setBarwiseBarPreviewPinned($0) }
                            )
                        )
                        .disabled(model.isPaused || model.isPresentationActive)

                        Spacer()
                    }

                    if model.isPaused || model.isPresentationActive {
                        Text("Live Barwise Bar preview is unavailable while Barwise is Paused or in Presentation Mode.")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else {
                        Text("Pinning keeps the real floating Barwise Bar visible on screen while you adjust size, labels, spacing, and theme. It closes automatically when you leave this page.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Live Preview")
            }

            SwiftUI.Section {
                Picker(
                    "Panel Position",
                    selection: Binding(
                        get: { model.barwiseBarConfig.position },
                        set: { newValue in model.updateBarwiseBar { $0.position = newValue } }
                    )
                ) {
                    Text("Under Barwise Icon").tag(BarwiseBarPosition.underIcon)
                    Text("Centered Under Notch").tag(BarwiseBarPosition.underNotch)
                    Text("Right Edge").tag(BarwiseBarPosition.rightEdge)
                    Text("At Cursor").tag(BarwiseBarPosition.atCursor)
                }

                if model.barwiseBarConfig.position == .underNotch {
                    Text("On displays without a camera notch, Barwise centers the panel cleanly below the middle of the menu bar.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if model.barwiseBarConfig.position == .underIcon && model.hideMenuBarIcon {
                    Text("Barwise's menu bar icon is currently hidden, so Barwise Bar aligns to the right edge of the menu bar.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Picker(
                    "Auto-Hide Behavior",
                    selection: Binding(
                        get: { model.barwiseBarConfig.autoHide },
                        set: { newValue in model.updateBarwiseBar { $0.autoHide = newValue } }
                    )
                ) {
                    Text("Outside Click or Esc").tag(AutoHideStrategy.outsideClickOrEscape)
                    Text("Pointer Leaves Panel").tag(AutoHideStrategy.pointerLeave)
                    Text("Delayed Timer").tag(AutoHideStrategy.delayedTimer)
                    Text("Manual Toggle Only").tag(AutoHideStrategy.manualToggle)
                }

                Text(autoHideExplanation(for: model.barwiseBarConfig.autoHide))
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if autoHideDelayApplies {
                    DebouncedSliderRow(
                        title: "Auto-Hide Delay",
                        subtitle: autoHideDelaySubtitle,
                        value: Double(model.barwiseBarConfig.autoHideDelayMs),
                        range: 200...5000,
                        step: 100,
                        valueText: { "\(Int($0.rounded())) ms" },
                        onCommit: { val in
                            model.updateBarwiseBar { $0.autoHideDelayMs = UInt64(val.rounded()) }
                        }
                    )
                }
            } header: {
                Text("Position & Auto-Hide")
            }

            SwiftUI.Section {
                DebouncedSliderRow(
                    title: "Icon Size",
                    value: Double(model.barwiseBarConfig.iconSizePt),
                    range: 16...36,
                    step: 2,
                    valueText: { "\(Int($0.rounded())) pt" },
                    onLiveChange: { liveIconSizeDraft = $0 },
                    onCommit: { val in
                        liveIconSizeDraft = nil
                        model.updateBarwiseBar { $0.iconSizePt = UInt32(val.rounded()) }
                    }
                )

                Toggle(
                    "Show App / Item Labels Under Icons",
                    isOn: Binding(
                        get: { model.barwiseBarConfig.showLabels },
                        set: { val in model.updateBarwiseBar { $0.showLabels = val } }
                    )
                )

                DebouncedSliderRow(
                    title: "Horizontal Padding",
                    subtitle: "Inner left & right breathing room inside the floating strip",
                    value: Double(model.barwiseBarConfig.horizontalPaddingPt),
                    range: 0...32,
                    step: 1,
                    valueText: { "\(Int($0.rounded())) pt" },
                    onLiveChange: { liveHorizontalPaddingDraft = $0 },
                    onCommit: { val in
                        liveHorizontalPaddingDraft = nil
                        model.updateBarwiseBar { $0.horizontalPaddingPt = UInt32(val.rounded()) }
                    }
                )

                DebouncedSliderRow(
                    title: "Vertical Padding",
                    subtitle: "Inner top & bottom breathing room inside the floating strip",
                    value: Double(model.barwiseBarConfig.verticalPaddingPt),
                    range: 0...24,
                    step: 1,
                    valueText: { "\(Int($0.rounded())) pt" },
                    onLiveChange: { liveVerticalPaddingDraft = $0 },
                    onCommit: { val in
                        liveVerticalPaddingDraft = nil
                        model.updateBarwiseBar { $0.verticalPaddingPt = UInt32(val.rounded()) }
                    }
                )
            } header: {
                Text("Layout & Density")
            }

            SwiftUI.Section {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: model.isScreenRecordingGranted ? "sparkles.tv.fill" : "photo.on.rectangle.angled")
                        .foregroundStyle(model.isScreenRecordingGranted ? .green : .secondary)
                        .font(.title3)
                        .frame(width: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Native Menu Bar Widgets & Live Metrics")
                                .font(.subheadline.weight(.medium))
                            Text(model.isScreenRecordingGranted ? "Active" : "Optional")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(
                                    (model.isScreenRecordingGranted ? Color.green : Color.secondary).opacity(0.15),
                                    in: Capsule()
                                )
                                .foregroundStyle(model.isScreenRecordingGranted ? .green : .secondary)
                        }
                        Text(
                            model.isScreenRecordingGranted
                                ? "Captures crisp native menu bar graphics (e.g. Stats speeds, AlDente battery, TG Pro temps) alongside live AX readouts."
                                : "Grant optional Screen Recording access to render custom menu bar widgets like Stats & AlDente instead of generic app icons. Live text readouts work automatically without it."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                    }

                    Spacer(minLength: 8)

                    if model.isScreenRecordingGranted {
                        Button("Refresh Now") {
                            model.captureVisibleWidgetsNow()
                        }
                        .controlSize(.small)
                    } else {
                        HStack(spacing: 6) {
                            Button("Enable Live Visuals…") {
                                model.requestScreenRecordingAccess()
                            }
                            .controlSize(.small)

                            Button("Quit & Reopen") {
                                model.relaunchBarwise()
                            }
                            .controlSize(.small)
                            .help("Relaunch Barwise after toggling Screen & System Audio Recording ON in System Settings")
                        }
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Text("Live Menu Bar Visuals")
            }

            SwiftUI.Section {
                BarwiseBarSpacingSettingsSection(model: model)
            } header: {
                Text("Item Spacing")
            }

            SwiftUI.Section {
                Picker(
                    "Barwise Bar Theme",
                    selection: Binding(
                        get: { model.appearanceConfig.barwiseBarThemeMode },
                        set: { mode in
                            liveBarStyleDraft = nil
                            model.updateBarwiseBarTheme(
                                mode: mode,
                                customTheme: model.appearanceConfig.customBarwiseBarTheme
                            )
                        }
                    )
                ) {
                    Text("Match Menu Bar").tag(BarwiseBarThemeMode.matchMenuBar)
                    Text("Custom Theme").tag(BarwiseBarThemeMode.custom)
                }
                .pickerStyle(.segmented)

                if model.appearanceConfig.barwiseBarThemeMode == .matchMenuBar {
                    Text("Inherits the active Menu Bar Appearance fill, border, foreground brightness, and Light/Dark style while keeping its floating rounded shape. Falls back to native macOS Liquid Glass when Menu Bar Styling is Off.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    barwiseBarCustomThemeEditor
                }
            } header: {
                Text("Surface Theme")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if !didInitMode {
                didInitMode = true
                editingBarDarkMode = model.isSystemDarkMode
            }
        }
        .onDisappear {
            liveIconSizeDraft = nil
            liveHorizontalPaddingDraft = nil
            liveVerticalPaddingDraft = nil
            liveBarStyleDraft = nil
            model.clearLiveAppearancePreviews()
            if model.isBarwiseBarPreviewPinned {
                model.setBarwiseBarPreviewPinned(false)
            }
        }
    }

    // MARK: - Live Preview Strip

    private var liveFloatingBarCard: some View {
        let iconSize = CGFloat(liveIconSizeDraft ?? Double(model.barwiseBarConfig.iconSizePt))
        let hPad = CGFloat(liveHorizontalPaddingDraft ?? Double(model.barwiseBarConfig.horizontalPaddingPt))
        let vPad = CGFloat(liveVerticalPaddingDraft ?? Double(model.barwiseBarConfig.verticalPaddingPt))
        let spacingPt = CGFloat(model.resolvedBarwiseBarSpacing.effectiveSpacingPt)
        let showLabels = model.barwiseBarConfig.showLabels
        let previewDark = model.appearanceConfig.barwiseBarThemeMode == .custom
            ? editingBarDarkMode
            : model.isSystemDarkMode
        let previewResolvedBar: ResolvedBarwiseBarStyle = {
            if model.appearanceConfig.barwiseBarThemeMode == .custom {
                var cfg = model.appearanceConfig
                if editingBarDarkMode {
                    cfg.customBarwiseBarTheme.dark = editedBarStyle
                } else {
                    cfg.customBarwiseBarTheme.light = editedBarStyle
                }
                return model.coreBridge.resolveActiveBarwiseBarStyle(config: cfg, isDarkMode: editingBarDarkMode)
            }
            return model.coreBridge.resolveActiveBarwiseBarStyle(
                config: model.appearanceConfig,
                isDarkMode: previewDark
            )
        }()
        let previewFgColor: Color = previewResolvedBar.useNativeLiquidGlass
            ? (previewDark ? Color.white.opacity(0.92) : Color.black.opacity(0.86))
            : previewResolvedBar.resolvedForegroundColor.swiftUIColor
        let previewIconTint: Color = {
            if previewResolvedBar.useNativeLiquidGlass {
                return previewFgColor
            }
            let fg = previewResolvedBar.resolvedForegroundColor
            return Color(.sRGB, red: fg.r, green: fg.g, blue: fg.b, opacity: 1.0)
        }()
        let previewIconOpacity: Double = previewResolvedBar.useNativeLiquidGlass
            ? 1.0
            : previewResolvedBar.style.iconOpacity

        let sampleItems: [(symbol: String, name: String)] = [
            ("wifi", "Wi-Fi"),
            ("bolt.fill", "Stats"),
            ("rectangle.split.2x1", "Rectangle"),
            ("tray.full.fill", "Mail"),
        ]

        return ZStack {
            LinearGradient(
                colors: previewDark
                    ? [Color(red: 0.11, green: 0.14, blue: 0.22), Color(red: 0.22, green: 0.13, blue: 0.26)]
                    : [Color(red: 0.74, green: 0.85, blue: 0.96), Color(red: 0.93, green: 0.85, blue: 0.91)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack(spacing: 0) {
                ForEach(sampleItems, id: \.name) { sample in
                    VStack(spacing: 3) {
                        Image(systemName: sample.symbol)
                            .font(.system(size: max(11, iconSize * 0.62), weight: .medium))
                            .foregroundStyle(previewIconTint)
                            .opacity(previewIconOpacity)
                            .frame(width: iconSize, height: iconSize)
                        if showLabels {
                            Text(sample.name)
                                .font(.system(size: 9))
                                .foregroundStyle(previewFgColor)
                                .lineLimit(1)
                        }
                    }
                    .frame(width: (showLabels ? max(62, iconSize + 36) : iconSize) + spacingPt)
                }
            }
            .padding(.horizontal, hPad)
            .padding(.vertical, vPad)
            .background {
                if !previewResolvedBar.useNativeLiquidGlass {
                    let s = previewResolvedBar.style
                    MenuBarPillSurface(
                        fill: s.fill,
                        shape: .rounded,
                        cornerRadius: CGFloat(s.cornerRadiusPt),
                        borderWidth: CGFloat(s.borderWidthPt),
                        borderColor: s.borderColor.swiftUIColor,
                        shadowRadius: 6,
                        shadowOpacity: 0.24,
                        preferLightweightGlass: true
                    )
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(previewDark ? Color(red: 0.14, green: 0.15, blue: 0.18).opacity(0.88) : Color.white.opacity(0.84))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(previewDark ? Color.white.opacity(0.18) : Color.black.opacity(0.12), lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                }
            }
            .padding(14)
        }
        .frame(minHeight: showLabels ? 90 : 72)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Barwise Bar preview")
    }

    // MARK: - Custom Surface Theme Editor

    private var barwiseBarCustomThemeEditor: some View {
        let style = editedBarStyle
        return VStack(alignment: .leading, spacing: 10) {
            Picker("Editing Appearance", selection: $editingBarDarkMode) {
                Text("Light Mode").tag(false)
                Text("Dark Mode").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 220)
            .onChange(of: editingBarDarkMode) { _, _ in
                liveBarStyleDraft = nil
                model.clearLiveAppearancePreviews()
            }

            if editingBarDarkMode != model.isSystemDarkMode {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.blue)
                    Text(
                        editingBarDarkMode
                            ? "Editing Dark Mode — your Mac is currently in Light Mode, so this style applies automatically when Dark Mode turns on."
                            : "Editing Light Mode — your Mac is currently in Dark Mode, so this style applies automatically when Light Mode turns on."
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Picker(
                "Surface Fill",
                selection: Binding(
                    get: { FillKindChoice(from: style.fill) },
                    set: { kind in
                        commitCustomBarStyle { s in
                            s.fill = kind.defaultFill(darkMode: editingBarDarkMode)
                        }
                    }
                )
            ) {
                Text("Liquid Glass").tag(FillKindChoice.liquidGlass)
                Text("Solid Color").tag(FillKindChoice.solidColor)
                Text("Linear Gradient").tag(FillKindChoice.linearGradient)
            }

            fillDetailControls(for: style)

            DebouncedSliderRow(
                title: "Corner Radius",
                value: style.cornerRadiusPt,
                range: 6...24,
                step: 1,
                valueText: { "\(Int($0.rounded())) pt" },
                onLiveChange: { v in previewCustomBarStyle { $0.cornerRadiusPt = v } },
                onCommit: { v in commitCustomBarStyle { $0.cornerRadiusPt = v } }
            )

            DebouncedSliderRow(
                title: "Border Width",
                value: style.borderWidthPt,
                range: 0...3,
                step: 0.25,
                valueText: { String(format: "%.2f pt", $0) },
                onLiveChange: { v in previewCustomBarStyle { $0.borderWidthPt = v } },
                onCommit: { v in commitCustomBarStyle { $0.borderWidthPt = v } }
            )

            if style.borderWidthPt > 0.01 {
                ColorPicker(
                    "Border Color",
                    selection: Binding(
                        get: { style.borderColor.swiftUIColor },
                        set: { color in commitCustomBarStyle { $0.borderColor = RgbaColor(swiftUIColor: color) } }
                    ),
                    supportsOpacity: true
                )
            }

            Divider()
                .padding(.vertical, 2)

            Toggle(
                "Custom Text & Symbol Color",
                isOn: Binding(
                    get: { style.textColor != nil },
                    set: { enabled in
                        let defaultColor = editingBarDarkMode
                            ? RgbaColor(r: 0.75, g: 0.77, b: 0.80, a: 1.0)
                            : RgbaColor(r: 0.21, g: 0.23, b: 0.26, a: 1.0)
                        commitCustomBarStyle { s in
                            s.textColor = enabled ? (s.textColor ?? defaultColor) : nil
                        }
                    }
                )
            )

            if let textColor = style.textColor {
                ColorPicker(
                    "Text & Symbol Color",
                    selection: Binding(
                        get: { textColor.swiftUIColor },
                        set: { color in
                            var rgba = RgbaColor(swiftUIColor: color)
                            rgba.a = 1.0
                            commitCustomBarStyle { $0.textColor = rgba }
                        }
                    ),
                    supportsOpacity: false
                )
            }

            DebouncedSliderRow(
                title: "Text & Separator Brightness",
                value: style.foregroundContrast,
                range: 0.45...1.0,
                step: 0.05,
                valueText: { "\(Int(($0 * 100).rounded()))%" },
                onLiveChange: { v in previewCustomBarStyle { $0.foregroundContrast = v } },
                onCommit: { v in commitCustomBarStyle { $0.foregroundContrast = v } }
            )

            DebouncedSliderRow(
                title: "Icon Brightness",
                value: style.iconOpacity,
                range: 0.45...1.0,
                step: 0.05,
                valueText: { "\(Int(($0 * 100).rounded()))%" },
                onLiveChange: { v in previewCustomBarStyle { $0.iconOpacity = v } },
                onCommit: { v in commitCustomBarStyle { $0.iconOpacity = v } }
            )

            barContrastBadge(
                model.coreBridge.evaluateBarwiseBarContrast(style: style, isDarkMode: editingBarDarkMode)
            )
        }
    }

    private func barContrastBadge(_ evaluation: ContrastEvaluation) -> some View {
        let color: Color
        let label: String
        switch evaluation.rating {
        case .aaa:
            color = .green
            label = "WCAG AAA"
        case .aa:
            color = .blue
            label = "WCAG AA"
        case .lowContrast:
            color = .orange
            label = "Low Contrast"
        }

        return HStack(spacing: 6) {
            Text(label)
                .font(.caption2.bold())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(color.opacity(0.18), in: Capsule())
                .foregroundStyle(color)
            Text(evaluation.advisory)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private func fillDetailControls(for style: BarwiseBarStyle) -> some View {
        switch style.fill {
        case .liquidGlass(let opacity, let tint, let tintOpacity):
            DebouncedSliderRow(
                title: "Glass Opacity",
                value: opacity,
                range: 0.1...1.0,
                step: 0.05,
                valueText: { "\(Int(($0 * 100).rounded()))%" },
                onLiveChange: { v in
                    previewCustomBarStyle { $0.fill = .liquidGlass(opacity: v, tint: tint, tintOpacity: tintOpacity) }
                },
                onCommit: { v in
                    commitCustomBarStyle { $0.fill = .liquidGlass(opacity: v, tint: tint, tintOpacity: tintOpacity) }
                }
            )
            Toggle(
                "Apply Color Tint Wash",
                isOn: Binding(
                    get: { tint != nil },
                    set: { enabled in
                        let fallback = RgbaColor(r: 0.15, g: 0.25, b: 0.45, a: 1.0)
                        commitCustomBarStyle {
                            $0.fill = .liquidGlass(
                                opacity: opacity,
                                tint: enabled ? (tint ?? fallback) : nil,
                                tintOpacity: enabled ? max(0.15, tintOpacity) : 0.0
                            )
                        }
                    }
                )
            )
            if let tint {
                ColorPicker(
                    "Tint Color",
                    selection: Binding(
                        get: { tint.swiftUIColor },
                        set: { c in
                            commitCustomBarStyle {
                                $0.fill = .liquidGlass(
                                    opacity: opacity,
                                    tint: RgbaColor(swiftUIColor: c),
                                    tintOpacity: tintOpacity
                                )
                            }
                        }
                    ),
                    supportsOpacity: false
                )
                DebouncedSliderRow(
                    title: "Tint Strength",
                    value: tintOpacity,
                    range: 0...0.85,
                    step: 0.05,
                    valueText: { "\(Int(($0 * 100).rounded()))%" },
                    onLiveChange: { v in
                        previewCustomBarStyle { $0.fill = .liquidGlass(opacity: opacity, tint: tint, tintOpacity: v) }
                    },
                    onCommit: { v in
                        commitCustomBarStyle { $0.fill = .liquidGlass(opacity: opacity, tint: tint, tintOpacity: v) }
                    }
                )
            }

        case .solidColor(let color):
            ColorPicker(
                "Solid Fill Color",
                selection: Binding(
                    get: { color.swiftUIColor },
                    set: { c in commitCustomBarStyle { $0.fill = .solidColor(color: RgbaColor(swiftUIColor: c)) } }
                ),
                supportsOpacity: true
            )

        case .linearGradient(let startColor, let endColor, let angleDegrees):
            ColorPicker(
                "Gradient Start",
                selection: Binding(
                    get: { startColor.swiftUIColor },
                    set: { c in
                        commitCustomBarStyle {
                            $0.fill = .linearGradient(
                                startColor: RgbaColor(swiftUIColor: c),
                                endColor: endColor,
                                angleDegrees: angleDegrees
                            )
                        }
                    }
                ),
                supportsOpacity: true
            )
            ColorPicker(
                "Gradient End",
                selection: Binding(
                    get: { endColor.swiftUIColor },
                    set: { c in
                        commitCustomBarStyle {
                            $0.fill = .linearGradient(
                                startColor: startColor,
                                endColor: RgbaColor(swiftUIColor: c),
                                angleDegrees: angleDegrees
                            )
                        }
                    }
                ),
                supportsOpacity: true
            )
            DebouncedSliderRow(
                title: "Gradient Angle",
                value: angleDegrees,
                range: 0...360,
                step: 15,
                valueText: { "\(Int($0.rounded()))°" },
                onLiveChange: { a in
                    previewCustomBarStyle {
                        $0.fill = .linearGradient(startColor: startColor, endColor: endColor, angleDegrees: a)
                    }
                },
                onCommit: { a in
                    commitCustomBarStyle {
                        $0.fill = .linearGradient(startColor: startColor, endColor: endColor, angleDegrees: a)
                    }
                }
            )
        }
    }

    private func previewCustomBarStyle(_ mutate: (inout BarwiseBarStyle) -> Void) {
        var style = editedBarStyle
        mutate(&style)
        liveBarStyleDraft = style
        var theme = customTheme
        if editingBarDarkMode {
            theme.dark = style
        } else {
            theme.light = style
        }
        model.previewLiveBarwiseBarTheme(mode: .custom, customTheme: theme)
    }

    private func commitCustomBarStyle(_ mutate: (inout BarwiseBarStyle) -> Void) {
        var style = editedBarStyle
        mutate(&style)
        liveBarStyleDraft = nil
        var theme = customTheme
        if editingBarDarkMode {
            theme.dark = style
        } else {
            theme.light = style
        }
        model.updateBarwiseBarTheme(mode: .custom, customTheme: theme)
    }

    // MARK: - Helpers

    private var autoHideDelaySubtitle: String {
        switch model.barwiseBarConfig.autoHide {
        case .pointerLeave:
            return "Wait time after pointer leaves the Barwise Bar before closing"
        case .delayedTimer:
            return "Duration before automatically closing (minimum 1,000 ms for timer mode)"
        case .outsideClickOrEscape:
            return "Wait time after pointer leaves a hover-revealed panel"
        case .manualToggle:
            return ""
        }
    }

    private func autoHideExplanation(for strategy: AutoHideStrategy) -> String {
        switch strategy {
        case .outsideClickOrEscape:
            return "Closes immediately when you click outside the panel or press Esc."
        case .pointerLeave:
            return "Closes shortly after your pointer moves off the Barwise Bar (stays open while browsing a menu)."
        case .delayedTimer:
            return "Automatically closes after the timer elapses unless your pointer is inside the panel."
        case .manualToggle:
            return "Stays open until you click the Barwise icon again or press Esc."
        }
    }
}

/// Shared fill-kind selector helper used by both `BarwiseBarSettingsView` and `AppearanceSettingsView`.
enum FillKindChoice: Hashable {
    case liquidGlass
    case solidColor
    case linearGradient

    init(from fill: MenuBarFill) {
        switch fill {
        case .liquidGlass: self = .liquidGlass
        case .solidColor: self = .solidColor
        case .linearGradient: self = .linearGradient
        }
    }

    func defaultFill(darkMode: Bool) -> MenuBarFill {
        switch self {
        case .liquidGlass:
            return .liquidGlass(
                opacity: 0.86,
                tint: darkMode ? RgbaColor(r: 0.10, g: 0.12, b: 0.16, a: 1.0) : RgbaColor(r: 0.98, g: 0.99, b: 1.0, a: 1.0),
                tintOpacity: 0.20
            )
        case .solidColor:
            return .solidColor(
                color: darkMode ? RgbaColor(r: 0.06, g: 0.07, b: 0.09, a: 0.96) : RgbaColor(r: 0.95, g: 0.96, b: 0.98, a: 0.94)
            )
        case .linearGradient:
            return .linearGradient(
                startColor: darkMode ? RgbaColor(r: 0.09, g: 0.13, b: 0.22, a: 0.90) : RgbaColor(r: 0.90, g: 0.94, b: 0.99, a: 0.88),
                endColor: darkMode ? RgbaColor(r: 0.18, g: 0.11, b: 0.24, a: 0.90) : RgbaColor(r: 0.96, g: 0.91, b: 0.98, a: 0.88),
                angleDegrees: 0
            )
        }
    }
}
