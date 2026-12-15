import AppKit
import BarwiseKit
import CoreGraphics
import Foundation
import SwiftUI
import os

/// Borderless panel subclass that overrides `constrainFrameRect(_:to:)` so
/// overlays remain anchored at the top menu bar (`y = 0`) at any `CGWindowLevel` (M-012).
private final class UnconstrainedOverlayPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Phase 0 probe: one click-through overlay panel per screen at a chosen
/// `CGWindowLevel`, plus a floating HUD to step levels live and inspect
/// `MenuBarAgent`'s exact `kCGWindowLayer` values.
@MainActor
final class OverlayProbeController: ObservableObject {
    private let logger = Logger(subsystem: "com.barwise.app", category: "overlay-probe")

    @Published var config: OverlayProbeConfig = OverlayProbeConfig() {
        didSet {
            applyConfig()
        }
    }

    @Published var lastLayerReport: String = ""

    var onProbeActiveChange: ((Bool) -> Void)?

    private var overlayPanels: [NSPanel] = []
    private var overlayHostings: [NSHostingController<OverlayBackdropView>] = []
    private var hudPanel: NSPanel?
    nonisolated(unsafe) private var screenObserverToken: NSObjectProtocol?

    var isProbeActive: Bool {
        config.isEnabled && overlayPanels.isEmpty == false
    }

    init() {
        screenObserverToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.screenParametersChanged()
            }
        }
    }

    deinit {
        if let token = screenObserverToken {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - HUD

    func toggleHUD() {
        if let panel = hudPanel, panel.isVisible {
            panel.orderOut(nil)
            hudPanel = nil
            logger.info("Overlay probe HUD closed")
            onProbeActiveChange?(isProbeActive)
            return
        }

        if let panel = hudPanel {
            NSApp.activate()
            panel.orderFrontRegardless()
            logger.info("Overlay probe HUD shown")
            return
        }

        let initialSize = NSSize(width: 380, height: 520)
        let hostingController = NSHostingController(rootView: OverlayProbeHUDView(controller: self))
        hostingController.sizingOptions = []
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Overlay Level Probe"
        panel.contentViewController = hostingController
        panel.setContentSize(initialSize)
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.center()
        hudPanel = panel
        NSApp.activate()
        panel.orderFrontRegardless()
        logger.info("Overlay probe HUD opened")
    }

    func logCurrentFinding() {
        let clamped = config.clamped()
        let version = ProcessInfo.processInfo.operatingSystemVersionString
        let frames = overlayPanels.map { NSStringFromRect($0.frame) }.joined(separator: ", ")
        logger.info(
            "Overlay probe finding: effectiveLevel=\(clamped.effectiveLevel) base=\(clamped.baseLevel.rawValue, privacy: .public) offset=\(clamped.levelOffset) style=\(clamped.style.rawValue, privacy: .public) opacity=\(clamped.opacity, privacy: .public) screens=\(NSScreen.screens.count) frames=\(frames, privacy: .public) macOS=\(version, privacy: .public)"
        )
    }

    /// Reads on-screen window metadata (owner, layer, bounds, alpha) without
    /// requesting Screen Recording permission, focusing on menu bar processes.
    func inspectMenuBarWindowLayers() -> String {
        let options: CGWindowListOption = [.optionOnScreenOnly]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            let msg = "CGWindowListCopyWindowInfo returned nil"
            logger.error("\(msg, privacy: .public)")
            lastLayerReport = msg
            return msg
        }

        let interestingOwners = [
            "MenuBarAgent",
            "ControlCenter",
            "Window Server",
            "SystemUIServer",
            "Barwise"
        ]

        var lines: [String] = []
        for entry in rawList {
            let owner = (entry[kCGWindowOwnerName as String] as? String) ?? "<unknown>"
            let layer = (entry[kCGWindowLayer as String] as? Int) ?? -999
            let alpha = (entry[kCGWindowAlpha as String] as? Double) ?? 1.0
            let boundsDict = entry[kCGWindowBounds as String] as? [String: Any]
            let bx = (boundsDict?["X"] as? Double) ?? 0
            let by = (boundsDict?["Y"] as? Double) ?? 0
            let bw = (boundsDict?["Width"] as? Double) ?? 0
            let bh = (boundsDict?["Height"] as? Double) ?? 0

            let isInterestingOwner = interestingOwners.contains { owner.localizedCaseInsensitiveContains($0) }
            let isMenuBarBand = by <= 5 && bh > 0 && bh <= 64
            if isInterestingOwner || isMenuBarBand {
                lines.append(
                    String(
                        format: "%@ | layer=%d | alpha=%.2f | rect=(%.0f,%.0f %.0fx%.0f)",
                        owner,
                        layer,
                        alpha,
                        bx,
                        by,
                        bw,
                        bh
                    )
                )
            }
        }

        let report = lines.isEmpty
            ? "No menu-bar-band or MenuBarAgent windows found (total scanned: \(rawList.count))"
            : lines.joined(separator: "\n")

        lastLayerReport = report
        logger.info("MenuBar window layers (\(lines.count) matches):\n\(report, privacy: .public)")
        return report
    }

    // MARK: - Overlay panels

    private func applyConfig() {
        let clamped = config.clamped()
        if clamped.isEnabled == false {
            closeAllOverlays()
            return
        }
        if overlayPanels.isEmpty {
            rebuildOverlays()
        } else {
            for (index, panel) in overlayPanels.enumerated() {
                panel.level = NSWindow.Level(rawValue: Int(clamped.effectiveLevel))
                if index < overlayHostings.count {
                    overlayHostings[index].rootView = OverlayBackdropView(config: clamped)
                }
                panel.orderFrontRegardless()
            }
            logger.info(
                "Overlay probe updated to level \(clamped.effectiveLevel) (style=\(clamped.style.rawValue, privacy: .public))"
            )
            onProbeActiveChange?(isProbeActive)
        }
    }

    private func rebuildOverlays() {
        closeAllOverlays()

        let clamped = config.clamped()
        guard clamped.isEnabled else { return }

        for screen in NSScreen.screens {
            let topInset = screen.frame.maxY - screen.visibleFrame.maxY
            let bandHeight: CGFloat = topInset > 0 ? topInset : max(NSStatusBar.system.thickness, 24)
            let frame = NSRect(
                x: screen.frame.minX,
                y: screen.frame.maxY - bandHeight,
                width: screen.frame.width,
                height: bandHeight
            )

            let panel = UnconstrainedOverlayPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            panel.ignoresMouseEvents = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.canBecomeVisibleWithoutLogin = true
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            panel.level = NSWindow.Level(rawValue: Int(clamped.effectiveLevel))
            panel.isReleasedWhenClosed = false

            let hosting = NSHostingController(rootView: OverlayBackdropView(config: clamped))
            // Prevent NSHostingController from shrinking the borderless panel to 0x0 (M-010).
            hosting.sizingOptions = []
            panel.contentViewController = hosting
            panel.setFrame(frame, display: true)

            overlayPanels.append(panel)
            overlayHostings.append(hosting)
            panel.orderFrontRegardless()
        }

        let frames = overlayPanels.map { NSStringFromRect($0.frame) }.joined(separator: ", ")
        logger.info(
            "Overlay probe active on \(self.overlayPanels.count) screen(s) at level \(clamped.effectiveLevel) frames=\(frames, privacy: .public)"
        )
        onProbeActiveChange?(isProbeActive)
    }

    func closeAllOverlays() {
        for panel in overlayPanels {
            panel.orderOut(nil)
        }
        overlayPanels.removeAll()
        overlayHostings.removeAll()
        onProbeActiveChange?(isProbeActive)
    }

    private func screenParametersChanged() {
        logger.info("Screen parameters changed; refreshing overlay probe displays")
        if config.isEnabled {
            rebuildOverlays()
        }
    }
}

// MARK: - Backdrop

struct OverlayBackdropView: View {
    var config: OverlayProbeConfig

    var body: some View {
        Group {
            switch config.style {
            case .diagnosticTint:
                diagnosticTintBackdrop
            case .liquidGlass:
                glassBackdrop
            case .solidDark:
                Rectangle().fill(Color.black)
            case .splitPills:
                splitPillsBackdrop
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(config.clamped().opacity)
    }

    private var diagnosticTintBackdrop: some View {
        ZStack {
            Rectangle()
                .fill(Color.indigo.opacity(0.85))
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Rectangle()
                    .fill(Color.yellow)
                    .frame(height: 2)
            }
        }
    }

    @ViewBuilder
    private var glassBackdrop: some View {
        if #available(macOS 26.0, *) {
            Color.clear
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.ultraThinMaterial)
        }
    }

    @ViewBuilder
    private var splitPillsBackdrop: some View {
        HStack(spacing: 8) {
            pillView
            Spacer(minLength: 0)
            pillView
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private var pillView: some View {
        if #available(macOS 26.0, *) {
            Color.clear
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.ultraThinMaterial)
        }
    }
}

// MARK: - HUD view

struct OverlayProbeHUDView: View {
    @ObservedObject var controller: OverlayProbeController

    private var config: OverlayProbeConfig {
        controller.config
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Overlay Level Probe")
                    .font(.headline)

            Toggle("Enabled", isOn: $controller.config.isEnabled)

            VStack(alignment: .leading, spacing: 4) {
                Text("Base level")
                    .font(.caption)
                Picker("Base level", selection: $controller.config.baseLevel) {
                    ForEach(OverlayProbeBaseLevel.allCases) { level in
                        Text(level.displayName).tag(level)
                    }
                }
                .labelsHidden()
            }

            Stepper(
                value: Binding<Int>(
                    get: { Int(controller.config.levelOffset) },
                    set: { controller.config.levelOffset = Int32($0) }
                ),
                in: -10...10
            ) {
                Text("Level offset: \(controller.config.levelOffset)")
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Style")
                    .font(.caption)
                Picker("Style", selection: $controller.config.style) {
                    ForEach(OverlayProbeStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Opacity: \(Int((controller.config.opacity * 100).rounded()))%")
                    .font(.caption)
                Slider(value: $controller.config.opacity, in: 0.1...1.0, step: 0.05)
            }

            Divider()

            Text("Exact CGWindowLevel: \(config.clamped().effectiveLevel)")
                .font(.system(.body, design: .monospaced))
            Text("Displays: \(NSScreen.screens.count)")
            Text(config.summaryText)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("Inspect Window Layers") {
                    _ = controller.inspectMenuBarWindowLayers()
                }
                Button("Log Finding") {
                    controller.logCurrentFinding()
                }
                Spacer()
                Button("Close") {
                    controller.toggleHUD()
                }
            }

            if controller.lastLayerReport.isEmpty == false {
                ScrollView {
                    Text(controller.lastLayerReport)
                        .font(.system(.caption2, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 110)
                .padding(6)
                .background(Color.secondary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
