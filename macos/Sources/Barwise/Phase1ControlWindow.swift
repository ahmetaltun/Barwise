import AppKit
import BarwiseKit
import SwiftUI

/// Observable SwiftUI bridge over `VisibilityCoordinator` & `PresentationCoordinator`
/// for the compact Phase 1 Engine Inspector window (Decision 6).
@MainActor
final class Phase1InspectorModel: ObservableObject {
    @Published var isAccessibilityTrusted = false
    @Published var hasControlCenterGrant = false
    @Published var hasMenuBarLayoutGrant = false
    @Published var isPaused = false
    @Published var isPresentationActive = false
    @Published var isManualPresentation = false
    @Published var isAutoPresentationEnabled = false
    @Published var isAutoResyncEnabled = false
    @Published var isInlineRevealed = false
    @Published var includeAlwaysHidden = false
    @Published var newAppDefault: NewAppDefault = .visible
    @Published var mainRevealMode: RevealMode = .barwiseBar
    @Published var discoveredApps: [TrackedAppEntry] = []
    @Published var preferredPositions: [PositionEntry] = []
    @Published var systemControls: [SystemControlDescriptor] = []
    @Published var journalSnapshot: JournalSnapshot?
    @Published var stallDetectedTargets: [String] = []
    @Published var lastErrorMessage: String?
    @Published var recoveryNotice: String?

    private let visibility: VisibilityCoordinator
    private let presentation: PresentationCoordinator
    private let fileAccess: FileAccessManager
    private let accessibility: AccessibilityBridge

    init(
        visibility: VisibilityCoordinator,
        presentation: PresentationCoordinator,
        fileAccess: FileAccessManager,
        accessibility: AccessibilityBridge
    ) {
        self.visibility = visibility
        self.presentation = presentation
        self.fileAccess = fileAccess
        self.accessibility = accessibility
        self.systemControls = visibility.core.allSystemControls()
        syncFromCoordinators()
    }

    func syncFromCoordinators() {
        isAccessibilityTrusted = accessibility.isTrusted(prompt: false)
        hasControlCenterGrant = fileAccess.hasBookmark(for: .controlCenter)
        hasMenuBarLayoutGrant = fileAccess.hasBookmark(for: .menuBarLayout)
        isPaused = visibility.engineState.isPaused
        isPresentationActive = presentation.isPresentationActive
        isManualPresentation = presentation.isManualPresentationEnabled
        isAutoPresentationEnabled = presentation.isAutoPresentationEnabled
        isAutoResyncEnabled = visibility.config.autoResyncOnStall
        isInlineRevealed = visibility.engineState.isRevealed
        includeAlwaysHidden = visibility.engineState.includeAlwaysHidden
        newAppDefault = visibility.config.newAppDefault
        mainRevealMode = visibility.activeDisplayRevealMode()
        discoveredApps = visibility.discoveredApps
        preferredPositions = visibility.preferredPositions.sorted { $0.position < $1.position }
        journalSnapshot = visibility.journalSnapshot
        stallDetectedTargets = visibility.stallDetectedTargets
        lastErrorMessage = visibility.lastErrorMessage
        recoveryNotice = visibility.recoveryNotice
    }

    func requestAccessibility() {
        _ = accessibility.isTrusted(prompt: true)
        syncFromCoordinators()
    }

    func grantPlistAccess() {
        _ = fileAccess.grantAllMissingInteractive()
        visibility.refreshAndReconcile()
        syncFromCoordinators()
    }

    func grantSpecificPlist(_ target: MenuBarPlistTarget) {
        _ = fileAccess.grantInteractive(for: target)
        visibility.refreshAndReconcile()
        syncFromCoordinators()
    }

    func refresh() {
        visibility.refreshAndReconcile()
        syncFromCoordinators()
    }

    func section(for target: VisibilityTarget) -> MenuBarSection {
        if let rule = visibility.config.rules.first(where: { $0.target == target }) {
            return rule.section
        }
        switch target {
        case .app:
            return visibility.config.newAppDefault == .hidden ? .hidden : .visible
        case .systemControl:
            return .visible
        }
    }

    func showWhileFrontmost(for target: VisibilityTarget) -> Bool {
        visibility.config.rules.first(where: { $0.target == target })?.showWhileFrontmost ?? false
    }

    func isProtected(_ appID: String) -> Bool {
        visibility.core.isProtectedAppID(appID)
    }

    func setSection(_ section: MenuBarSection, for target: VisibilityTarget) {
        do {
            try visibility.updateSection(target: target, section: section)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators()
    }

    func setShowWhileFrontmost(_ enabled: Bool, for target: VisibilityTarget) {
        do {
            try visibility.updateShowWhileFrontmost(target: target, enabled: enabled)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators()
    }

    func setNewAppDefault(_ rule: NewAppDefault) {
        do {
            try visibility.updateNewAppDefault(rule)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators()
    }

    func setMainRevealMode(_ mode: RevealMode) {
        do {
            try visibility.updateDisplayRevealMode(displayID: visibility.activeDisplayID, mode: mode)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators()
    }

    func togglePaused() {
        visibility.dispatch(.setPaused(paused: !visibility.engineState.isPaused))
        syncFromCoordinators()
    }

    func togglePresentation() {
        presentation.toggleManualPresentation()
        syncFromCoordinators()
    }

    func setAutoPresentation(_ enabled: Bool) {
        do {
            try presentation.setAutoPresentationEnabled(enabled)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators()
    }

    func setAutoResync(_ enabled: Bool) {
        do {
            try visibility.updateAutoResyncOnStall(enabled)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators()
    }

    func toggleInlineReveal(includeAlwaysHidden: Bool) {
        visibility.dispatch(.clickReveal(includeAlwaysHidden: includeAlwaysHidden))
        syncFromCoordinators()
    }

    func restoreAll() {
        _ = visibility.restoreAllAndCloseJournal(pauseAfter: true)
        syncFromCoordinators()
    }

    func resyncMenuBar() {
        _ = visibility.triggerMenuBarResync(forceManual: true)
        syncFromCoordinators()
    }

    func nudgeSlotLeft(at index: Int) {
        // Ascending by position: index+1 is further LEFT (larger distance from right edge).
        guard index >= 0, index + 1 < preferredPositions.count else { return }
        let moved = preferredPositions[index].key
        let rightNeighbor = preferredPositions[index + 1].key
        let leftNeighbor = (index + 2 < preferredPositions.count) ? preferredPositions[index + 2].key : nil
        do {
            _ = try visibility.reorderSlot(
                movedKey: moved,
                rightNeighbor: rightNeighbor,
                leftNeighbor: leftNeighbor
            )
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators()
    }

    func nudgeSlotRight(at index: Int) {
        // Ascending by position: index-1 is further RIGHT (smaller distance from right edge).
        guard index > 0, index < preferredPositions.count else { return }
        let moved = preferredPositions[index].key
        let leftNeighbor = preferredPositions[index - 1].key
        let rightNeighbor = (index - 2 >= 0) ? preferredPositions[index - 2].key : nil
        do {
            _ = try visibility.reorderSlot(
                movedKey: moved,
                rightNeighbor: rightNeighbor,
                leftNeighbor: leftNeighbor
            )
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        syncFromCoordinators()
    }
}

/// Hosts the compact SwiftUI Phase 1 Engine Inspector window for VM verification (1.5).
@MainActor
final class Phase1ControlWindowController {
    private var window: NSWindow?
    let model: Phase1InspectorModel

    init(
        visibility: VisibilityCoordinator,
        presentation: PresentationCoordinator,
        fileAccess: FileAccessManager,
        accessibility: AccessibilityBridge
    ) {
        self.model = Phase1InspectorModel(
            visibility: visibility,
            presentation: presentation,
            fileAccess: fileAccess,
            accessibility: accessibility
        )
    }

    func showOrFocus() {
        model.syncFromCoordinators()

        if let existing = window {
            NSApp.activate()
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let view = Phase1InspectorView(model: model)
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "Barwise — Phase 1 Engine Inspector (Build P1.5-r2)"
        win.setContentSize(NSSize(width: 720, height: 580))
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.center()
        win.isReleasedWhenClosed = false
        window = win

        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
    }
}

private struct Phase1InspectorView: View {
    @ObservedObject var model: Phase1InspectorModel
    @State private var selectedTab = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            permissionsBar
            statusBanner

            Picker("", selection: $selectedTab) {
                Text("Apps (\(model.discoveredApps.count))").tag(0)
                Text("System Controls").tag(1)
                Text("Positions (\(model.preferredPositions.count))").tag(2)
                Text("Rules & Journal").tag(3)
            }
            .pickerStyle(.segmented)

            Group {
                switch selectedTab {
                case 0:
                    appsTab
                case 1:
                    systemControlsTab
                case 2:
                    positionsTab
                default:
                    rulesAndJournalTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(16)
        .frame(minWidth: 680, minHeight: 520)
    }

    private var permissionsBar: some View {
        HStack(spacing: 10) {
            permissionPill(title: "Accessibility", granted: model.isAccessibilityTrusted) {
                model.requestAccessibility()
            }
            permissionPill(title: "controlcenter.plist", granted: model.hasControlCenterGrant) {
                model.grantSpecificPlist(.controlCenter)
            }
            permissionPill(title: "MenuBar.plist", granted: model.hasMenuBarLayoutGrant) {
                model.grantSpecificPlist(.menuBarLayout)
            }

            Spacer()

            if !model.hasControlCenterGrant || !model.hasMenuBarLayoutGrant {
                Button("Grant Missing") { model.grantPlistAccess() }
            }
            Button("Refresh") { model.refresh() }
        }
    }

    private func permissionPill(title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(granted ? .green : .orange)
                Text(title)
                    .font(.caption)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.5), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Click to grant or re-grant \(title)")
    }

    @ViewBuilder
    private var statusBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button(model.isPaused ? "Resume Barwise" : "Pause Barwise") {
                    model.togglePaused()
                }
                Button(model.isManualPresentation ? "Presentation: ON" : "Presentation: OFF") {
                    model.togglePresentation()
                }
                Button(model.isInlineRevealed ? "Conceal Inline" : "Inline Expand") {
                    model.toggleInlineReveal(includeAlwaysHidden: false)
                }
                Button("Reveal + Always Hidden (⌥)") {
                    model.toggleInlineReveal(includeAlwaysHidden: true)
                }
                Spacer()
                Button("Restore All") {
                    model.restoreAll()
                }
                .tint(.red)
            }

            if !model.stallDetectedTargets.isEmpty {
                HStack {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .foregroundStyle(.orange)
                    Text("MenuBarAgent stall detected for: \(model.stallDetectedTargets.joined(separator: ", "))")
                        .font(.caption)
                    Spacer()
                    Button("Re-sync Menu Bar") { model.resyncMenuBar() }
                }
                .padding(8)
                .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            }

            if let notice = model.recoveryNotice {
                Text("Recovery: \(notice)")
                    .font(.caption)
                    .foregroundStyle(.blue)
            }

            if let err = model.lastErrorMessage {
                Text("Error: \(err)")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var appsTab: some View {
        List {
            ForEach(model.discoveredApps, id: \.key) { entry in
                if let appID = entry.key.canonicalID {
                    let target = VisibilityTarget.app(id: appID)
                    let protected = model.isProtected(appID)
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(appID)
                                .font(.body.monospaced())
                                .lineLimit(1)
                            HStack(spacing: 8) {
                                Text(entry.isAllowed ? "isAllowed: true" : "isAllowed: false")
                                    .font(.caption)
                                    .foregroundStyle(entry.isAllowed ? .green : .secondary)
                                if protected {
                                    Text("Protected")
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(.blue.opacity(0.15), in: Capsule())
                                }
                            }
                        }
                        Spacer()

                        Toggle(
                            "Frontmost",
                            isOn: Binding(
                                get: { model.showWhileFrontmost(for: target) },
                                set: { model.setShowWhileFrontmost($0, for: target) }
                            )
                        )
                        .toggleStyle(.checkbox)
                        .disabled(protected)

                        Picker(
                            "",
                            selection: Binding(
                                get: { model.section(for: target) },
                                set: { model.setSection($0, for: target) }
                            )
                        ) {
                            Text("Visible").tag(MenuBarSection.visible)
                            Text("Hidden").tag(MenuBarSection.hidden)
                            Text("Always Hidden").tag(MenuBarSection.alwaysHidden)
                        }
                        .frame(width: 130)
                        .disabled(protected)
                    }
                }
            }
        }
    }

    private var systemControlsTab: some View {
        List {
            ForEach(model.systemControls, id: \.id) { descriptor in
                let target = VisibilityTarget.systemControl(control: descriptor.id)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(descriptor.displayName)
                        Text("\(descriptor.preferenceDomain) :: \(descriptor.preferenceKey)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { model.section(for: target) },
                            set: { model.setSection($0, for: target) }
                        )
                    ) {
                        Text("Visible").tag(Section.visible)
                        Text("Hidden").tag(Section.hidden)
                        Text("Always Hidden").tag(Section.alwaysHidden)
                    }
                    .frame(width: 130)
                }
            }
        }
    }

    private var positionsTab: some View {
        List {
            ForEach(Array(model.preferredPositions.enumerated()), id: \.element.key) { index, item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.key)
                            .font(.body.monospaced())
                        Text(String(format: "Distance from right edge: %.2f pt", item.position))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    let isClock = (item.key == "module:Clock")
                    Button("← Left") { model.nudgeSlotLeft(at: index) }
                        .disabled(isClock || index + 1 >= model.preferredPositions.count)
                    Button("Right →") { model.nudgeSlotRight(at: index) }
                        .disabled(isClock || index <= 0)
                }
            }
        }
    }

    private var rulesAndJournalTab: some View {
        Form {
            SwiftUI.Section("Behavior Rules") {
                Picker(
                    "New App Default (A6)",
                    selection: Binding(
                        get: { model.newAppDefault },
                        set: { model.setNewAppDefault($0) }
                    )
                ) {
                    Text("Visible").tag(NewAppDefault.visible)
                    Text("Hidden").tag(NewAppDefault.hidden)
                }

                Picker(
                    "Main Display Reveal Mode (A4)",
                    selection: Binding(
                        get: { model.mainRevealMode },
                        set: { model.setMainRevealMode($0) }
                    )
                ) {
                    Text("Barwise Bar").tag(RevealMode.barwiseBar)
                    Text("Inline Expand").tag(RevealMode.inlineExpand)
                }

                Toggle(
                    "Auto-Presentation on Mirroring / Screen Sharing (D3)",
                    isOn: Binding(
                        get: { model.isAutoPresentationEnabled },
                        set: { model.setAutoPresentation($0) }
                    )
                )

                Toggle(
                    "Auto Re-sync MenuBarAgent on Stall (rate-limited 1 / 30s)",
                    isOn: Binding(
                        get: { model.isAutoResyncEnabled },
                        set: { model.setAutoResync($0) }
                    )
                )
            }

            SwiftUI.Section("Atomic Crash-Recovery Journal (WAL)") {
                if let snap = model.journalSnapshot {
                    LabeledContent("Status", value: snap.status == .open ? "Open (active mutations)" : "Cleanly Closed")
                    LabeledContent("Tracked Baseline Entries", value: "\(snap.entryCount)")
                    LabeledContent("Recent Crash Recoveries (60s)", value: "\(snap.recentCrashCount)")
                } else {
                    Text("No journal loaded yet.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
