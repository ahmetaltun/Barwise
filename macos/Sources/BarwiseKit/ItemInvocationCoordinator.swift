import Foundation

/// Outcome of invoking a menu bar item (`2.2` / `B5`).
public enum ItemInvocationResult: Equatable, Sendable {
    case mirroredMenuPresented(entryCount: Int)
    case transientRevealStarted(target: VisibilityTarget)
    case hidClickedVisibleItem
    case failed(reason: String)
}

/// Orchestrates seamless item invocation (`B5`):
/// 1. **Primary (Zero-Flicker):** Reads `AXMenu` from the hidden item's `AXExtrasMenuBar`,
///    triggers `menuNeedsUpdate`, and hands mirrored entries to AppKit to pop up a native `NSMenu`
///    directly beneath the clicked tile/row, sending `AXPress` on selection.
/// 2. **Fallback (Popovers / `MenuBarExtra(.window)` / System Controls):** Auto-conceals Barwise Bar,
///    transiently reveals the target without altering its saved section, waits for a valid AX frame,
///    dispatches a real HID click, monitors open popover/menu windows via Rust `barwise-core::geometry`
///    (filtering `< 4x4 pt` / `< 0.05` opacity overlays and unwrapping symmetric shadow wrappers),
///    and automatically re-hides once the popover closes (or after a 2s no-window safety timeout).
@MainActor
public final class ItemInvocationCoordinator {
    public static let revealPollIntervalMs: Int64 = 50
    public static let revealFrameTimeoutMs: Int64 = 800
    public static let popoverPollIntervalMs: Int64 = 100
    public static let noWindowSafetyTimeoutMs: Int64 = 2_000
    public static let maxPopoverWatchDurationMs: Int64 = 120_000

    private let visibility: VisibilityCoordinator
    private let accessibility: any AccessibilityClient
    private let windowList: any WindowListProviding
    private let screens: any ScreenProviding
    private let clock: any BarwiseClock

    public private(set) var activeTransientTarget: VisibilityTarget?
    public private(set) var lastInvocationError: String?

    /// AppKit hook presenting a mirrored native `NSMenu` beneath the clicked tile or search row.
    public var onPresentMirroredMenu: ((BarwiseBarItem, [MirroredMenuEntry], BarwisePoint) -> Void)?

    private var transientTask: Task<Void, Never>?

    public init(
        visibility: VisibilityCoordinator,
        accessibility: any AccessibilityClient,
        windowList: any WindowListProviding,
        screens: any ScreenProviding,
        clock: any BarwiseClock = SystemClock()
    ) {
        self.visibility = visibility
        self.accessibility = accessibility
        self.windowList = windowList
        self.screens = screens
        self.clock = clock
    }

    /// Invokes `item` using AX Menu Mirroring first (unless `forceTransientReveal == true`),
    /// falling back automatically to transient reveal + HID click for popovers & window extras.
    @discardableResult
    public func invoke(
        item: BarwiseBarItem,
        at anchorPoint: BarwisePoint,
        forceTransientReveal: Bool = false
    ) -> ItemInvocationResult {
        lastInvocationError = nil

        // 1. Primary zero-flicker AX Menu Mirroring path
        if !forceTransientReveal,
           let bundleID = item.bundleID,
           let pid = item.pid,
           pid > 0,
           let entries = accessibility.readMirroredMenu(
               bundleID: bundleID,
               pid: pid,
               itemIndex: item.axItemIndex
           ),
           !entries.isEmpty
        {
            onPresentMirroredMenu?(item, entries, anchorPoint)
            return .mirroredMenuPresented(entryCount: entries.count)
        }

        // 2. Fallback: Transient Reveal (if hidden) + real HID click + popover close watch
        cancelActiveTransientReveal()

        // Decision 3: Auto-conceal Barwise Bar so newly opened popovers are never obscured.
        if visibility.engineState.isRevealed {
            visibility.dispatch(.conceal)
        }

        let needsTransientReveal = item.section != .visible
        if !needsTransientReveal {
            // Item is already visible on the top bar: click it directly if its AX frame is known.
            if let frame = locateVisibleFrame(for: item) {
                let center = BarwisePoint(
                    x: frame.x + frame.width * 0.5,
                    y: frame.y + frame.height * 0.5
                )
                if accessibility.sendHIDClick(at: center) {
                    return .hidClickedVisibleItem
                }
            }
            let message = "Could not locate visible menu bar frame for \(item.fullDisplayName)."
            lastInvocationError = message
            return .failed(reason: message)
        }

        activeTransientTarget = item.target
        visibility.beginTransientReveal(for: item.target)

        transientTask = Task { @MainActor [weak self] in
            await self?.runTransientRevealLifecycle(for: item)
        }

        return .transientRevealStarted(target: item.target)
    }

    /// Executes `AXPress` on a selected entry inside a mirrored `NSMenu` and auto-conceals Barwise Bar.
    @discardableResult
    public func selectMirroredMenuItem(item: BarwiseBarItem, axPath: [Int]) -> Bool {
        guard let bundleID = item.bundleID, let pid = item.pid, pid > 0 else {
            return false
        }
        let ok = accessibility.pressMirroredMenuItem(
            bundleID: bundleID,
            pid: pid,
            itemIndex: item.axItemIndex,
            axPath: axPath
        )
        // Decision 3: Auto-conceal Barwise Bar after executing a mirrored menu action.
        if visibility.engineState.isRevealed {
            visibility.dispatch(.conceal)
        }
        return ok
    }

    /// Cancels any active transient reveal and immediately restores the item to its hidden section.
    public func cancelActiveTransientReveal() {
        transientTask?.cancel()
        transientTask = nil
        if let target = activeTransientTarget {
            activeTransientTarget = nil
            visibility.endTransientReveal(for: target)
        }
    }

    // MARK: - Transient Reveal Lifecycle

    private func runTransientRevealLifecycle(for item: BarwiseBarItem) async {
        defer {
            if activeTransientTarget == item.target {
                activeTransientTarget = nil
                visibility.endTransientReveal(for: item.target)
            }
        }

        // 1. Wait up to 800ms for MenuBarAgent to draw the temporarily un-hidden item.
        var elapsedRevealMs: Int64 = 0
        var revealedFrame: BarwiseRect?
        var resolvedPID: Int32? = item.pid

        while !Task.isCancelled && elapsedRevealMs <= Self.revealFrameTimeoutMs {
            if let matched = locateVisibleItem(for: item), let frame = matched.frame {
                revealedFrame = frame
                resolvedPID = matched.pid
                break
            }
            do {
                try await clock.sleep(for: .milliseconds(Self.revealPollIntervalMs))
            } catch {
                return
            }
            elapsedRevealMs += Self.revealPollIntervalMs
        }

        guard !Task.isCancelled, let frame = revealedFrame else {
            lastInvocationError = "Timed out waiting for \(item.fullDisplayName) to appear on the menu bar."
            return
        }

        // 2. Dispatch real HID-sourced click at the revealed item's center.
        let clickPoint = BarwisePoint(
            x: frame.x + frame.width * 0.5,
            y: frame.y + frame.height * 0.5
        )
        guard accessibility.sendHIDClick(at: clickPoint) else {
            lastInvocationError = "Failed to dispatch HID click for \(item.fullDisplayName)."
            return
        }

        // 3. Watch for the app's popover / MenuBarExtra(.window) to appear and then close.
        let display = screens.displayGeometry(containing: clickPoint)
        let menuBarBottomY = display.screenBounds.y + display.menuBarHeight
        let targetPID = resolvedPID ?? 0

        var elapsedWaitMs: Int64 = 0
        var sawPopoverOpen = false

        while !Task.isCancelled && elapsedWaitMs < Self.maxPopoverWatchDurationMs {
            do {
                try await clock.sleep(for: .milliseconds(Self.popoverPollIntervalMs))
            } catch {
                return
            }
            elapsedWaitMs += Self.popoverPollIntervalMs

            let openWindows: [ClassifiedPopoverWindow]
            if targetPID > 0 {
                openWindows = visibility.core.detectOpenPopoverWindows(
                    ownerPID: targetPID,
                    windows: windowList.listWindows(),
                    menuBarBottomY: menuBarBottomY,
                    screenBounds: display.screenBounds
                )
            } else {
                openWindows = []
            }

            if !openWindows.isEmpty {
                sawPopoverOpen = true
            } else if sawPopoverOpen {
                // Popover opened and has now closed — re-hide cleanly!
                return
            } else if elapsedWaitMs >= Self.noWindowSafetyTimeoutMs {
                // Decision 3: 2s safety timeout when no popover window ever opened.
                return
            }
        }
    }

    private func locateVisibleFrame(for item: BarwiseBarItem) -> BarwiseRect? {
        locateVisibleItem(for: item)?.frame
    }

    private func locateVisibleItem(for item: BarwiseBarItem) -> AXMenuBarItemInfo? {
        let visible = accessibility.visibleExtraMenuBarItems()
        guard let bundleID = item.bundleID else { return nil }
        let byBundle = visible.filter { $0.bundleID == bundleID }
        if let exactIndex = byBundle.first(where: { $0.itemIndex == item.axItemIndex }) {
            return exactIndex
        }
        if let label = item.itemLabel,
           let byLabel = byBundle.first(where: { $0.displayLabel == label }) {
            return byLabel
        }
        return byBundle.first
    }
}
