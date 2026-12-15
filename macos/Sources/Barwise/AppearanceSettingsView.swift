import AppKit
import BarwiseKit
import SwiftUI

/// Pane 4: Appearance — Dedicated Top Menu Bar visual styling, 6 built-in presets,
/// Custom Saved Themes (with unsaved-edit protection), Light & Dark Style Studio, and Top Menu Bar Item Spacing.
struct AppearanceSettingsView: View {
    @ObservedObject var model: BarwiseSettingsModel

    @State private var editingDarkMode: Bool = false
    @State private var newCustomThemeName: String = ""
    @State private var didInitMode = false
    @State private var themePendingDelete: MenuBarTheme?
    @State private var pendingThemeSwitchID: String?
    @State private var showResetAppearanceConfirm: Bool = false
    @State private var showCopyModeConfirm: Bool = false
    @State private var liveStyleDraft: MenuBarStyle?

    private var editedStyle: MenuBarStyle {
        liveStyleDraft ?? model.styleForEditing(darkMode: editingDarkMode)
    }

    private var editedContrast: ContrastEvaluation {
        if let liveStyleDraft {
            return model.coreBridge.evaluateMenuBarContrast(style: liveStyleDraft, isDarkMode: editingDarkMode)
        }
        return model.contrastForEditing(darkMode: editingDarkMode)
    }

    private var trimmedCustomName: String {
        String(newCustomThemeName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
    }

    private var isDuplicateThemeName: Bool {
        model.customThemeNameAlreadyExists(trimmedCustomName)
    }

    var body: some View {
        Form {
            SwiftUI.Section("Top Menu Bar Styling") {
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
                            Button("Open Display Accessibility Settings…") {
                                model.openDisplayAccessibilitySettings()
                            }
                            .controlSize(.small)
                            Button("Open Menu Bar Settings…") {
                                model.openMenuBarSystemSettings()
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(10)
                    .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            SwiftUI.Section("Built-In Presets") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10) {
                    ForEach(model.builtinPresets, id: \.id) { preset in
                        presetCard(preset)
                    }
                }
                .padding(.vertical, 4)
            }

            SwiftUI.Section("Custom Saved Themes") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("Save active style as custom theme…", text: $newCustomThemeName)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                commitNewCustomTheme()
                            }

                        Button("Save New") {
                            commitNewCustomTheme()
                        }
                        .disabled(trimmedCustomName.isEmpty || isDuplicateThemeName)
                    }

                    if isDuplicateThemeName {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("A theme named \"\(trimmedCustomName)\" already exists. Pick a distinct name.")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                if model.appearanceConfig.customThemes.isEmpty {
                    Text("No custom themes saved yet. Customize any preset below and save it here for 1-click switching from the menu bar.")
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
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                            } else {
                                Button("Apply") {
                                    requestThemeSwitch(to: custom.id)
                                }
                                .controlSize(.small)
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
                if !model.appearanceConfig.menuBarStylingEnabled {
                    PermissionInlineGate(
                        icon: "paintbrush.pointed.fill",
                        tint: .blue,
                        title: "Menu Bar Visual Styling Is Off",
                        detail: "Enable Menu Bar Visual Styling (or pick a preset above) so your edits below appear live on the top macOS menu bar.",
                        buttonTitle: "Enable Styling",
                        action: { model.setMenuBarStylingEnabled(true) }
                    )
                }

                if model.hasUnsavedStyleOverride {
                    HStack(spacing: 8) {
                        Image(systemName: "pencil.circle.fill")
                            .foregroundStyle(.orange)
                        Text("Unsaved modifications over this preset.")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Button("Revert to Preset") {
                            liveStyleDraft = nil
                            model.discardActiveStyleOverride()
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                HStack {
                    Picker("Editing Mode", selection: $editingDarkMode) {
                        Text("Light Mode").tag(false)
                        Text("Dark Mode").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                    .onChange(of: editingDarkMode) { _, _ in
                        liveStyleDraft = nil
                        model.clearLiveAppearancePreviews()
                    }

                    Spacer()

                    Button(editingDarkMode ? "Copy Light → Dark…" : "Copy Dark → Light…") {
                        showCopyModeConfirm = true
                    }
                    .controlSize(.small)
                }

                if editingDarkMode != model.isSystemDarkMode {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.blue)
                        Text(
                            editingDarkMode
                                ? "Previewing Dark Mode — your Mac is currently in Light Mode, so live top menu bar updates apply when macOS switches to Dark Mode."
                                : "Previewing Light Mode — your Mac is currently in Dark Mode, so live top menu bar updates apply when macOS switches to Light Mode."
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                // Live miniature menu bar preview + WCAG contrast badge
                VStack(alignment: .leading, spacing: 6) {
                    liveMenuBarPreview(style: editedStyle, darkMode: editingDarkMode)
                    contrastBadge(editedContrast)
                }
                .padding(.vertical, 4)

                Group {
                    Picker(
                        "Bar Shape",
                        selection: Binding(
                            get: { editedStyle.shape },
                            set: { newShape in commitEditedStyle { $0.shape = newShape } }
                        )
                    ) {
                        Text("Full Width").tag(MenuBarShape.fullWidth)
                        Text("Rounded").tag(MenuBarShape.rounded)
                        Text("Split / Paired Pills").tag(MenuBarShape.split)
                    }

                    if editedStyle.shape == .split && !model.isAccessibilityTrusted {
                        PermissionInlineGate(
                            icon: "sparkles.rectangle.stack",
                            tint: .orange,
                            title: "Split Pills Are Using Geometric Fallback",
                            detail: "Grant Accessibility permission so Split Pills dynamically hug your frontmost app menus and visible status icons.",
                            buttonTitle: "Grant Accessibility…",
                            action: { model.requestAccessibility() }
                        )
                    }

                    Picker(
                        "Fill Material",
                        selection: Binding(
                            get: { FillKindChoice(from: editedStyle.fill) },
                            set: { newKind in
                                commitEditedStyle { style in
                                    style.fill = newKind.defaultFill(darkMode: editingDarkMode)
                                }
                            }
                        )
                    ) {
                        Text("Liquid Glass").tag(FillKindChoice.liquidGlass)
                        Text("Solid Color").tag(FillKindChoice.solidColor)
                        Text("Linear Gradient").tag(FillKindChoice.linearGradient)
                    }

                    fillDetailControls(fill: editedStyle.fill)

                    DebouncedSliderRow(
                        title: "Foreground Brightness",
                        value: editedStyle.foregroundContrast,
                        range: 0.45...1.0,
                        step: 0.05,
                        valueText: { "\(Int(($0 * 100).rounded()))%" },
                        onLiveChange: { v in previewEditedStyle { $0.foregroundContrast = v } },
                        onCommit: { v in commitEditedStyle { $0.foregroundContrast = v } }
                    )

                    Text("Softens bright white or dark system menu bar text with a click-through overlay veil (cleanest on Solid and Gradient fills).")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(2)

                    if editedStyle.shape != .fullWidth {
                        DebouncedSliderRow(
                            title: "Corner Radius",
                            value: editedStyle.cornerRadiusPt,
                            range: 0...16,
                            step: 1,
                            valueText: { "\(Int($0.rounded())) pt" },
                            onLiveChange: { v in previewEditedStyle { $0.cornerRadiusPt = v } },
                            onCommit: { v in commitEditedStyle { $0.cornerRadiusPt = v } }
                        )
                        DebouncedSliderRow(
                            title: "Horizontal Inset",
                            value: editedStyle.horizontalInsetPt,
                            range: 0...24,
                            step: 1,
                            valueText: { "\(Int($0.rounded())) pt" },
                            onLiveChange: { v in previewEditedStyle { $0.horizontalInsetPt = v } },
                            onCommit: { v in commitEditedStyle { $0.horizontalInsetPt = v } }
                        )
                        DebouncedSliderRow(
                            title: "Vertical Inset",
                            value: editedStyle.verticalInsetPt,
                            range: 0...6,
                            step: 1,
                            valueText: { "\(Int($0.rounded())) pt" },
                            onLiveChange: { v in previewEditedStyle { $0.verticalInsetPt = v } },
                            onCommit: { v in commitEditedStyle { $0.verticalInsetPt = v } }
                        )
                    }

                    DebouncedSliderRow(
                        title: "Border Width",
                        value: editedStyle.borderWidthPt,
                        range: 0...3,
                        step: 0.25,
                        valueText: { String(format: "%.2f pt", $0) },
                        onLiveChange: { v in previewEditedStyle { $0.borderWidthPt = v } },
                        onCommit: { v in commitEditedStyle { $0.borderWidthPt = v } }
                    )

                    if editedStyle.borderWidthPt > 0.01 {
                        ColorPicker(
                            "Border Color",
                            selection: Binding(
                                get: { editedStyle.borderColor.swiftUIColor },
                                set: { color in commitEditedStyle { $0.borderColor = RgbaColor(swiftUIColor: color) } }
                            ),
                            supportsOpacity: true
                        )
                    }

                    DebouncedSliderRow(
                        title: "Shadow Radius",
                        value: editedStyle.shadowRadiusPt,
                        range: 0...16,
                        step: 1,
                        valueText: { "\(Int($0.rounded())) pt" },
                        onLiveChange: { v in previewEditedStyle { $0.shadowRadiusPt = v } },
                        onCommit: { v in commitEditedStyle { $0.shadowRadiusPt = v } }
                    )

                    if editedStyle.shadowRadiusPt > 0.01 {
                        DebouncedSliderRow(
                            title: "Shadow Opacity",
                            value: editedStyle.shadowOpacity,
                            range: 0...1,
                            step: 0.05,
                            valueText: { "\(Int(($0 * 100).rounded()))%" },
                            onLiveChange: { v in previewEditedStyle { $0.shadowOpacity = v } },
                            onCommit: { v in commitEditedStyle { $0.shadowOpacity = v } }
                        )
                    }
                }
                .disabled(!model.appearanceConfig.menuBarStylingEnabled)
                .opacity(model.appearanceConfig.menuBarStylingEnabled ? 1.0 : 0.55)
            }

            MenuBarSpacingSettingsSection(model: model)

            SwiftUI.Section("Reset") {
                HStack {
                    Text("Restore default menu bar and Barwise Bar appearance.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Appearance to Defaults…") {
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
            "Discard Unsaved Theme Modifications?",
            isPresented: Binding(
                get: { pendingThemeSwitchID != nil },
                set: { if !$0 { pendingThemeSwitchID = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Discard Edits & Switch Theme", role: .destructive) {
                if let nextID = pendingThemeSwitchID {
                    liveStyleDraft = nil
                    model.selectTheme(id: nextID)
                }
                pendingThemeSwitchID = nil
            }
            Button("Cancel", role: .cancel) {
                pendingThemeSwitchID = nil
            }
        } message: {
            Text("You have unsaved style edits on your current preset. Save them as a custom theme first if you want to keep them.")
        }
        .confirmationDialog(
            editingDarkMode ? "Overwrite Dark Mode Style?" : "Overwrite Light Mode Style?",
            isPresented: $showCopyModeConfirm,
            titleVisibility: .visible
        ) {
            Button(editingDarkMode ? "Copy Light → Dark" : "Copy Dark → Light", role: .destructive) {
                let source = model.styleForEditing(darkMode: !editingDarkMode)
                liveStyleDraft = nil
                model.updateActiveStyle(darkMode: editingDarkMode, style: source)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                editingDarkMode
                    ? "Your current Dark Mode menu bar colors, border, and shadow settings will be replaced with your Light Mode style."
                    : "Your current Light Mode menu bar colors, border, and shadow settings will be replaced with your Dark Mode style."
            )
        }
        .confirmationDialog(
            "Reset Appearance to Defaults?",
            isPresented: $showResetAppearanceConfirm,
            titleVisibility: .visible
        ) {
            Button("Reset Active Style (Keep Custom Themes)") {
                liveStyleDraft = nil
                model.resetAppearanceToDefault(preserveCustomThemes: true)
            }
            if !model.appearanceConfig.customThemes.isEmpty {
                Button("Reset Everything & Delete Custom Themes", role: .destructive) {
                    liveStyleDraft = nil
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
            }
        }
        .onDisappear {
            liveStyleDraft = nil
            model.clearLiveAppearancePreviews()
        }
    }

    // MARK: - Actions

    private func commitNewCustomTheme() {
        guard !trimmedCustomName.isEmpty, !isDuplicateThemeName else { return }
        liveStyleDraft = nil
        model.saveCurrentAsCustomTheme(name: trimmedCustomName)
        newCustomThemeName = ""
    }

    private func requestThemeSwitch(to themeID: String) {
        if model.hasUnsavedStyleOverride && model.appearanceConfig.activeThemeId != themeID {
            pendingThemeSwitchID = themeID
        } else {
            liveStyleDraft = nil
            model.selectTheme(id: themeID)
        }
    }

    private func previewEditedStyle(_ mutate: (inout MenuBarStyle) -> Void) {
        var next = editedStyle
        mutate(&next)
        liveStyleDraft = next
        model.previewLiveMenuBarStyle(darkMode: editingDarkMode, style: next)
    }

    private func commitEditedStyle(_ mutate: (inout MenuBarStyle) -> Void) {
        var next = editedStyle
        mutate(&next)
        liveStyleDraft = nil
        model.updateActiveStyle(darkMode: editingDarkMode, style: next)
    }

    // MARK: - Subviews

    private func presetCard(_ preset: MenuBarTheme) -> some View {
        let selected = isThemeSelected(preset.id)
        let previewStyle = preset.styleForMode(darkMode: model.isSystemDarkMode)

        return Button {
            requestThemeSwitch(to: preset.id)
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
        let fg: Color = model.coreBridge
            .evaluateMenuBarContrast(style: style, isDarkMode: darkMode)
            .assumedForeground
            .swiftUIColor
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
    private func fillDetailControls(fill: MenuBarFill) -> some View {
        switch fill {
        case .liquidGlass(let opacity, let tint, let tintOpacity):
            DebouncedSliderRow(
                title: "Glass Opacity",
                value: opacity,
                range: 0.1...1.0,
                step: 0.05,
                valueText: { "\(Int(($0 * 100).rounded()))%" },
                onLiveChange: { v in
                    previewEditedStyle { $0.fill = .liquidGlass(opacity: v, tint: tint, tintOpacity: tintOpacity) }
                },
                onCommit: { v in
                    commitEditedStyle { $0.fill = .liquidGlass(opacity: v, tint: tint, tintOpacity: tintOpacity) }
                }
            )
            Toggle(
                "Apply Color Tint Wash",
                isOn: Binding(
                    get: { tint != nil },
                    set: { enabled in
                        let defaultTint = RgbaColor(r: 0.15, g: 0.25, b: 0.45, a: 1.0)
                        commitEditedStyle {
                            $0.fill = .liquidGlass(
                                opacity: opacity,
                                tint: enabled ? (tint ?? defaultTint) : nil,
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
                            commitEditedStyle {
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
                        previewEditedStyle { $0.fill = .liquidGlass(opacity: opacity, tint: tint, tintOpacity: v) }
                    },
                    onCommit: { v in
                        commitEditedStyle { $0.fill = .liquidGlass(opacity: opacity, tint: tint, tintOpacity: v) }
                    }
                )
            }

        case .solidColor(let color):
            ColorPicker(
                "Solid Fill Color",
                selection: Binding(
                    get: { color.swiftUIColor },
                    set: { c in commitEditedStyle { $0.fill = .solidColor(color: RgbaColor(swiftUIColor: c)) } }
                ),
                supportsOpacity: true
            )

        case .linearGradient(let startColor, let endColor, let angleDegrees):
            ColorPicker(
                "Gradient Start",
                selection: Binding(
                    get: { startColor.swiftUIColor },
                    set: { c in
                        commitEditedStyle {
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
                        commitEditedStyle {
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
                onLiveChange: { angle in
                    previewEditedStyle {
                        $0.fill = .linearGradient(startColor: startColor, endColor: endColor, angleDegrees: angle)
                    }
                },
                onCommit: { angle in
                    commitEditedStyle {
                        $0.fill = .linearGradient(startColor: startColor, endColor: endColor, angleDegrees: angle)
                    }
                }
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
}

private extension MenuBarTheme {
    func styleForMode(darkMode: Bool) -> MenuBarStyle {
        darkMode ? dark : light
    }
}
