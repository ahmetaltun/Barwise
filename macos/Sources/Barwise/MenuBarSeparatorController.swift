import AppKit
import BarwiseKit
import Foundation
import os

/// Owns strictly passive, visual-only `NSStatusItem` separators on the top macOS 27 menu bar.
///
/// Design invariants:
/// - Zero click action, zero context menu, and `highlightsBy = []` so clicking does nothing and
///   never flashes a button highlight, while native `⌘`-dragging along the menu bar still works.
/// - Each separator uses a stable `autosaveName` (`barwise-sep-<id>`) so macOS 27 persists its
///   exact `TrailingItemPreferredPositions` slot across launches and lets the Layout Editor
///   reorder it cursor-free.
/// - Auto-hides cleanly during Presentation Mode or when Barwise is paused, and removes all
///   items cleanly on quit (zero plist mutation or crash-journal footprint).
@MainActor
final class MenuBarSeparatorController {
    private let logger = Logger(subsystem: "com.barwise.app", category: "separators")
    private let core: CoreBridge

    private var statusItems: [String: NSStatusItem] = [:]
    private var appliedConfigs: [String: MenuBarSeparator] = [:]
    private var lastHiddenState: Bool = false

    init(core: CoreBridge) {
        self.core = core
    }

    /// Synchronizes top menu bar `NSStatusItem` instances with `separators`.
    /// Returns `true` when items were added or removed so callers can schedule a position refresh.
    @discardableResult
    func sync(separators: [MenuBarSeparator], shouldHideAll: Bool) -> Bool {
        let topBarSeparators = separators.filter { $0.location == .topMenuBar }
        let desiredIDs = Set(topBarSeparators.map(\.id))
        var didMutateMembership = false

        // 1. Remove deleted or relocated-to-BarwiseBar separators.
        let staleIDs = statusItems.keys.filter { !desiredIDs.contains($0) }
        for id in staleIDs {
            if let item = statusItems.removeValue(forKey: id) {
                NSStatusBar.system.removeStatusItem(item)
                didMutateMembership = true
            }
            appliedConfigs.removeValue(forKey: id)
        }

        // 2. Create or update active top menu bar separators.
        for sep in topBarSeparators {
            let item: NSStatusItem
            let isNew: Bool
            if let existing = statusItems[sep.id] {
                item = existing
                isNew = false
            } else {
                let created = NSStatusBar.system.statusItem(withLength: CGFloat(core.separatorTotalWidthPt(sep)))
                created.autosaveName = core.separatorAutosaveName(sep.id)
                created.behavior = []
                statusItems[sep.id] = created
                item = created
                isNew = true
                didMutateMembership = true
                logger.info("Created top menu bar passive separator id=\(sep.id, privacy: .public) style=\(String(describing: sep.style), privacy: .public) totalWidth=\(self.core.separatorTotalWidthPt(sep))pt (L:\(sep.leadingSpacePt) R:\(sep.trailingSpacePt))")
            }

            if isNew || appliedConfigs[sep.id] != sep {
                configurePassiveStatusItem(item, for: sep)
                appliedConfigs[sep.id] = sep
            }

            if isNew || lastHiddenState != shouldHideAll || item.isVisible == shouldHideAll {
                item.isVisible = !shouldHideAll
            }
        }

        lastHiddenState = shouldHideAll
        return didMutateMembership
    }

    func removeAll() {
        for (_, item) in statusItems {
            NSStatusBar.system.removeStatusItem(item)
        }
        statusItems.removeAll()
        appliedConfigs.removeAll()
    }

    // MARK: - Passive Rendering

    private func configurePassiveStatusItem(_ item: NSStatusItem, for sep: MenuBarSeparator) {
        let totalWidth = CGFloat(core.separatorTotalWidthPt(sep))
        item.length = totalWidth
        guard let button = item.button else { return }

        // Strictly passive: no click action, no menu, no tooltip, no press-highlight flash.
        button.action = nil
        button.target = nil
        button.menu = nil
        button.toolTip = nil
        button.title = ""
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.isEnabled = true

        if let cell = button.cell as? NSButtonCell {
            cell.highlightsBy = []
            cell.showsStateBy = []
        }

        switch sep.style {
        case .blankSpacer:
            button.image = nil
            button.alphaValue = 1.0
        case .hairline, .dot, .slash:
            button.image = Self.renderTemplateImage(
                for: sep,
                coreWidth: CGFloat(core.separatorCoreWidthPt(sep)),
                totalWidth: totalWidth
            )
            button.alphaValue = CGFloat(sep.opacityPercent) / 100.0
        }
    }

    /// Renders a crisp, Retina-aware AppKit template image (`isTemplate = true`) so macOS 27
    /// automatically adapts the separator glyph to light/dark menu bars and Liquid Glass overlays.
    ///
    /// Draws the glyph centered inside `[leadingSpacePt, leadingSpacePt + coreWidth]` so
    /// asymmetric left/right spacing shifts the visible divider accurately.
    static func renderTemplateImage(
        for sep: MenuBarSeparator,
        coreWidth: CGFloat,
        totalWidth: CGFloat
    ) -> NSImage? {
        guard sep.style != .blankSpacer else { return nil }

        let width = max(4.0, totalWidth)
        let height: CGFloat = 18.0
        let size = NSSize(width: width, height: height)
        let glyphCenterX = CGFloat(sep.leadingSpacePt) + coreWidth * 0.5

        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.labelColor.setFill()
            NSColor.labelColor.setStroke()

            switch sep.style {
            case .hairline:
                let barWidth: CGFloat = 1.25
                let barHeight: CGFloat = 13.0
                let barRect = NSRect(
                    x: glyphCenterX - barWidth * 0.5,
                    y: (rect.height - barHeight) * 0.5,
                    width: barWidth,
                    height: barHeight
                )
                let path = NSBezierPath(
                    roundedRect: barRect,
                    xRadius: barWidth * 0.5,
                    yRadius: barWidth * 0.5
                )
                path.fill()

            case .dot:
                let diameter: CGFloat = 4.0
                let dotRect = NSRect(
                    x: glyphCenterX - diameter * 0.5,
                    y: (rect.height - diameter) * 0.5,
                    width: diameter,
                    height: diameter
                )
                NSBezierPath(ovalIn: dotRect).fill()

            case .slash:
                let slashHeight: CGFloat = 12.0
                let slashDX: CGFloat = min(4.5, max(2.5, coreWidth * 0.52))
                let midY = rect.height * 0.5
                let path = NSBezierPath()
                path.lineWidth = 1.25
                path.lineCapStyle = .round
                path.move(to: NSPoint(x: glyphCenterX - slashDX * 0.5, y: midY - slashHeight * 0.5))
                path.line(to: NSPoint(x: glyphCenterX + slashDX * 0.5, y: midY + slashHeight * 0.5))
                path.stroke()

            case .blankSpacer:
                break
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
