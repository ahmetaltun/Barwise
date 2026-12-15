import AppKit
import BarwiseKit
import SwiftUI

/// Dedicated Appearance Studio view inside the vertical-sidebar Barwise Settings window (`3.1` / `3.2`).
struct AppearanceSettingsView: View {
    @ObservedObject var model: BarwiseSettingsModel

    @State private var editingDarkMode: Bool = false
    @State private var editingBarDarkMode: Bool = false
    @State private var newCustomThemeName: String = ""
    @State private var didInitMode = false
    @State private var themePendingDelete: MenuBarTheme?
    @State private var showResetAppearanceConfirm: Bool = false

    private var editedStyle: MenuBarStyle {
        model.styleForEditing(darkMode: editingDarkMode)
    }

    private var editedContrast: ContrastEvaluation {
        model.contrastForEditing(darkMode: editingDarkMode)
    }

    var body: some View {
        Form {
            SwiftUI.Section("Menu Bar Styling") {
                Toggle(
                    "Enable Menu Bar Visual Styling",
                    isOn: Binding(
                        get: { model.appearanceConfig.menuBarStylingEnabled },
                        set: { model.setMenuBarStylingEnabled($0) }
                    )
                )

                HStack {
                    Text("Active Theme")
                    Spacer()
                    Text(model.activeThemeDisplayName)
                        .foregroundStyle(.secondary)
                    Text("•")
                        .foregroundStyle(.tertiary)
                    Text(model.isSystemDarkMode ? "System: Dark" : "System: Light")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if model.isReduceTransparencyEnabled {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("macOS \"Reduce transparency\" is currently ON. On macOS 27, Window Server draws an opaque menu bar background on top of Barwise overlays, hiding custom shapes like Split Pills and Rounded bars. Turn off Reduce transparency (and \"Show menu bar background\") in System Settings to reveal custom menu bar styles.")
                                .font(.caption)
                                .foregroundStyle(.primary)
                        }
                        HStack(spacing: 8) {
                            Button("Open Display Accessibility Settings...") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Seeing_Display") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .font(.caption)
                            Button("Open Menu Bar Settings...") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .font(.caption)
                        }
                    }
                    .padding(8)
                    .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            MenuBarSpacingSettingsSection(model: model)

            SwiftUI.Section("Built-In Presets") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10) {
                    ForEach(model.builtinPresets, id: \.id) { preset in
                        presetCard(preset)
                    }
                }
                .padding(.vertical, 4)
            }

            SwiftUI.Section("Custom Saved Themes") {
                HStack(spacing: 8) {
                    TextField("New custom theme name...", text: $newCustomThemeName)
                        .textFieldStyle(.roundedBorder)
                    Button("Save Current") {
                        let trimmed = newCustomThemeName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        model.saveCurrentAsCustomTheme(name: trimmed)
                        newCustomThemeName = ""
                    }
                    .disabled(newCustomThemeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if model.appearanceConfig.customThemes.isEmpty {
                    Text("No custom themes saved yet. Customize any preset below and save it here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.appearanceConfig.customThemes, id: \.id) { custom in
                        HStack(spacing: 10) {
                            presetMiniPreview(style: custom.styleForMode(darkMode: model.isSystemDarkMode))
                                .frame(width: 56, height: 18)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(custom.name)
                                    .fontWeight(isThemeSelected(custom.id) ? .semibold : .regular)
                                Text(shapeDisplayName(custom.styleForMode(darkMode: model.isSystemDarkMode).shape))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()

                            if isThemeSelected(custom.id) {
                                Text("Active")
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                            } else {
                                Button("Apply") {
                                    model.selectTheme(id: custom.id)
                                }
                            }

                            Button(role: .destructive) {
                                themePendingDelete = custom
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Delete custom theme")
                        }
                    }
                }
            }

            SwiftUI.Section("Customize Active Theme (Light & Dark)") {
                HStack {
                    Picker("Editing Mode", selection: $editingDarkMode) {
                        Text("Light Mode").tag(false)
                        Text("Dark Mode").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)

                    Spacer()

                    Button(editingDarkMode ? "Copy Light → Dark" : "Copy Dark → Light") {
                        let source = model.styleForEditing(darkMode: !editingDarkMode)
                        model.updateActiveStyle(darkMode: editingDarkMode, style: source)
                    }
                    .font(.caption)
                }

                // Live miniature menu bar preview
                VStack(alignment: .leading, spacing: 6) {
                    liveMenuBarPreview(style: editedStyle, darkMode: editingDarkMode)
                    contrastBadge(editedContrast)
                }
                .padding(.vertical, 4)

                Picker(
                    "Bar Shape",
                    selection: Binding(
                        get: { editedStyle.shape },
                        set: { newShape in updateEditedStyle { $0.shape = newShape } }
                    )
                ) {
                    Text("Full Width").tag(MenuBarShape.fullWidth)
                    Text("Rounded").tag(MenuBarShape.rounded)
                    Text("Split / Paired Pills").tag(MenuBarShape.split)
                }

                Picker(
                    "Fill Material",
                    selection: Binding(
                        get: { fillKind(editedStyle.fill) },
                        set: { newKind in
                            updateEditedStyle { style in
                                style.fill = defaultFill(for: newKind, darkMode: editingDarkMode)
                            }
                        }
                    )
                ) {
                    Text("Liquid Glass").tag(FillKind.liquidGlass)
                    Text("Solid Color").tag(FillKind.solidColor)
                    Text("Linear Gradient").tag(FillKind.linearGradient)
                }

                fillDetailControls(
                    fill: editedStyle.fill,
                    onUpdate: { newFill in updateEditedStyle { $0.fill = newFill } }
                )

                if editedStyle.shape != .fullWidth {
                    sliderRow(
                        title: "Corner Radius: \(Int(editedStyle.cornerRadiusPt.rounded())) pt",
                        value: Binding(
                            get: { editedStyle.cornerRadiusPt },
                            set: { v in updateEditedStyle { $0.cornerRadiusPt = v } }
                        ),
                        range: 0...16,
                        step: 1
                    )
                    sliderRow(
                        title: "Horizontal Inset: \(Int(editedStyle.horizontalInsetPt.rounded())) pt",
                        value: Binding(
                            get: { editedStyle.horizontalInsetPt },
                            set: { v in updateEditedStyle { $0.horizontalInsetPt = v } }
                        ),
                        range: 0...24,
                        step: 1
                    )
                    sliderRow(
                        title: "Vertical Inset: \(Int(editedStyle.verticalInsetPt.rounded())) pt",
                        value: Binding(
                            get: { editedStyle.verticalInsetPt },
                            set: { v in updateEditedStyle { $0.verticalInsetPt = v } }
                        ),
                        range: 0...6,
                        step: 1
                    )
                }

                sliderRow(
                    title: String(format: "Border Width: %.2f pt", editedStyle.borderWidthPt),
                    value: Binding(
                        get: { editedStyle.borderWidthPt },
                        set: { v in updateEditedStyle { $0.borderWidthPt = v } }
                    ),
                    range: 0...3,
                    step: 0.25
                )

                ColorPicker(
                    "Border Color",
                    selection: Binding(
                        get: { editedStyle.borderColor.swiftUIColor },
                        set: { color in updateEditedStyle { $0.borderColor = RgbaColor(swiftUIColor: color) } }
                    ),
                    supportsOpacity: true
                )

                sliderRow(
                    title: "Shadow Radius: \(Int(editedStyle.shadowRadiusPt.rounded())) pt",
                    value: Binding(
                        get: { editedStyle.shadowRadiusPt },
                        set: { v in updateEditedStyle { $0.shadowRadiusPt = v } }
                    ),
                    range: 0...16,
                    step: 1
                )

                sliderRow(
                    title: "Shadow Opacity: \(Int((editedStyle.shadowOpacity * 100).rounded()))%",
                    value: Binding(
                        get: { editedStyle.shadowOpacity },
                        set: { v in updateEditedStyle { $0.shadowOpacity = v } }
                    ),
                    range: 0...1,
                    step: 0.05
                )
            }

            SwiftUI.Section("Barwise Bar Floating Panel Styling") {
                Picker(
                    "Barwise Bar Theme",
                    selection: Binding(
                        get: { model.appearanceConfig.barwiseBarThemeMode },
                        set: { mode in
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
                    Text("Inherits the active menu bar fill, border, and Light/Dark style while keeping its floating rounded shape. Falls back to native Liquid Glass when menu bar styling is Off.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    barwiseBarCustomEditor
                }

                Divider()

                BarwiseBarSpacingSettingsSection(model: model)

                Divider()

                sliderRow(
                    title: "Horizontal Padding: \(model.barwiseBarConfig.horizontalPaddingPt) pt",
                    value: Binding(
                        get: { Double(model.barwiseBarConfig.horizontalPaddingPt) },
                        set: { v in model.updateBarwiseBar { $0.horizontalPaddingPt = UInt32(v.rounded()) } }
                    ),
                    range: 0...32,
                    step: 1
                )

                sliderRow(
                    title: "Vertical Padding: \(model.barwiseBarConfig.verticalPaddingPt) pt",
                    value: Binding(
                        get: { Double(model.barwiseBarConfig.verticalPaddingPt) },
                        set: { v in model.updateBarwiseBar { $0.verticalPaddingPt = UInt32(v.rounded()) } }
                    ),
                    range: 0...24,
                    step: 1
                )
            }

            SwiftUI.Section("Reset") {
                HStack {
                    Text("Restore default menu bar and Barwise Bar appearance.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Appearance to Defaults...") {
                        showResetAppearanceConfirm = true
                    }
                }
            }
        }
        .formStyle(.grouped)
        .alert(
            "Delete Custom Theme?",
            isPresented: Binding(
                get: { themePendingDelete != nil },
                set: { if !$0 { themePendingDelete = nil } }
            ),
            presenting: themePendingDelete
        ) { theme in
            Button("Cancel", role: .cancel) {
                themePendingDelete = nil
            }
            Button("Delete \"\(theme.name)\"", role: .destructive) {
                model.deleteCustomTheme(id: theme.id)
                themePendingDelete = nil
            }
        } message: { theme in
            Text("Custom theme \"\(theme.name)\" will be permanently removed. If it is currently active, Barwise will switch back to Clear Glass.")
        }
        .confirmationDialog(
            "Reset Appearance to Defaults?",
            isPresented: $showResetAppearanceConfirm,
            titleVisibility: .visible
        ) {
            Button("Reset Active Style (Keep Custom Themes)") {
                model.resetAppearanceToDefault(preserveCustomThemes: true)
            }
            if !model.appearanceConfig.customThemes.isEmpty {
                Button("Reset Everything & Delete Custom Themes", role: .destructive) {
                    model.resetAppearanceToDefault(preserveCustomThemes: false)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Menu bar visual styling will return to Off (Native macOS) and Barwise Bar will revert to Match Menu Bar.")
        }
        .onAppear {
            if !didInitMode {
                didInitMode = true
                editingDarkMode = model.isSystemDarkMode
                editingBarDarkMode = model.isSystemDarkMode
            }
        }
    }

    // MARK: - Subviews

    private func presetCard(_ preset: MenuBarTheme) -> some View {
        let selected = isThemeSelected(preset.id)
        let previewStyle = preset.styleForMode(darkMode: model.isSystemDarkMode)

        return Button {
            model.selectTheme(id: preset.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                presetMiniPreview(style: previewStyle)
                    .frame(height: 24)

                HStack {
                    Text(preset.name)
                        .font(.caption)
                        .fontWeight(selected ? .semibold : .medium)
                        .lineLimit(1)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: selected ? 1.5 : 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func presetMiniPreview(style: MenuBarStyle) -> some View {
        ZStack {
            LinearGradient(
                colors: model.isSystemDarkMode
                    ? [Color(red: 0.14, green: 0.18, blue: 0.28), Color(red: 0.24, green: 0.15, blue: 0.30)]
                    : [Color(red: 0.78, green: 0.86, blue: 0.96), Color(red: 0.92, green: 0.84, blue: 0.92)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            if style.shape == .split {
                HStack(spacing: 12) {
                    MenuBarPillSurface(
                        fill: style.fill,
                        shape: .split,
                        cornerRadius: 6,
                        borderWidth: max(0.5, CGFloat(style.borderWidthPt)),
                        borderColor: style.borderColor.swiftUIColor,
                        shadowRadius: 0,
                        shadowOpacity: 0,
                        preferLightweightGlass: true
                    )
                    MenuBarPillSurface(
                        fill: style.fill,
                        shape: .split,
                        cornerRadius: 6,
                        borderWidth: max(0.5, CGFloat(style.borderWidthPt)),
                        borderColor: style.borderColor.swiftUIColor,
                        shadowRadius: 0,
                        shadowOpacity: 0,
                        preferLightweightGlass: true
                    )
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
            } else {
                MenuBarPillSurface(
                    fill: style.fill,
                    shape: style.shape,
                    cornerRadius: style.shape == .fullWidth ? 0 : 6,
                    borderWidth: CGFloat(style.borderWidthPt),
                    borderColor: style.borderColor.swiftUIColor,
                    shadowRadius: 0,
                    shadowOpacity: 0,
                    preferLightweightGlass: true
                )
                .padding(.horizontal, style.shape == .fullWidth ? 0 : 5)
                .padding(.vertical, style.shape == .fullWidth ? 3 : 4)
            }
        }
    }

    private func liveMenuBarPreview(style: MenuBarStyle, darkMode: Bool) -> some View {
        let fg: Color = (darkMode || model.relativeLuminance(style) < 0.35) ? .white : .black
        return ZStack {
            LinearGradient(
                colors: darkMode
                    ? [Color(red: 0.11, green: 0.14, blue: 0.22), Color(red: 0.22, green: 0.13, blue: 0.26)]
                    : [Color(red: 0.72, green: 0.84, blue: 0.96), Color(red: 0.94, green: 0.86, blue: 0.90)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .frame(height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            Group {
                if style.shape == .split {
                    HStack(spacing: 36) {
                        MenuBarPillSurface(
                            fill: style.fill,
                            shape: .split,
                            cornerRadius: CGFloat(min(style.cornerRadiusPt, 12)),
                            borderWidth: CGFloat(style.borderWidthPt),
                            borderColor: style.borderColor.swiftUIColor,
                            shadowRadius: CGFloat(style.shadowRadiusPt * 0.5),
                            shadowOpacity: style.shadowOpacity,
                            preferLightweightGlass: true
                        )
                        .frame(width: 175, height: 24)

                        Spacer(minLength: 8)

                        MenuBarPillSurface(
                            fill: style.fill,
                            shape: .split,
                            cornerRadius: CGFloat(min(style.cornerRadiusPt, 12)),
                            borderWidth: CGFloat(style.borderWidthPt),
                            borderColor: style.borderColor.swiftUIColor,
                            shadowRadius: CGFloat(style.shadowRadiusPt * 0.5),
                            shadowOpacity: style.shadowOpacity,
                            preferLightweightGlass: true
                        )
                        .frame(width: 165, height: 24)
                    }
                    .padding(.horizontal, 8)
                } else {
                    MenuBarPillSurface(
                        fill: style.fill,
                        shape: style.shape,
                        cornerRadius: style.shape == .fullWidth ? 0 : CGFloat(min(style.cornerRadiusPt, 12)),
                        borderWidth: CGFloat(style.borderWidthPt),
                        borderColor: style.borderColor.swiftUIColor,
                        shadowRadius: CGFloat(style.shadowRadiusPt * 0.5),
                        shadowOpacity: style.shadowOpacity,
                        preferLightweightGlass: true
                    )
                    .frame(height: 26)
                    .padding(.horizontal, style.shape == .fullWidth ? 0 : 8)
                }
            }

            HStack {
                HStack(spacing: 10) {
                    Image(systemName: "apple.logo")
                    Text("Barwise").fontWeight(.semibold)
                    Text("File")
                    Text("Edit")
                }
                Spacer()
                HStack(spacing: 10) {
                    Image(systemName: "wifi")
                    Image(systemName: "menubar.rectangle")
                    Image(systemName: "switch.2")
                    Text("Mon 9:41 AM")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(fg)
            .padding(.horizontal, 16)
        }
    }

    private func contrastBadge(_ evaluation: ContrastEvaluation) -> some View {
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
        }
    }

    @ViewBuilder
    private func fillDetailControls(
        fill: MenuBarFill,
        onUpdate: @escaping (MenuBarFill) -> Void
    ) -> some View {
        switch fill {
        case .liquidGlass(let opacity, let tint, let tintOpacity):
            sliderRow(
                title: "Glass Opacity: \(Int((opacity * 100).rounded()))%",
                value: Binding(
                    get: { opacity },
                    set: { onUpdate(.liquidGlass(opacity: $0, tint: tint, tintOpacity: tintOpacity)) }
                ),
                range: 0.1...1.0,
                step: 0.05
            )
            Toggle(
                "Apply Color Tint Wash",
                isOn: Binding(
                    get: { tint != nil },
                    set: { enabled in
                        let defaultTint = RgbaColor(r: 0.15, g: 0.25, b: 0.45, a: 1.0)
                        onUpdate(.liquidGlass(
                            opacity: opacity,
                            tint: enabled ? (tint ?? defaultTint) : nil,
                            tintOpacity: enabled ? max(0.15, tintOpacity) : 0.0
                        ))
                    }
                )
            )
            if let tint {
                ColorPicker(
                    "Tint Color",
                    selection: Binding(
                        get: { tint.swiftUIColor },
                        set: { c in
                            onUpdate(.liquidGlass(
                                opacity: opacity,
                                tint: RgbaColor(swiftUIColor: c),
                                tintOpacity: tintOpacity
                            ))
                        }
                    ),
                    supportsOpacity: false
                )
                sliderRow(
                    title: "Tint Strength: \(Int((tintOpacity * 100).rounded()))%",
                    value: Binding(
                        get: { tintOpacity },
                        set: { onUpdate(.liquidGlass(opacity: opacity, tint: tint, tintOpacity: $0)) }
                    ),
                    range: 0...0.85,
                    step: 0.05
                )
            }

        case .solidColor(let color):
            ColorPicker(
                "Solid Fill Color",
                selection: Binding(
                    get: { color.swiftUIColor },
                    set: { c in onUpdate(.solidColor(color: RgbaColor(swiftUIColor: c))) }
                ),
                supportsOpacity: true
            )

        case .linearGradient(let startColor, let endColor, let angleDegrees):
            ColorPicker(
                "Gradient Start",
                selection: Binding(
                    get: { startColor.swiftUIColor },
                    set: { c in
                        onUpdate(.linearGradient(
                            startColor: RgbaColor(swiftUIColor: c),
                            endColor: endColor,
                            angleDegrees: angleDegrees
                        ))
                    }
                ),
                supportsOpacity: true
            )
            ColorPicker(
                "Gradient End",
                selection: Binding(
                    get: { endColor.swiftUIColor },
                    set: { c in
                        onUpdate(.linearGradient(
                            startColor: startColor,
                            endColor: RgbaColor(swiftUIColor: c),
                            angleDegrees: angleDegrees
                        ))
                    }
                ),
                supportsOpacity: true
            )
            sliderRow(
                title: "Gradient Angle: \(Int(angleDegrees.rounded()))°",
                value: Binding(
                    get: { angleDegrees },
                    set: { angle in
                        onUpdate(.linearGradient(
                            startColor: startColor,
                            endColor: endColor,
                            angleDegrees: angle
                        ))
                    }
                ),
                range: 0...360,
                step: 15
            )
        }
    }

    private var barwiseBarCustomEditor: some View {
        let customTheme = model.appearanceConfig.customBarwiseBarTheme
        let barStyle = editingBarDarkMode ? customTheme.dark : customTheme.light

        return VStack(alignment: .leading, spacing: 10) {
            Picker("Barwise Bar Mode", selection: $editingBarDarkMode) {
                Text("Light Mode").tag(false)
                Text("Dark Mode").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 220)

            Picker(
                "Barwise Bar Fill",
                selection: Binding(
                    get: { fillKind(barStyle.fill) },
                    set: { kind in
                        updateBarwiseBarCustomStyle { s in
                            s.fill = defaultFill(for: kind, darkMode: editingBarDarkMode)
                        }
                    }
                )
            ) {
                Text("Liquid Glass").tag(FillKind.liquidGlass)
                Text("Solid Color").tag(FillKind.solidColor)
                Text("Linear Gradient").tag(FillKind.linearGradient)
            }

            fillDetailControls(
                fill: barStyle.fill,
                onUpdate: { newFill in updateBarwiseBarCustomStyle { $0.fill = newFill } }
            )

            sliderRow(
                title: "Corner Radius: \(Int(barStyle.cornerRadiusPt.rounded())) pt",
                value: Binding(
                    get: { barStyle.cornerRadiusPt },
                    set: { v in updateBarwiseBarCustomStyle { $0.cornerRadiusPt = v } }
                ),
                range: 6...24,
                step: 1
            )

            sliderRow(
                title: String(format: "Border Width: %.2f pt", barStyle.borderWidthPt),
                value: Binding(
                    get: { barStyle.borderWidthPt },
                    set: { v in updateBarwiseBarCustomStyle { $0.borderWidthPt = v } }
                ),
                range: 0...3,
                step: 0.25
            )

            ColorPicker(
                "Border Color",
                selection: Binding(
                    get: { barStyle.borderColor.swiftUIColor },
                    set: { c in updateBarwiseBarCustomStyle { $0.borderColor = RgbaColor(swiftUIColor: c) } }
                ),
                supportsOpacity: true
            )
        }
    }

    // MARK: - Helpers

    private enum FillKind: Hashable {
        case liquidGlass
        case solidColor
        case linearGradient
    }

    private func fillKind(_ fill: MenuBarFill) -> FillKind {
        switch fill {
        case .liquidGlass: return .liquidGlass
        case .solidColor: return .solidColor
        case .linearGradient: return .linearGradient
        }
    }

    private func defaultFill(for kind: FillKind, darkMode: Bool) -> MenuBarFill {
        switch kind {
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

    private func isThemeSelected(_ id: String) -> Bool {
        model.appearanceConfig.menuBarStylingEnabled && model.appearanceConfig.activeThemeId == id
    }

    private func shapeDisplayName(_ shape: MenuBarShape) -> String {
        switch shape {
        case .fullWidth: return "Full Width"
        case .rounded: return "Rounded"
        case .split: return "Split / Paired Pills"
        }
    }

    private func updateEditedStyle(_ mutate: (inout MenuBarStyle) -> Void) {
        let current = editedStyle
        var next = current
        mutate(&next)
        guard next != current else { return }
        model.updateActiveStyle(darkMode: editingDarkMode, style: next)
    }

    private func updateBarwiseBarCustomStyle(_ mutate: (inout BarwiseBarStyle) -> Void) {
        let current = model.appearanceConfig.customBarwiseBarTheme
        var theme = current
        if editingBarDarkMode {
            mutate(&theme.dark)
        } else {
            mutate(&theme.light)
        }
        guard theme != current || model.appearanceConfig.barwiseBarThemeMode != .custom else { return }
        model.updateBarwiseBarTheme(mode: .custom, customTheme: theme)
    }

    private func sliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            Slider(value: value, in: range, step: step)
                .frame(width: 210)
        }
    }
}

private extension MenuBarTheme {
    func styleForMode(darkMode: Bool) -> MenuBarStyle {
        darkMode ? dark : light
    }
}
