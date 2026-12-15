import BarwiseKit
import SwiftUI

// MARK: - Debounced Slider Row (Zero Disk fsync Storms During Drag)

/// A native macOS slider row that updates smoothly in memory during drag (`onLiveChange`)
/// and persists to disk strictly on drag completion (`onCommit`), avoiding main-thread `fsync` storms.
struct DebouncedSliderRow: View {
    let title: String
    let subtitle: String?
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let valueText: (Double) -> String
    let onLiveChange: ((Double) -> Void)?
    let onCommit: (Double) -> Void

    @State private var draftValue: Double
    @State private var isDragging = false

    init(
        title: String,
        subtitle: String? = nil,
        value: Double,
        range: ClosedRange<Double>,
        step: Double = 1,
        valueText: @escaping (Double) -> String,
        onLiveChange: ((Double) -> Void)? = nil,
        onCommit: @escaping (Double) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.range = range
        self.step = step
        self.valueText = valueText
        self.onLiveChange = onLiveChange
        self.onCommit = onCommit
        _draftValue = State(initialValue: value)
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 10)

            Slider(
                value: $draftValue,
                in: range,
                step: step,
                onEditingChanged: { editing in
                    isDragging = editing
                    if editing {
                        onLiveChange?(draftValue)
                    } else {
                        onCommit(draftValue)
                    }
                }
            )
            .frame(width: 190)
            .onChange(of: draftValue) { _, newValue in
                if isDragging {
                    onLiveChange?(newValue)
                }
            }

            Text(valueText(isDragging ? draftValue : value))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)
        }
        .onChange(of: value) { _, newExternal in
            if !isDragging && abs(draftValue - newExternal) > 0.0001 {
                draftValue = newExternal
            }
        }
    }
}

// MARK: - Inline Permission & Mode Gate Callout

struct PermissionInlineGate: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String
    let buttonTitle: String?
    let action: (() -> Void)?

    init(
        icon: String = "exclamationmark.triangle.fill",
        tint: Color = .orange,
        title: String,
        detail: String,
        buttonTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.icon = icon
        self.tint = tint
        self.title = title
        self.detail = detail
        self.buttonTitle = buttonTitle
        self.action = action
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .font(.body)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let buttonTitle, let action {
                Button(buttonTitle, action: action)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(0.26), lineWidth: 0.75)
        )
    }
}

// MARK: - Dismissible Toast Stack

struct DismissibleToastStack: View {
    let toasts: [SettingsToast]
    let onDismiss: (UUID) -> Void
    let onAction: (SettingsToastAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(toasts) { toast in
                DismissibleToastRow(
                    toast: toast,
                    onDismiss: { onDismiss(toast.id) },
                    onAction: onAction
                )
            }
        }
    }
}

private struct DismissibleToastRow: View {
    let toast: SettingsToast
    let onDismiss: () -> Void
    let onAction: (SettingsToastAction) -> Void

    @State private var showTechnicalDetails = false

    private var tint: Color {
        switch toast.severity {
        case .info: return .blue
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    private var symbol: String {
        switch toast.severity {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .font(.callout)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(toast.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(2)
                    if let detail = toast.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                    }
                    if let technical = toast.technicalDetail, !technical.isEmpty {
                        Button(showTechnicalDetails ? "Hide technical details" : "Show technical details") {
                            showTechnicalDetails.toggle()
                        }
                        .buttonStyle(.plain)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(tint)
                        .padding(.top, 1)

                        if showTechnicalDetails {
                            Text(technical)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }

                Spacer(minLength: 8)

                if let actionTitle = toast.actionTitle, let action = toast.action {
                    Button(actionTitle) {
                        onAction(action)
                    }
                    .controlSize(.small)
                }

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                }
                .buttonStyle(.plain)
                .help("Dismiss notification")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tint.opacity(0.24), lineWidth: 0.75)
        )
    }
}

// MARK: - Preview-Before-Import Backup Sheet

struct ImportBackupPreviewSheet: View {
    @Binding var draft: PendingConfigImport
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var exportedDateText: String {
        guard draft.preview.exportedAtUnixMs > 0 else { return "Unknown date" }
        let date = Date(timeIntervalSince1970: Double(draft.preview.exportedAtUnixMs) / 1000.0)
        return DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "square.and.arrow.down.on.square")
                    .font(.title)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import Barwise Backup")
                        .font(.title3.bold())
                    Text(draft.fileName)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Exported", value: "\(exportedDateText) • Barwise v\(draft.preview.appVersion) (schema v\(draft.preview.schemaVersion))")
                Divider()
                LabeledContent("Layout Rules", value: "\(draft.preview.ruleCount) app/system rule(s)")
                LabeledContent("Visual Separators", value: "\(draft.preview.separatorCount) separator(s)")
                LabeledContent("Custom Themes", value: "\(draft.preview.customThemeCount) theme(s)")
                LabeledContent("Active Theme", value: draft.preview.activeThemeName)
                LabeledContent("Top Bar Item Spacing", value: draft.preview.spacingSummary)
            }
            .font(.caption)
            .padding(12)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                Text("What should be imported?")
                    .font(.subheadline.weight(.semibold))

                Picker("Import Scope", selection: $draft.mode) {
                    Text("Full Configuration — replaces layout, triggers, shortcuts, spacing, and themes")
                        .tag(ImportMode.fullConfig)
                    Text("Themes Only — imports appearance & custom themes; keeps current layout untouched")
                        .tag(ImportMode.themesOnly)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()

                if draft.mode == .fullConfig {
                    if draft.preview.willChangeSystemSpacing {
                        Toggle(
                            "Also apply imported Menu Bar Item Spacing (\(draft.preview.spacingSummary)) to macOS",
                            isOn: $draft.applyImportedSpacingToSystem
                        )
                        .font(.caption)
                        .padding(.top, 4)
                    }

                    Text("Rules for apps that aren't currently installed on this Mac are preserved safely in the background.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            HStack {
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(draft.mode == .fullConfig ? "Import Full Config" : "Import Themes Only", action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}
