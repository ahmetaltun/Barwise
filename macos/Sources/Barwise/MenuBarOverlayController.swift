import AppKit
import BarwiseKit
import CoreGraphics
import Foundation
import SwiftUI
import os

/// Click-through borderless panel subclass that overrides `constrainFrameRect(_:to:)` (`M-012`)
/// so per-display menu bar overlays stay anchored at `y = 0` at `layer = 24` (`L-006`).
private final class MenuBarOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Manages one click-through menu bar styling overlay window per active display (`3.2`).
///
/// - Targets `MAIN_MENU_BAR_LAYER (24)` behind `Window Server` so macOS 27 menu bar icons and
///   text remain crisp on top (`L-006`).
/// - Applies `hosting.sizingOptions = []` + post-attachment `setFrame` (`M-010`).
/// - Auto-hides cleanly on displays in full-screen apps (`C8`), when styling is disabled, or when Paused.
@MainActor
final class MenuBarOverlayController {
    private let logger = Logger(subsystem: "com.barwise.app", category: "menu-bar-overlay")
    private let coordinator: OverlayCoordinator

    private var panelsByDisplayID: [String: MenuBarOverlayPanel] = [:]
    private var hostingsByDisplayID: [String: NSHostingController<MenuBarOverlayBackdropView>] = [:]
    private var appliedByDisplayID: [String: (state: MenuBarOverlayViewState, frame: NSRect)] = [:]
    private var lastLoggedSummary: String = ""

    init(coordinator: OverlayCoordinator) {
        self.coordinator = coordinator
    }

    var activeOverlayCount: Int {
        panelsByDisplayID.values.filter(\.isVisible).count
    }

    func syncOverlays() {
        let plans = coordinator.renderPlans
        let activeDisplayIDs = Set(plans.map(\.display.displayId))

        // Tear down overlays for disconnected displays.
        for existingID in Array(panelsByDisplayID.keys) where !activeDisplayIDs.contains(existingID) {
            panelsByDisplayID[existingID]?.orderOut(nil)
            panelsByDisplayID.removeValue(forKey: existingID)
            hostingsByDisplayID.removeValue(forKey: existingID)
            appliedByDisplayID.removeValue(forKey: existingID)
        }

        var visibleCount = 0

        for plan in plans {
            let displayID = plan.display.displayId
            guard plan.isVisible, !plan.layout.rects.isEmpty else {
                if panelsByDisplayID[displayID]?.isVisible == true {
                    panelsByDisplayID[displayID]?.orderOut(nil)
                }
                appliedByDisplayID.removeValue(forKey: displayID)
                continue
            }

            visibleCount += 1
            let shadowBleed: Double = (plan.style.shadowOpacity > 0.001 && plan.style.shadowRadiusPt > 0.1)
                ? ceil(plan.style.shadowRadiusPt * 1.5)
                : 0.0
            let panelTopLeftRect = BarwiseRect(
                x: plan.display.screenBounds.x,
                y: plan.display.screenBounds.y,
                width: plan.display.screenBounds.width,
                height: plan.display.menuBarHeight + shadowBleed
            )
            let cocoaFrame = ScreenGeometryProvider.topLeftToCocoa(panelTopLeftRect)

            let localPillRects = plan.layout.rects.map { rect in
                CGRect(
                    x: rect.x - plan.display.screenBounds.x,
                    y: rect.y - plan.display.screenBounds.y,
                    width: rect.width,
                    height: rect.height
                )
            }
            let viewModel = MenuBarOverlayViewState(
                style: plan.style,
                pillRects: localPillRects,
                effectiveCornerRadius: CGFloat(plan.layout.effectiveCornerRadius),
                bandHeight: CGFloat(plan.display.menuBarHeight)
            )

            let panel = ensurePanel(for: displayID, initialFrame: cocoaFrame, initialState: viewModel)
            if let applied = appliedByDisplayID[displayID],
               panel.isVisible,
               applied.state == viewModel,
               applied.frame == cocoaFrame
            {
                continue
            }

            if let hosting = hostingsByDisplayID[displayID] {
                hosting.rootView = MenuBarOverlayBackdropView(state: viewModel)
            }
            panel.level = NSWindow.Level(rawValue: Int(24))
            panel.setFrame(cocoaFrame, display: true)
            panel.orderFrontRegardless()
            appliedByDisplayID[displayID] = (state: viewModel, frame: cocoaFrame)
        }

        let rectsDesc = plans.flatMap { plan in
            plan.layout.rects.map { r in
                String(format: "(%.0f,%.0f %.0fx%.0f)", r.x, r.y, r.width, r.height)
            }
        }.joined(separator: ",")
        let usedAX = plans.contains { $0.layout.usedContentBounds }
        let summary = "visible=\(visibleCount)/\(plans.count) theme=\(coordinator.activeThemeDisplayName()) dark=\(coordinator.isDarkMode) shape=\(coordinator.activeMenuBarStyle.shape) axBounds=\(usedAX) rects=[\(rectsDesc)]"
        if summary != lastLoggedSummary {
            lastLoggedSummary = summary
            logger.info("Menu bar overlays synced: \(summary, privacy: .public)")
        }
    }

    func closeAllOverlays() {
        for panel in panelsByDisplayID.values {
            panel.orderOut(nil)
        }
        panelsByDisplayID.removeAll()
        hostingsByDisplayID.removeAll()
        appliedByDisplayID.removeAll()
        lastLoggedSummary = ""
    }

    private func ensurePanel(
        for displayID: String,
        initialFrame: NSRect,
        initialState: MenuBarOverlayViewState
    ) -> MenuBarOverlayPanel {
        if let existing = panelsByDisplayID[displayID] {
            return existing
        }

        let panel = MenuBarOverlayPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.canBecomeVisibleWithoutLogin = true
        // M-019 safe (never combine .canJoinAllSpaces with .moveToActiveSpace) and omit
        // .fullScreenAuxiliary so full-screen spaces remain completely unobstructed (C8).
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.level = NSWindow.Level(rawValue: 24)
        panel.isReleasedWhenClosed = false

        let hosting = NSHostingController(rootView: MenuBarOverlayBackdropView(state: initialState))
        // M-010: prevent borderless SwiftUI window collapse.
        hosting.sizingOptions = []
        panel.contentViewController = hosting
        panel.setFrame(initialFrame, display: true)

        panelsByDisplayID[displayID] = panel
        hostingsByDisplayID[displayID] = hosting
        return panel
    }
}

// MARK: - SwiftUI Menu Bar Overlay Renderer

struct MenuBarOverlayViewState: Equatable {
    let style: MenuBarStyle
    let pillRects: [CGRect]
    let effectiveCornerRadius: CGFloat
    let bandHeight: CGFloat
}

struct MenuBarOverlayBackdropView: View {
    let state: MenuBarOverlayViewState

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(state.pillRects.enumerated()), id: \.offset) { _, rect in
                MenuBarPillSurface(
                    fill: state.style.fill,
                    shape: state.style.shape,
                    cornerRadius: state.effectiveCornerRadius,
                    borderWidth: CGFloat(state.style.borderWidthPt),
                    borderColor: state.style.borderColor.swiftUIColor,
                    shadowRadius: CGFloat(state.style.shadowRadiusPt),
                    shadowOpacity: state.style.shadowOpacity
                )
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.origin.x, y: rect.origin.y)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: 0.14), value: state.pillRects)
    }
}

/// Reusable themed surface renderer shared by both top menu bar overlays (`3.2`) and
/// the floating Barwise Bar (`C5`).
struct MenuBarPillSurface: View {
    let fill: MenuBarFill
    let shape: MenuBarShape
    let cornerRadius: CGFloat
    let borderWidth: CGFloat
    let borderColor: Color
    let shadowRadius: CGFloat
    let shadowOpacity: Double
    var preferLightweightGlass: Bool = false

    var body: some View {
        let clipShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            fillLayer(clipShape: clipShape)

            if borderWidth > 0.05 {
                if shape == .fullWidth {
                    // Clean edge-to-edge bottom hairline for Full Width bars.
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Rectangle()
                            .fill(borderColor)
                            .frame(height: borderWidth)
                    }
                } else {
                    clipShape
                        .strokeBorder(borderColor, lineWidth: borderWidth)
                }
            }
        }
        .clipShape(clipShape)
        .shadow(
            color: shadowOpacity > 0.001 ? Color.black.opacity(shadowOpacity) : .clear,
            radius: shadowRadius,
            x: 0,
            y: shadowRadius > 0.1 ? 2 : 0
        )
    }

    @ViewBuilder
    private func fillLayer(clipShape: RoundedRectangle) -> some View {
        switch fill {
        case .liquidGlass(let opacity, let tint, let tintOpacity):
            ZStack {
                if !preferLightweightGlass, #available(macOS 26.0, *) {
                    Color.clear
                        .glassEffect(.regular, in: clipShape)
                        .opacity(opacity)
                } else {
                    clipShape
                        .fill(.ultraThinMaterial)
                        .opacity(opacity)
                }
                if let tint, tintOpacity > 0.001 {
                    clipShape
                        .fill(tint.swiftUIColor.opacity(tintOpacity))
                }
            }

        case .solidColor(let color):
            clipShape
                .fill(color.swiftUIColor)

        case .linearGradient(let startColor, let endColor, let angleDegrees):
            let points = Self.gradientPoints(angleDegrees: angleDegrees)
            clipShape
                .fill(
                    LinearGradient(
                        colors: [startColor.swiftUIColor, endColor.swiftUIColor],
                        startPoint: points.start,
                        endPoint: points.end
                    )
                )
        }
    }

    private static func gradientPoints(angleDegrees: Double) -> (start: UnitPoint, end: UnitPoint) {
        let radians = angleDegrees * .pi / 180.0
        let dx = cos(radians) * 0.5
        let dy = sin(radians) * 0.5
        return (
            start: UnitPoint(x: 0.5 - dx, y: 0.5 - dy),
            end: UnitPoint(x: 0.5 + dx, y: 0.5 + dy)
        )
    }
}

// MARK: - RgbaColor <-> SwiftUI Color / NSColor Helpers

extension RgbaColor {
    var swiftUIColor: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    init(swiftUIColor: Color) {
        let nsColor = NSColor(swiftUIColor).usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        self.init(
            r: Double(max(0, min(1, nsColor.redComponent))),
            g: Double(max(0, min(1, nsColor.greenComponent))),
            b: Double(max(0, min(1, nsColor.blueComponent))),
            a: Double(max(0, min(1, nsColor.alphaComponent)))
        )
    }
}
