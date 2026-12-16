import AppKit
import BarwiseKit
import SwiftUI

/// Step identifiers for the Guided Onboarding Setup Assistant (`4.1`).
enum OnboardingStep: Int, CaseIterable, Identifiable {
    case welcome = 0
    case accessibility = 1
    case menuBarFiles = 2
    case verification = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: return "Welcome"
        case .accessibility: return "Accessibility"
        case .menuBarFiles: return "Menu Bar Files"
        case .verification: return "Ready"
        }
    }
}

/// Observable view model powering the Guided Setup Assistant window (`4.1`).
@MainActor
final class GuidedOnboardingModel: ObservableObject {
    @Published var currentStep: OnboardingStep = .welcome
    @Published var snapshot: PermissionHealthSnapshot
    @Published var isMenuBarAgentAttached: Bool = false
    @Published var coreHealthSummary: String = ""

    var onRequestAccessibility: (() -> Void)?
    var onOpenAccessibilitySettings: (() -> Void)?
    var onGrantPlistTarget: ((MenuBarPlistTarget) -> Void)?
    var onRefreshState: (() -> Void)?
    var onFinishAndOpenSettings: (() -> Void)?
    var onRequestClose: ((Bool) -> Void)?
    var onClose: ((Bool) -> Void)?

    private let permissionHealth: PermissionHealthCoordinator
    private let accessibility: AccessibilityBridge
    private let core: CoreBridge

    init(
        permissionHealth: PermissionHealthCoordinator,
        accessibility: AccessibilityBridge,
        core: CoreBridge
    ) {
        self.permissionHealth = permissionHealth
        self.accessibility = accessibility
        self.core = core
        self.snapshot = permissionHealth.snapshot
        let health = core.health()
        self.coreHealthSummary = "v\(health.version) (\(health.targetArch)) — \(health.status.uppercased())"
        refreshLiveChecks()
    }

    func refreshLiveChecks() {
        let nextSnapshot = permissionHealth.refresh()
        if snapshot != nextSnapshot {
            snapshot = nextSnapshot
        }
        let nextAttached = accessibility.isAttachedToMenuBarAgent
        if isMenuBarAgentAttached != nextAttached {
            isMenuBarAgentAttached = nextAttached
        }
    }
}

/// Hosts the native macOS 27 Guided Onboarding Setup Assistant (`4.1`).
@MainActor
final class GuidedOnboardingWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var pollTimer: Timer?
    private var didNotifyCloseForCurrentShow = false
    let model: GuidedOnboardingModel
    var onVisibilityChanged: ((Bool) -> Void)?

    init(
        permissionHealth: PermissionHealthCoordinator,
        accessibility: AccessibilityBridge,
        core: CoreBridge
    ) {
        self.model = GuidedOnboardingModel(
            permissionHealth: permissionHealth,
            accessibility: accessibility,
            core: core
        )
        super.init()
        self.model.onRequestClose = { [weak self] markCompleted in
            self?.close(markCompleted: markCompleted)
        }
    }

    var isVisible: Bool {
        window?.isVisible ?? false
    }

    func show(initialStep: OnboardingStep = .welcome) {
        didNotifyCloseForCurrentShow = false
        model.currentStep = initialStep
        model.refreshLiveChecks()
        onVisibilityChanged?(true)

        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            startLivePolling()
            return
        }

        let initialSize = NSSize(width: 620, height: 500)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "Barwise Setup Assistant"
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.delegate = self

        let view = GuidedOnboardingView(model: model)
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = []
        win.contentViewController = hosting
        win.setContentSize(initialSize)
        win.center()
        window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        startLivePolling()
    }

    func close(markCompleted: Bool) {
        stopLivePolling()
        window?.orderOut(nil)
        onVisibilityChanged?(false)
        notifyCloseIfNeeded(markCompleted: markCompleted)
    }

    func windowWillClose(_ notification: Notification) {
        stopLivePolling()
        onVisibilityChanged?(false)
        notifyCloseIfNeeded(markCompleted: true)
    }

    private func notifyCloseIfNeeded(markCompleted: Bool) {
        guard !didNotifyCloseForCurrentShow else { return }
        didNotifyCloseForCurrentShow = true
        model.onClose?(markCompleted)
    }

    private func startLivePolling() {
        stopLivePolling()
        // Poll every 1.0s ONLY while the Setup Assistant window is visibly open so System Settings grants
        // flip badges green in real time without costing any idle CPU once closed.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.isVisible else {
                    self.stopLivePolling()
                    return
                }
                self.model.refreshLiveChecks()
            }
        }
    }

    private func stopLivePolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }
}

private struct GuidedOnboardingView: View {
    @ObservedObject var model: GuidedOnboardingModel

    var body: some View {
        VStack(spacing: 0) {
            stepHeader
            Divider()
            ScrollView {
                stepBody
                    .padding(24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footerBar
        }
        .frame(width: 620, height: 500)
    }

    private var stepHeader: some View {
        HStack(spacing: 14) {
            ForEach(OnboardingStep.allCases) { step in
                let isCurrent = (model.currentStep == step)
                let isDone = stepIsSatisfied(step)
                Button {
                    model.currentStep = step
                    model.refreshLiveChecks()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isDone ? "checkmark.circle.fill" : "\(step.rawValue + 1).circle.fill")
                            .foregroundStyle(isDone ? .green : (isCurrent ? Color.accentColor : .secondary))
                        Text(step.title)
                            .font(.caption)
                            .fontWeight(isCurrent ? .semibold : .regular)
                            .foregroundStyle(isCurrent ? .primary : .secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        isCurrent ? Color.accentColor.opacity(0.12) : Color.clear,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }

    @ViewBuilder
    private var stepBody: some View {
        switch model.currentStep {
        case .welcome:
            welcomeStep
        case .accessibility:
            accessibilityStep
        case .menuBarFiles:
            menuBarFilesStep
        case .verification:
            verificationStep
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                if let appIcon = NSApplication.shared.applicationIconImage {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 56, height: 56)
                        .accessibilityLabel("Barwise")
                } else {
                    Image(systemName: "menubar.rectangle")
                        .font(.system(size: 40, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to Barwise")
                        .font(.title.bold())
                    Text("Native menu bar organization, visual styling, and a toggleable Liquid Glass Barwise Bar built for macOS 27.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                featureRow(
                    symbol: "hand.raised.shield.fill",
                    tint: .green,
                    title: "Least-Privilege Privacy — Zero Screen Recording",
                    detail: "Barwise never asks for Screen Recording or Full Disk Access. It uses native Accessibility plus one-time access to two macOS 27 menu bar preference files."
                )
                featureRow(
                    symbol: "arrow.uturn.backward.circle.fill",
                    tint: .blue,
                    title: "Crash-Safe Restoration Guaranteed",
                    detail: "Every menu bar switch is logged in an atomic recovery journal before it changes, and cleanly restored whenever you pause or quit Barwise."
                )
                featureRow(
                    symbol: "paintbrush.fill",
                    tint: .purple,
                    title: "Native macOS 27 Customization",
                    detail: "Hide apps without breaking Clock, Notification Center, or Focus, reorder items without hijacking your cursor, and style your menu bar with 6 curated presets."
                )
            }
            .padding(14)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var accessibilityStep: some View {
        let is27_3 = model.snapshot.macOSVersion.isMacOS27_3OrLater
        let isPartial = model.snapshot.isPartiallyScopedAccessibility
        let fullyTrusted = model.snapshot.isAccessibilityGranted && !isPartial

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(is27_3 ? "Step 1: Grant System & App Protection Override" : "Step 1: Grant Accessibility Permission")
                    .font(.title2.bold())
                Spacer()
                statusBadge(granted: fullyTrusted)
            }

            Text(
                is27_3
                    ? "On macOS 27.3+, Apple renamed the Accessibility permission for utilities to **System & App Protection Override**. Barwise uses it solely to observe menu bar layout changes, mirror hidden app menus without flicker, detect enabled triggers, and hug Split Pill overlays. Barwise still has zero Screen Recording and zero Full Disk Access."
                    : "Barwise uses macOS Accessibility to observe menu bar layout changes, mirror hidden app menus directly below the Barwise Bar without flicker, detect empty-space clicks, and hug Split Pill overlays around your icons."
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)

            if isPartial {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(model.snapshot.degradedBannerDetail)
                        .font(.caption)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("How to enable:")
                    .font(.headline)
                if is27_3 {
                    Text(
                        "1. Click **Register & Open Settings** below to open Privacy & Security → **System & App Protection Override**.\n2. Click **+** → **Recently Requested → Barwise** (or *Choose App…*).\n3. Click **Override System Protections** *(not “Choose Apps”)* so Barwise can observe `MenuBarAgent` and all menu bar apps, confirm Apple's disclosure cards, and authenticate.\n4. This window updates automatically once macOS confirms trust."
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)

                    Divider()

                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text("Tip: macOS 27.3 displays a blue menu bar Live Activity badge for apps using this permission. To keep it quiet, click **(i)** next to Barwise in System & App Protection Override and turn off **Live Activities**.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("1. Click **Request Accessibility Access** below (or open Privacy & Security → Accessibility).\n2. Toggle **Barwise** ON in the Accessibility list.\n3. This window updates automatically the moment macOS confirms trust.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                Button(is27_3 ? "Register & Open Settings" : "Request Accessibility Access") {
                    model.onRequestAccessibility?()
                    if is27_3 {
                        model.onOpenAccessibilitySettings?()
                    }
                    model.refreshLiveChecks()
                }
                .buttonStyle(.borderedProminent)
                .disabled(fullyTrusted)

                Button(is27_3 ? "Open Protection Override…" : "Open System Settings → Accessibility") {
                    model.onOpenAccessibilitySettings?()
                }

                Spacer()

                Button("Re-check Now") {
                    model.onRefreshState?()
                    model.refreshLiveChecks()
                }
            }
        }
    }

    private var menuBarFilesStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Step 2: Grant Access to 2 Menu Bar Files")
                    .font(.title2.bold())
                Spacer()
                Text("\( (model.snapshot.hasControlCenterPlistAccess ? 1 : 0) + (model.snapshot.hasMenuBarLayoutPlistAccess ? 1 : 0) ) / 2 Granted")
                    .font(.caption.bold())
                    .foregroundStyle(
                        (model.snapshot.hasControlCenterPlistAccess && model.snapshot.hasMenuBarLayoutPlistAccess)
                            ? .green : .orange
                    )
            }

            Text("Instead of asking for Full Disk Access, Barwise asks you to select just the two macOS 27 preference files that store menu bar switches and item order. Each picker opens directly inside the target folder—simply select the highlighted `.plist` file and click **Grant Access**.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            plistGrantCard(
                stepLabel: "File 1 of 2",
                fileName: MenuBarPlistTarget.controlCenter.fileName,
                folderPath: "~/\(MenuBarPlistTarget.controlCenter.relativeDirectoryPath)",
                purpose: "Controls per-app Show/Hide switches safely without breaking Clock or Focus.",
                granted: model.snapshot.hasControlCenterPlistAccess,
                action: {
                    model.onGrantPlistTarget?(.controlCenter)
                    model.refreshLiveChecks()
                }
            )

            plistGrantCard(
                stepLabel: "File 2 of 2",
                fileName: MenuBarPlistTarget.menuBarLayout.fileName,
                folderPath: "~/\(MenuBarPlistTarget.menuBarLayout.relativeDirectoryPath)",
                purpose: "Stores horizontal icon order so Barwise can reorder items without moving your mouse.",
                granted: model.snapshot.hasMenuBarLayoutPlistAccess,
                action: {
                    model.onGrantPlistTarget?(.menuBarLayout)
                    model.refreshLiveChecks()
                }
            )
        }
    }

    private var verificationStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: model.snapshot.isHealthy ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.title)
                    .foregroundStyle(model.snapshot.isHealthy ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.snapshot.isHealthy ? "Barwise Is Ready!" : "Setup Partially Complete (Degraded Mode)")
                        .font(.title2.bold())
                    Text(model.snapshot.isHealthy
                         ? "All permissions are active. Left-click the Barwise menu bar icon to reveal hidden items, or right-click to switch themes and open Settings."
                         : model.snapshot.degradedBannerDetail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                checklistRow(
                    title: model.snapshot.macOSVersion.isMacOS27_3OrLater
                        ? "System & App Protection Override"
                        : "Accessibility Permission",
                    detail: model.snapshot.isPartiallyScopedAccessibility
                        ? "Limited scope — switch from 'Choose Apps' to 'Override System Protections'"
                        : (model.snapshot.isAccessibilityGranted ? "Trusted" : "Missing — menu mirroring & triggers paused"),
                    ok: model.snapshot.isAccessibilityGranted && !model.snapshot.isPartiallyScopedAccessibility
                )
                Divider()
                checklistRow(
                    title: "Control Center Menu Bar File",
                    detail: model.snapshot.hasControlCenterPlistAccess ? "Bookmark active" : "Missing — app hiding paused",
                    ok: model.snapshot.hasControlCenterPlistAccess
                )
                Divider()
                checklistRow(
                    title: "Menu Bar Layout File",
                    detail: model.snapshot.hasMenuBarLayoutPlistAccess ? "Bookmark active" : "Missing — slot reordering paused",
                    ok: model.snapshot.hasMenuBarLayoutPlistAccess
                )
                Divider()
                checklistRow(
                    title: "MenuBarAgent Layout Observer",
                    detail: model.isMenuBarAgentAttached
                        ? "Attached live"
                        : (model.snapshot.isPartiallyScopedAccessibility
                            ? "Blocked by partial scope — choose 'Override System Protections'"
                            : (model.snapshot.macOSVersion.isMacOS27_3OrLater
                                ? "Waiting for System & App Protection Override"
                                : "Waiting for Accessibility")),
                    ok: model.isMenuBarAgentAttached
                )
                Divider()
                checklistRow(
                    title: "Barwise Rust Core",
                    detail: model.coreHealthSummary,
                    ok: true
                )
            }
            .padding(14)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack {
                Button("Re-verify Checklist") {
                    model.onRefreshState?()
                    model.refreshLiveChecks()
                }
                Spacer()
                Button("Open Barwise Settings") {
                    model.onFinishAndOpenSettings?()
                }
            }
        }
    }

    private var footerBar: some View {
        HStack {
            if model.currentStep == .welcome {
                Button("Skip for Now") {
                    model.onRequestClose?(true)
                }
                .foregroundStyle(.secondary)
            } else {
                Button("Back") {
                    if let prev = OnboardingStep(rawValue: model.currentStep.rawValue - 1) {
                        model.currentStep = prev
                        model.refreshLiveChecks()
                    }
                }
            }

            Spacer()

            if model.currentStep != .verification {
                Button("Continue") {
                    if let next = OnboardingStep(rawValue: model.currentStep.rawValue + 1) {
                        model.currentStep = next
                        model.refreshLiveChecks()
                    }
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Finish") {
                    model.onRequestClose?(true)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func stepIsSatisfied(_ step: OnboardingStep) -> Bool {
        switch step {
        case .welcome:
            return model.currentStep.rawValue > 0
        case .accessibility:
            return model.snapshot.isAccessibilityGranted
        case .menuBarFiles:
            return model.snapshot.hasControlCenterPlistAccess && model.snapshot.hasMenuBarLayoutPlistAccess
        case .verification:
            return model.snapshot.isHealthy
        }
    }

    private func featureRow(symbol: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func plistGrantCard(
        stepLabel: String,
        fileName: String,
        folderPath: String,
        purpose: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "doc.badge.gearshape")
                .font(.title2)
                .foregroundStyle(granted ? .green : Color.accentColor)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(stepLabel)
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                    Text(fileName)
                        .font(.subheadline.monospaced().weight(.semibold))
                }
                Text(purpose)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(folderPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Button(granted ? "Re-select..." : "Grant Access...") {
                action()
            }
            .buttonStyle(.bordered)
        }
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func checklistRow(title: String, detail: String, ok: Bool) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? .green : .orange)
            Text(title)
                .font(.subheadline.weight(.medium))
            Spacer()
            Text(detail)
                .font(.caption)
                .foregroundStyle(ok ? Color.secondary : Color.orange)
        }
    }

    private func statusBadge(granted: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: granted ? "checkmark.circle.fill" : "clock.fill")
            Text(granted ? "Granted" : "Pending")
        }
        .font(.caption.bold())
        .foregroundStyle(granted ? .green : .orange)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background((granted ? Color.green : Color.orange).opacity(0.14), in: Capsule())
    }
}
