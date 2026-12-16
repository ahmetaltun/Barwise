import AppKit
import BarwiseKit
import SwiftUI

/// Hosts the native macOS 27 `NavigationSplitView` Barwise Settings window.
@MainActor
final class BarwiseSettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    let model: BarwiseSettingsModel
    var onVisibilityChanged: ((Bool) -> Void)?

    init(
        visibility: VisibilityCoordinator,
        presentation: PresentationCoordinator,
        overlay: OverlayCoordinator,
        spacing: MenuBarSpacingCoordinator,
        permissionHealth: PermissionHealthCoordinator,
        loginItemManager: any LoginItemManaging,
        updateChecker: any UpdateChecking,
        screenProvider: ScreenGeometryProvider,
        fileAccess: FileAccessManager,
        accessibility: AccessibilityBridge
    ) {
        self.model = BarwiseSettingsModel(
            visibility: visibility,
            presentation: presentation,
            overlay: overlay,
            spacing: spacing,
            permissionHealth: permissionHealth,
            loginItemManager: loginItemManager,
            updateChecker: updateChecker,
            screenProvider: screenProvider,
            fileAccess: fileAccess,
            accessibility: accessibility
        )
        super.init()
    }

    var isVisible: Bool {
        window?.isVisible ?? false
    }

    func scheduleSyncFromCoordinators(refreshSystemHealth: Bool = false) {
        guard isVisible else { return }
        model.scheduleSyncFromCoordinators(refreshSystemHealth: refreshSystemHealth)
    }

    func close() {
        cleanupLivePreviewState()
        window?.orderOut(nil)
        onVisibilityChanged?(false)
    }

    func windowWillClose(_ notification: Notification) {
        cleanupLivePreviewState()
        onVisibilityChanged?(false)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.scheduleSyncFromCoordinators(refreshSystemHealth: true)
    }

    func showOrFocus(pane: BarwiseSettingsPane? = nil) {
        if let pane {
            model.selectedPane = pane
        }

        // Notify AppDelegate first so NSApp transitions to .regular (Cmd+Tab + Dock visible)
        // before bringing the Settings window to the front.
        onVisibilityChanged?(true)

        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            model.scheduleSyncFromCoordinators(refreshSystemHealth: true)
            return
        }

        let initialSize = NSSize(width: 960, height: 680)
        let minSize = NSSize(width: 840, height: 580)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Barwise Settings"
        win.toolbarStyle = .unified
        win.minSize = minSize
        win.isReleasedWhenClosed = false
        win.delegate = self

        let view = BarwiseSettingsRootView(model: model)
        let hosting = NSHostingController(rootView: view)
        // Clear sizingOptions so SwiftUI state changes (e.g., global banners / toasts) never push
        // oversized minSize/intrinsicContentSize constraints back onto NSWindow and shift NavigationSplitView.
        hosting.sizingOptions = []
        win.contentViewController = hosting

        // Restore persisted window frame AFTER attaching contentViewController (M-010);
        // ensure restored frame honors minSize or fall back to centered default.
        let restored = win.setFrameUsingName("BarwiseSettingsWindow")
        if restored {
            var frame = win.frame
            frame.size.width = max(frame.size.width, minSize.width)
            frame.size.height = max(frame.size.height, minSize.height)
            win.setFrame(frame, display: true)
        } else {
            win.setContentSize(initialSize)
            win.center()
        }
        win.setFrameAutosaveName("BarwiseSettingsWindow")
        window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        // Sync fresh system health asynchronously on the next runloop turn so the window opens instantaneously.
        model.scheduleSyncFromCoordinators(refreshSystemHealth: true)
    }

    private func cleanupLivePreviewState() {
        model.cancelPendingSync()
        model.clearLiveAppearancePreviews()
        if model.isBarwiseBarPreviewPinned {
            model.setBarwiseBarPreviewPinned(false)
        }
    }
}

// MARK: - Native NavigationSplitView Settings Root

private struct BarwiseSettingsRootView: View {
    @ObservedObject var model: BarwiseSettingsModel
    @State private var confirmEmergencyRestore: Bool = false

    private var isSearching: Bool {
        !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasGlobalBanner: Bool {
        model.permissionSnapshot.isDegraded
            || model.isPaused
            || model.isPresentationActive
            || !model.stallDetectedTargets.isEmpty
            || model.recoveryNotice != nil
    }

    var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 270)
        } detail: {
            detailContent
        }
        .navigationSplitViewStyle(.balanced)
        .searchable(
            text: $model.searchQuery,
            placement: .sidebar,
            prompt: "Search settings…"
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Keyboard shortcuts ⌘1–⌘6 for rapid pane switching.
            ZStack {
                ForEach(BarwiseSettingsPane.allCases) { pane in
                    Button(pane.title) {
                        model.selectedPane = pane
                    }
                    .keyboardShortcut(KeyEquivalent(Character(pane.shortcutDigit)), modifiers: .command)
                }
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .sheet(
            item: Binding(
                get: { model.pendingConfigImport },
                set: { model.pendingConfigImport = $0 }
            )
        ) { _ in
            if let draftBinding = Binding($model.pendingConfigImport) {
                ImportBackupPreviewSheet(
                    draft: draftBinding,
                    onCancel: { model.cancelPendingImport() },
                    onConfirm: { model.commitPendingImport() }
                )
            }
        }
        .alert("Restore All Menu Bar Items?", isPresented: $confirmEmergencyRestore) {
            Button("Cancel", role: .cancel) {}
            Button("Restore All & Pause", role: .destructive) {
                model.restoreAll()
            }
        } message: {
            Text("Barwise will restore every menu bar app and system control it hid back to its original pre-Barwise state and pause itself.")
        }
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            Group {
                if isSearching {
                    searchResultsList
                } else {
                    sidebarNavigationList
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            sidebarFooter
        }
    }

    private var sidebarNavigationList: some View {
        List(selection: Binding<BarwiseSettingsPane?>(
            get: { model.selectedPane },
            set: { if let pane = $0 { model.selectedPane = pane } }
        )) {
            SwiftUI.Section("Core") {
                ForEach(BarwiseSettingsPane.corePanes) { pane in
                    sidebarRow(for: pane)
                }
            }

            SwiftUI.Section("Maintenance") {
                ForEach(BarwiseSettingsPane.maintenancePanes) { pane in
                    sidebarRow(for: pane)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func sidebarRow(for pane: BarwiseSettingsPane) -> some View {
        HStack(spacing: 8) {
            Label(pane.title, systemImage: pane.symbolName)
            Spacer(minLength: 4)
            if model.hasWarningBadge(for: pane) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Attention needed")
            }
        }
        .padding(.vertical, 2)
        .tag(pane)
    }

    private var searchResultsList: some View {
        let results = model.searchResults
        return List {
            if results.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No matching settings")
                        .font(.subheadline.weight(.medium))
                    Text("Try searching for \"spacing\", \"notch\", \"shortcut\", \"glass\", \"backup\", or \"permissions\".")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else {
                SwiftUI.Section("Matching Settings (\(results.count))") {
                    ForEach(results) { item in
                        Button {
                            model.navigate(to: item)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Image(systemName: item.pane.symbolName)
                                        .font(.caption2)
                                        .foregroundStyle(Color.accentColor)
                                    Text(item.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                                Text("\(item.pane.title) — \(item.subtitle)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var sidebarFooter: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Circle()
                    .fill(sidebarStatusColor)
                    .frame(width: 8, height: 8)
                Text(sidebarStatusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                Text(model.appVersionDisplay)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(.bar)
    }

    private var sidebarStatusText: String {
        if model.permissionSnapshot.isDegraded {
            return "Degraded (\(model.permissionSnapshot.grantedCount)/3)"
        }
        if model.isPaused { return "Paused" }
        if model.isPresentationActive { return "Presentation" }
        return "Active"
    }

    private var sidebarStatusColor: Color {
        if model.permissionSnapshot.isDegraded || model.isPaused {
            return .orange
        }
        if model.isPresentationActive {
            return .purple
        }
        return .green
    }

    // MARK: - Detail Area

    private var detailContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasGlobalBanner || !model.feedbackQueue.items.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if hasGlobalBanner {
                        globalModeBanners
                    }
                    if !model.feedbackQueue.items.isEmpty {
                        DismissibleToastStack(
                            toasts: model.feedbackQueue.items,
                            onDismiss: { model.dismissToast(id: $0) },
                            onAction: { model.handleToastAction($0) }
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.05))
                Divider()
            }

            Group {
                switch model.selectedPane {
                case .general:
                    GeneralSettingsView(model: model)
                case .menuBarLayout:
                    VisualLayoutEditorView(model: model)
                case .barwiseBar:
                    BarwiseBarSettingsView(model: model)
                case .appearance:
                    AppearanceSettingsView(model: model)
                case .triggersAndShortcuts:
                    TriggersAndShortcutsView(model: model)
                case .backupAndTroubleshooting:
                    BackupAndTroubleshootingView(
                        model: model,
                        confirmEmergencyRestore: $confirmEmergencyRestore
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(model.selectedPane.title)
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    model.refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Refresh discovered apps, permissions, and menu bar state")
            }
        }
    }

    private var globalModeBanners: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.permissionSnapshot.isDegraded {
                PermissionInlineGate(
                    title: model.permissionSnapshot.degradedBannerTitle,
                    detail: model.permissionSnapshot.degradedBannerDetail,
                    buttonTitle: "Open Setup Assistant…",
                    action: {
                        let firstStep: OnboardingStep = model.permissionSnapshot.isAccessibilityGranted
                            ? .menuBarFiles
                            : .accessibility
                        model.openSetupAssistant(step: firstStep)
                    }
                )
            }

            if model.isPaused {
                PermissionInlineGate(
                    icon: "pause.circle.fill",
                    tint: .orange,
                    title: "Barwise Is Paused",
                    detail: "Settings you change are saved, but hiding, overlays, separators, and triggers won't appear on your menu bar until you resume.",
                    buttonTitle: "Resume Barwise",
                    action: { model.togglePaused() }
                )
            } else if model.isPresentationActive {
                PermissionInlineGate(
                    icon: "eye.slash.circle.fill",
                    tint: .purple,
                    title: model.isManualPresentation
                        ? "Presentation Mode Is Active"
                        : "Presentation Mode Is Active (Screen Sharing / Mirroring Detected)",
                    detail: "All non-protected items are hidden and Barwise Bar, separators, and hover triggers are temporarily suppressed.",
                    buttonTitle: model.isManualPresentation
                        ? "Exit Presentation"
                        : (model.selectedPane == .general ? nil : "General Settings"),
                    action: {
                        if model.isManualPresentation {
                            model.togglePresentation()
                        } else {
                            model.selectedPane = .general
                        }
                    }
                )
            }

            if !model.stallDetectedTargets.isEmpty {
                PermissionInlineGate(
                    icon: "exclamationmark.octagon.fill",
                    tint: .orange,
                    title: "MenuBarAgent Stall Detected",
                    detail: "Affected items: \(model.stallDetectedTargets.joined(separator: ", "))",
                    buttonTitle: "Re-sync Menu Bar",
                    action: { model.resyncMenuBar() }
                )
            }

            if let recovery = model.recoveryNotice {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .foregroundStyle(.blue)
                    Text("Recovery: \(recovery)")
                        .font(.caption)
                    Spacer()
                    Button {
                        model.dismissRecoveryNotice()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss recovery notice")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}
