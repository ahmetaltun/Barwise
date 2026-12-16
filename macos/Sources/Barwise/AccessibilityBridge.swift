import AppKit
import ApplicationServices
import BarwiseKit
import Foundation
import os

/// Thin macOS 27 Accessibility (`AXUIElement`) adapter (`L-003`, `L-004`, `M-017`):
/// - Checks/prompts Accessibility permission (`AXIsProcessTrustedWithOptions`).
/// - Subscribes to `kAXLayoutChangedNotification` on `MenuBarAgent`'s application element.
/// - Watches `MenuBarAgent`'s PID with `DispatchSourceProcess` to reattach after restarts.
/// - Runs multi-app `AXExtrasMenuBar` + `AXMenuBar` scans **strictly off the main thread**
///   on a coalesced background queue with a 150ms per-app messaging timeout (`M-017`) and
///   serves instant in-memory snapshots to `@MainActor` coordinators.
final class AccessibilityBridge: AccessibilityClient, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.barwise.app", category: "accessibility")
    private let lock = NSLock()
    private let scanQueue = DispatchQueue(label: "com.barwise.app.ax-scan", qos: .userInitiated)

    /// Strict per-process AX IPC timeout so slow/unresponsive processes never freeze Barwise (`M-017`).
    private static let scanMessagingTimeoutSeconds: Float = 0.15
    private static let menuMirrorTimeoutSeconds: Float = 0.50

    /// Known non-regular system processes that own menu bar extras.
    private static let knownSystemMenuBarBundles: Set<String> = [
        "com.apple.controlcenter",
        "com.apple.MenuBarAgent",
        "com.apple.Spotlight",
        "com.apple.campo",
        "com.apple.TextInputMenuAgent",
        "com.apple.systemuiserver",
        "com.apple.accessibility.AXVisualSupportAgent",
    ]

    /// High-churn non-UI system XPC helper prefixes that never own status bar items.
    private static let skippedXPCBundlePrefixes: [String] = [
        "com.apple.WebKit.",
        "com.apple.Safari.",
        "com.apple.CoreServices.",
        "com.apple.dock.extra",
        "com.apple.dock.external.extra",
        "com.apple.TextInputUI.xpc.",
    ]

    private var axObserver: AXObserver?
    private var observedMenuBarAgentPID: pid_t?
    private var processExitSource: DispatchSourceProcess?
    private var trustPollTimer: DispatchSourceTimer?
    private var onLayoutChangedCallback: (@Sendable () -> Void)?
    private var onRestartedCallback: (@Sendable () -> Void)?
    private var onTrustStateChangedCallback: (@Sendable (Bool) -> Void)?
    private var lastKnownTrustState: Bool = AXIsProcessTrusted()
    private var isObserving = false

    // macOS 27.3+ partial-scope diagnostics (`M-028`)
    private var isMenuBarAgentAttachedFlag = false
    private var hasAttemptedMenuBarAgentAttachFlag = false
    private var lastObserverErrorCode: Int32?
    private var deniedBundleIDs: Set<String> = []

    // In-memory snapshot cache (read instantaneously on @MainActor in < 0.05ms)
    private var cachedAllExtraItems: [AXMenuBarItemInfo] = []
    private var cachedFrontmostMenuFrames: [BarwiseRect] = []
    private var priorityBundleIDs: Set<String> = []
    private var isScanInFlight = false
    private var pendingScanRequested = false
    private var hasCompletedInitialScan = false
    private var layoutGenerationCounter: UInt64 = 0
    private var onSnapshotUpdatedCallback: (@Sendable () -> Void)?

    /// Registers a callback invoked on the main queue whenever a background AX scan finishes.
    func setOnSnapshotUpdated(_ callback: (@Sendable () -> Void)?) {
        lock.lock()
        onSnapshotUpdatedCallback = callback
        lock.unlock()
    }

    /// Registers a callback invoked on the main queue whenever Accessibility trust transitions.
    func setOnTrustStateChanged(_ callback: (@Sendable (Bool) -> Void)?) {
        lock.lock()
        onTrustStateChangedCallback = callback
        lock.unlock()
    }

    /// Indicates whether `AXLayoutChanged` is currently attached to a live `MenuBarAgent` PID.
    var isAttachedToMenuBarAgent: Bool {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { axObserver != nil && observedMenuBarAgentPID != nil }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { axObserver != nil && observedMenuBarAgentPID != nil }
        }
    }

    /// Re-verifies Accessibility trust and MenuBarAgent attachment (called on wake/unlock and live health checks).
    func recheckTrustAndAttachIfNeeded() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let trusted = AXIsProcessTrusted()
            self.notifyTrustChangeIfNeeded(trusted)

            self.lock.lock()
            let active = self.isObserving
            self.lock.unlock()

            if trusted {
                self.cancelTrustPollOnMain()
                if active {
                    let currentPID = self.findMenuBarAgentPID()
                    if self.axObserver == nil || (currentPID != nil && currentPID != self.observedMenuBarAgentPID) {
                        self.attachToMenuBarAgentOnMain()
                    }
                }
                self.scheduleBackgroundSnapshotRefresh()
            } else {
                if self.axObserver != nil {
                    self.logger.warning("Accessibility trust revoked; detaching MenuBarAgent AX observer")
                    self.detachOnMain()
                }
                if active {
                    self.scheduleTrustPollOnMain()
                }
            }
        }
    }

    private func notifyTrustChangeIfNeeded(_ trusted: Bool) {
        lock.lock()
        let changed = (trusted != lastKnownTrustState)
        lastKnownTrustState = trusted
        let callback = onTrustStateChangedCallback
        lock.unlock()
        if changed, let callback {
            DispatchQueue.main.async {
                callback(trusted)
            }
        }
    }

    /// Updates the set of tracked/helper bundle IDs (from `trackedApplications`) so background
    /// AX scans include LoginItem helpers even when their `activationPolicy == .prohibited`.
    func updatePriorityBundleIDs(_ bundleIDs: Set<String>) {
        lock.lock()
        priorityBundleIDs = bundleIDs
        lock.unlock()
    }

    /// Schedules a coalesced background AX snapshot refresh (never blocks `@MainActor`).
    func scheduleBackgroundSnapshotRefresh() {
        lock.lock()
        if isScanInFlight {
            pendingScanRequested = true
            lock.unlock()
            return
        }
        isScanInFlight = true
        pendingScanRequested = false
        let priorities = priorityBundleIDs
        lock.unlock()

        scanQueue.async { [weak self] in
            self?.performBackgroundScan(priorityBundles: priorities)
        }
    }

    /// Runs a fast, high-priority off-main AX scan targeting known menu bar bundles (so it is
    /// never queued behind a slower full-process background scan on `scanQueue`) and invokes
    /// `completion` on `@MainActor` once cached items are updated.
    func runOneShotSnapshotScan(
        targetBundleIDs: Set<String> = [],
        completion: @escaping @MainActor () -> Void
    ) {
        lock.lock()
        let priorities = priorityBundleIDs.union(targetBundleIDs)
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                Task { @MainActor in completion() }
                return
            }
            let (allItems, appMenuFrames) = self.scanExtraMenuBarItemsOffMain(
                priorityBundles: priorities,
                targetedBundlesOnly: !priorities.isEmpty
            )
            self.lock.lock()
            self.hasCompletedInitialScan = true
            self.cachedAllExtraItems = allItems
            self.cachedFrontmostMenuFrames = appMenuFrames
            self.lock.unlock()
            Task { @MainActor in
                completion()
            }
        }
    }

    private func performBackgroundScan(priorityBundles: Set<String>) {
        let (allItems, appMenuFrames) = scanExtraMenuBarItemsOffMain(priorityBundles: priorityBundles)

        lock.lock()
        let didChange = !hasCompletedInitialScan
            || allItems != cachedAllExtraItems
            || appMenuFrames != cachedFrontmostMenuFrames
        hasCompletedInitialScan = true
        cachedAllExtraItems = allItems
        cachedFrontmostMenuFrames = appMenuFrames
        let shouldRescan = pendingScanRequested
        if shouldRescan {
            pendingScanRequested = false
        } else {
            isScanInFlight = false
        }
        let nextPriorities = priorityBundleIDs
        let updatedCallback = didChange ? onSnapshotUpdatedCallback : nil
        lock.unlock()

        if let updatedCallback {
            DispatchQueue.main.async {
                updatedCallback()
            }
        }

        if shouldRescan {
            scanQueue.async { [weak self] in
                self?.performBackgroundScan(priorityBundles: nextPriorities)
            }
        }
    }

    /// Read-only snapshot of live Accessibility trust, observer attachment, and per-target denials (`M-028`).
    /// Strictly side-effect-free (`M-025`).
    func accessibilityDiagnostics() -> AccessibilityRuntimeDiagnostics {
        let trusted = AXIsProcessTrusted()
        lock.lock()
        let attached = isMenuBarAgentAttachedFlag
        let attempted = hasAttemptedMenuBarAgentAttachFlag
        let lastErr = lastObserverErrorCode
        let denied = Array(deniedBundleIDs)
        lock.unlock()
        return AccessibilityRuntimeDiagnostics(
            isGloballyTrusted: trusted,
            isMenuBarAgentAttached: attached,
            hasAttemptedMenuBarAgentAttach: attempted,
            lastObserverErrorCode: lastErr,
            deniedBundleIDs: trusted ? denied : []
        )
    }

    /// Swift 6 strict-concurrency-safe string value of `kAXTrustedCheckOptionPrompt`
    /// (Apple's C header imports `kAXTrustedCheckOptionPrompt` as a mutable global `var`).
    private static let trustedCheckOptionPromptKey = "AXTrustedCheckOptionPrompt"

    func isTrusted(prompt: Bool) -> Bool {
        let trusted: Bool
        if prompt {
            let options = [Self.trustedCheckOptionPromptKey: true] as CFDictionary
            trusted = AXIsProcessTrustedWithOptions(options)
        } else {
            trusted = AXIsProcessTrusted()
        }

        lock.lock()
        let wasTrusted = lastKnownTrustState
        let changed = (trusted != wasTrusted)
        lastKnownTrustState = trusted
        if !trusted {
            deniedBundleIDs.removeAll()
        }
        let trustCallback = changed ? onTrustStateChangedCallback : nil
        lock.unlock()

        if let trustCallback {
            DispatchQueue.main.async {
                trustCallback(trusted)
            }
        }

        // Only trigger an AX scan / observer reattach when trust actually transitions from
        // untrusted -> trusted (or on an explicit prompt). Steady-state isTrusted(prompt: false)
        // queries must remain strictly read-only so UI health checks never create AX scan loops.
        if trusted && (!wasTrusted || prompt) {
            scheduleBackgroundSnapshotRefresh()
            DispatchQueue.main.async { [weak self] in
                self?.attachIfObservingAndDetachedOnMain()
            }
        }
        return trusted
    }

    /// Instantaneous (< 0.05ms) read from the background-maintained AX snapshot cache.
    func visibleExtraMenuBarItems() -> [AXMenuBarItemInfo] {
        allExtraMenuBarItems().filter(\.isVisibleOnBar)
    }

    /// Instantaneous (< 0.05ms) read from the background-maintained AX snapshot cache.
    func allExtraMenuBarItems() -> [AXMenuBarItemInfo] {
        lock.lock()
        let snapshot = cachedAllExtraItems
        lock.unlock()
        return snapshot
    }

    /// Monotonically incremented whenever `MenuBarAgent` emits `AXLayoutChanged`.
    func menuBarLayoutGeneration() -> UInt64 {
        lock.lock()
        let gen = layoutGenerationCounter
        lock.unlock()
        return gen
    }

    func scheduleSnapshotRefresh() {
        scheduleBackgroundSnapshotRefresh()
    }

    /// Authoritative macOS 27 live drawn menu bar items read directly from `com.apple.MenuBarAgent`'s
    /// own `AXWindows` accessibility tree (< 3ms).
    ///
    /// Unlike per-app `AXExtrasMenuBar` queries—which return stale pre-reflow frames on macOS 27 when
    /// items hide or move into system overflow—`MenuBarAgent`'s `AXWindows` tree contains ONLY items
    /// currently drawn on screen, with each item's exact live container & inner button frame and its
    /// owning app's PID/bundle ID. Items overlapping the system overflow indicator or another item's
    /// frame are automatically excluded so screenshot crops can never grab the wrong app's pixels.
    func liveMenuBarAgentDrawnItems() -> [AXMenuBarItemInfo] {
        guard AXIsProcessTrusted(),
              let agentApp = NSWorkspace.shared.runningApplications.first(where: {
                  !$0.isTerminated && $0.bundleIdentifier == "com.apple.MenuBarAgent"
              })
        else {
            return []
        }

        let axAgent = AXUIElementCreateApplication(agentApp.processIdentifier)
        AXUIElementSetMessagingTimeout(axAgent, Self.scanMessagingTimeoutSeconds)

        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axAgent, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement],
              !windows.isEmpty
        else {
            return []
        }

        struct RawDrawnItem {
            let bundleID: String
            let pid: pid_t
            let title: String?
            let description: String?
            let help: String?
            let identifier: String?
            let liveText: String?
            let containerFrame: BarwiseRect
            let leafFrame: BarwiseRect
        }

        var acceptedAcrossDisplays: [RawDrawnItem] = []

        for window in windows {
            AXUIElementSetMessagingTimeout(window, Self.scanMessagingTimeoutSeconds)
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let groups = childrenRef as? [AXUIElement]
            else {
                continue
            }

            var overflowFrames: [BarwiseRect] = []
            var displayCandidates: [RawDrawnItem] = []

            for group in groups {
                AXUIElementSetMessagingTimeout(group, Self.scanMessagingTimeoutSeconds)
                guard let containerFrame = readAXFrame(of: group),
                      containerFrame.width >= 4.0,
                      containerFrame.height >= 12.0,
                      containerFrame.height <= 64.0
                else {
                    continue
                }

                let leaf = unwrapMenuBarAgentHostedLeaf(from: group) ?? group
                AXUIElementSetMessagingTimeout(leaf, Self.scanMessagingTimeoutSeconds)

                let identifier = readAXString(leaf, attribute: kAXIdentifierAttribute as CFString)
                    ?? readAXString(group, attribute: kAXIdentifierAttribute as CFString)
                let desc = readAXString(leaf, attribute: kAXDescriptionAttribute as CFString)
                    ?? readAXString(group, attribute: kAXDescriptionAttribute as CFString)

                // Detect & exclude macOS 27's native overflow chevron (`menu-bar-overflow-indicator`).
                let lowerID = (identifier ?? "").lowercased()
                let lowerDesc = (desc ?? "").lowercased()
                if lowerID.contains("overflow") || lowerDesc.contains("overflow") {
                    overflowFrames.append(containerFrame)
                    continue
                }

                var pid: pid_t = 0
                guard AXUIElementGetPid(leaf, &pid) == .success, pid > 0,
                      let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                      bundleID != "com.barwise.app"
                else {
                    continue
                }

                let rawLeafFrame = readAXFrame(of: leaf) ?? containerFrame
                guard rawLeafFrame.width >= 8.0,
                      rawLeafFrame.width <= 260.0,
                      rawLeafFrame.height >= 8.0,
                      rawLeafFrame.height <= 44.0,
                      rawLeafFrame.y >= -2.0,
                      rawLeafFrame.y <= 64.0
                else {
                    continue
                }

                let title = readAXString(leaf, attribute: kAXTitleAttribute as CFString)
                    ?? readAXString(leaf, attribute: kAXValueAttribute as CFString)
                let help = readAXString(leaf, attribute: kAXHelpAttribute as CFString)
                let liveText = extractCompactLiveText(element: leaf, title: title, help: help)

                displayCandidates.append(
                    RawDrawnItem(
                        bundleID: bundleID,
                        pid: pid,
                        title: title,
                        description: desc ?? help,
                        help: help,
                        identifier: identifier,
                        liveText: liveText,
                        containerFrame: containerFrame,
                        leafFrame: rawLeafFrame
                    )
                )
            }

            // Exclude items overlapping the overflow indicator (> 2pt) or overlapping another item (> 4pt).
            let nonOverflow = displayCandidates.filter { cand in
                !overflowFrames.contains { ov in
                    horizontalOverlap(cand.containerFrame, ov) > 2.0
                        || horizontalOverlap(cand.leafFrame, ov) > 2.0
                }
            }

            for (idx, cand) in nonOverflow.enumerated() {
                var overlapsSibling = false
                for (otherIdx, other) in nonOverflow.enumerated() where otherIdx != idx {
                    if horizontalOverlap(cand.leafFrame, other.leafFrame) > 4.0 {
                        overlapsSibling = true
                        break
                    }
                }
                if !overlapsSibling {
                    acceptedAcrossDisplays.append(cand)
                }
            }
        }

        // Assign deterministic left-to-right per-bundle indices (matching TrailingItemPreferredPositions
        // sorted by descending position) so multi-item apps like Stats align cleanly.
        var groupedByBundle: [String: [RawDrawnItem]] = [:]
        for item in acceptedAcrossDisplays {
            groupedByBundle[item.bundleID, default: []].append(item)
        }

        var results: [AXMenuBarItemInfo] = []
        for (bundleID, items) in groupedByBundle {
            let sorted = items.sorted { $0.leafFrame.x < $1.leafFrame.x }
            for (index, item) in sorted.enumerated() {
                results.append(
                    AXMenuBarItemInfo(
                        bundleID: bundleID,
                        pid: item.pid,
                        title: item.title,
                        itemIndex: index,
                        autosaveName: item.identifier,
                        accessibilityDescription: item.description,
                        helpText: item.help,
                        liveText: item.liveText,
                        frame: item.leafFrame,
                        isVisibleOnBar: true
                    )
                )
            }
        }
        return results
    }

    /// Walks down from a `MenuBarAgent` `AXGroup` container (skipping `AXHostingView` wrappers)
    /// to locate the hosted `AXButton` or `AXMenuBarItem` owned by the target application.
    private func unwrapMenuBarAgentHostedLeaf(from container: AXUIElement) -> AXUIElement? {
        var current = container
        for _ in 0..<3 {
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement],
                  let first = children.first
            else {
                return nil
            }
            AXUIElementSetMessagingTimeout(first, Self.scanMessagingTimeoutSeconds)
            let role = readAXString(first, attribute: kAXRoleAttribute as CFString) ?? ""
            if role == (kAXButtonRole as String) || role == (kAXMenuBarItemRole as String) {
                return first
            }
            current = first
        }
        return nil
    }

    private func horizontalOverlap(_ a: BarwiseRect, _ b: BarwiseRect) -> Double {
        let minMaxX = min(a.x + a.width, b.x + b.width)
        let maxMinX = max(a.x, b.x)
        return max(0.0, minMaxX - maxMinX)
    }

    /// Fast, targeted live `AXExtrasMenuBar` query for ONLY the specified bundle IDs / PID
    /// (never reads the stale pre-hide background snapshot cache, and avoids scanning unrelated apps).
    func liveExtraMenuBarItems(forBundleIDs bundleIDs: [String], preferredPID: Int32?) -> [AXMenuBarItemInfo] {
        guard AXIsProcessTrusted() else { return [] }

        var targets: [(bundleID: String, pid: pid_t)] = []
        var seenPIDs = Set<pid_t>()

        if let preferredPID, preferredPID > 0,
           let running = NSRunningApplication(processIdentifier: preferredPID),
           !running.isTerminated
        {
            let resolvedBundle = running.bundleIdentifier ?? bundleIDs.first ?? ""
            if seenPIDs.insert(preferredPID).inserted {
                targets.append((resolvedBundle, preferredPID))
            }
        }

        for bundleID in bundleIDs where !bundleID.isEmpty {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            for app in apps where !app.isTerminated {
                if seenPIDs.insert(app.processIdentifier).inserted {
                    targets.append((bundleID, app.processIdentifier))
                }
            }
        }

        var results: [AXMenuBarItemInfo] = []
        for target in targets {
            let children = extraMenuBarChildren(
                forPID: target.pid,
                bundleID: target.bundleID,
                timeoutSeconds: Self.scanMessagingTimeoutSeconds
            )
            for (index, child) in children.enumerated() {
                AXUIElementSetMessagingTimeout(child, Self.scanMessagingTimeoutSeconds)
                let frame = readAXFrame(of: child)
                let isVisible: Bool
                if let frame {
                    isVisible = frame.width > 0
                        && frame.height > 0
                        && frame.x > 20.0
                        && frame.y >= -2.0
                        && frame.y <= 60.0
                } else {
                    isVisible = false
                }
                let title = readAXString(child, attribute: kAXTitleAttribute as CFString)
                    ?? readAXString(child, attribute: kAXValueAttribute as CFString)
                let desc = readAXString(child, attribute: kAXDescriptionAttribute as CFString)
                let help = readAXString(child, attribute: kAXHelpAttribute as CFString)
                let identifier = readAXString(child, attribute: kAXIdentifierAttribute as CFString)
                let liveText = extractCompactLiveText(
                    element: child,
                    title: title,
                    help: help
                )

                results.append(
                    AXMenuBarItemInfo(
                        bundleID: target.bundleID,
                        pid: target.pid,
                        title: title,
                        itemIndex: index,
                        autosaveName: identifier,
                        accessibilityDescription: desc ?? help,
                        helpText: help,
                        liveText: liveText,
                        frame: isVisible ? frame : nil,
                        isVisibleOnBar: isVisible
                    )
                )
            }
        }
        return results
    }

    func isMenuBarItemSelected(bundleID: String, pid: Int32, itemIndex: Int) -> Bool {
        guard AXIsProcessTrusted(),
              let resolvedPID = resolveLivePID(bundleID: bundleID, preferredPID: pid),
              let itemElement = extraMenuBarItemElement(
                  pid: resolvedPID,
                  bundleID: bundleID,
                  itemIndex: itemIndex,
                  timeoutSeconds: Self.scanMessagingTimeoutSeconds
              )
        else {
            return false
        }
        AXUIElementSetMessagingTimeout(itemElement, Self.scanMessagingTimeoutSeconds)
        if readAXBool(itemElement, attribute: kAXSelectedAttribute as CFString) == true {
            return true
        }
        var shownMenuRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(itemElement, "AXShownMenuUIElement" as CFString, &shownMenuRef)
        return err == .success && shownMenuRef != nil
    }

    /// Live `AXUIElementCopyElementAtPosition` hit-test at top-left screen coordinates (`2.4`),
    /// resolving third-party apps, Spotlight, Text Input, and Control Center system items.
    func extraMenuBarItem(at point: BarwisePoint) -> AXMenuBarItemInfo? {
        guard AXIsProcessTrusted() else { return nil }

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, Self.scanMessagingTimeoutSeconds)

        var elementRef: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(
            systemWide,
            Float(point.x),
            Float(point.y),
            &elementRef
        )
        guard err == .success, var element = elementRef else {
            return nil
        }

        // Walk up at most 3 levels to reach the enclosing AXMenuBarItem if we hit a child glyph/label.
        for _ in 0..<3 {
            let role = readAXString(element, attribute: kAXRoleAttribute as CFString) ?? ""
            if role == (kAXMenuBarItemRole as String) {
                break
            }
            var parentRef: CFTypeRef?
            let pErr = AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parentRef)
            guard pErr == .success, let parentRef, CFGetTypeID(parentRef) == AXUIElementGetTypeID() else {
                break
            }
            element = unsafeDowncast(parentRef, to: AXUIElement.self)
        }

        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else {
            return nil
        }
        let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        let title = readAXString(element, attribute: kAXTitleAttribute as CFString)
            ?? readAXString(element, attribute: kAXValueAttribute as CFString)
        let desc = readAXString(element, attribute: kAXDescriptionAttribute as CFString)
            ?? readAXString(element, attribute: kAXHelpAttribute as CFString)
        let identifier = readAXString(element, attribute: kAXIdentifierAttribute as CFString)
        let frame = readAXFrame(of: element)

        return AXMenuBarItemInfo(
            bundleID: bundleID,
            pid: pid,
            title: title,
            itemIndex: 0,
            autosaveName: identifier,
            accessibilityDescription: desc,
            frame: frame,
            isVisibleOnBar: true
        )
    }

    /// Fast (< 1ms) live AX hit-test at `point` to determine whether a deliberate menu bar click
    /// landed on genuinely empty menu bar space vs. an app menu or status item.
    /// Returns `nil` if AX is untrusted or unable to answer, so callers fall back to cached geometry.
    func liveEmptySpaceCheck(at point: BarwisePoint) -> EmptySpaceHitResult? {
        guard AXIsProcessTrusted() else { return nil }

        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.10)

        var elementRef: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(
            systemWide,
            Float(point.x),
            Float(point.y),
            &elementRef
        )
        guard err == .success, let element = elementRef else {
            return nil
        }

        AXUIElementSetMessagingTimeout(element, 0.10)
        let role = readAXString(element, attribute: kAXRoleAttribute as CFString) ?? ""
        let subrole = readAXString(element, attribute: kAXSubroleAttribute as CFString) ?? ""

        // Clicking directly on the full-width `AXMenuBar` container itself (not an item child)
        // confirms empty space on macOS 27.
        if role == (kAXMenuBarRole as String) {
            return .emptySpace
        }

        var pid: pid_t = 0
        let hasPID = (AXUIElementGetPid(element, &pid) == .success && pid > 0)
        let menuBarOwnerPID = NSWorkspace.shared.menuBarOwningApplication?.processIdentifier
            ?? NSWorkspace.shared.frontmostApplication?.processIdentifier

        if subrole == "AXMenuExtra"
            || subrole == "AXHostingView"
            || subrole == "AXHostedViewSceneWindow"
        {
            return .overStatusItem
        }

        if role == (kAXMenuBarItemRole as String) {
            if hasPID, let ownerPID = menuBarOwnerPID, pid == ownerPID {
                // Distinguish frontmost app's own left-side app menus from any status extra it also owns.
                if let frame = readAXFrame(of: element), frame.x < 720.0 {
                    return .overAppMenu
                }
            }
            return .overStatusItem
        }

        if role == (kAXButtonRole as String) {
            return .overStatusItem
        }

        return nil
    }

    /// Instantaneous (< 0.05ms) read from the background-maintained AX snapshot cache.
    func frontmostAppMenuFrames() -> [BarwiseRect] {
        lock.lock()
        let frames = cachedFrontmostMenuFrames
        lock.unlock()
        return frames
    }

    func readMirroredMenu(bundleID: String, pid: Int32, itemIndex: Int) -> [MirroredMenuEntry]? {
        guard AXIsProcessTrusted() else {
            logger.info("readMirroredMenu(\(bundleID, privacy: .public)): skipped (AX not trusted)")
            return nil
        }
        guard let resolvedPID = resolveLivePID(bundleID: bundleID, preferredPID: pid) else {
            logger.info("readMirroredMenu(\(bundleID, privacy: .public)): no live PID (passed=\(pid, privacy: .public))")
            return nil
        }
        guard let itemElement = extraMenuBarItemElement(
            pid: resolvedPID,
            bundleID: bundleID,
            itemIndex: itemIndex,
            timeoutSeconds: Self.menuMirrorTimeoutSeconds
        ) else {
            logger.info("readMirroredMenu(\(bundleID, privacy: .public), pid=\(resolvedPID, privacy: .public), idx=\(itemIndex, privacy: .public)): AXExtrasMenuBar item not found")
            return nil
        }

        AXUIElementSetMessagingTimeout(itemElement, Self.menuMirrorTimeoutSeconds)
        guard let menuElement = locateAXMenu(forStatusItem: itemElement) else {
            let childRoles = describeChildRoles(of: itemElement)
            let actions = describeActionNames(of: itemElement)
            logger.info(
                "readMirroredMenu(\(bundleID, privacy: .public), pid=\(resolvedPID, privacy: .public), idx=\(itemIndex, privacy: .public)): no AXMenu child found (children=\(childRoles, privacy: .public), actions=\(actions, privacy: .public))"
            )
            return nil
        }

        AXUIElementSetMessagingTimeout(menuElement, Self.menuMirrorTimeoutSeconds)
        let entries = readAXMenuEntries(menuElement: menuElement, pathPrefix: [], depth: 0)
        if entries.isEmpty {
            logger.info(
                "readMirroredMenu(\(bundleID, privacy: .public), pid=\(resolvedPID, privacy: .public), idx=\(itemIndex, privacy: .public)): AXMenu had 0 entries"
            )
            return nil
        }
        return entries
    }

    func pressMirroredMenuItem(bundleID: String, pid: Int32, itemIndex: Int, axPath: [Int]) -> Bool {
        guard AXIsProcessTrusted(),
              !axPath.isEmpty,
              let resolvedPID = resolveLivePID(bundleID: bundleID, preferredPID: pid)
        else {
            return false
        }
        guard let itemElement = extraMenuBarItemElement(
            pid: resolvedPID,
            bundleID: bundleID,
            itemIndex: itemIndex,
            timeoutSeconds: Self.menuMirrorTimeoutSeconds
        ),
              let rootMenu = locateAXMenu(forStatusItem: itemElement)
        else {
            return false
        }

        var currentMenu = rootMenu
        for (stepIdx, childIndex) in axPath.enumerated() {
            AXUIElementSetMessagingTimeout(currentMenu, Self.menuMirrorTimeoutSeconds)
            var childrenRef: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(currentMenu, kAXChildrenAttribute as CFString, &childrenRef)
            guard err == .success,
                  let children = childrenRef as? [AXUIElement],
                  children.indices.contains(childIndex)
            else {
                return false
            }
            let targetItem = children[childIndex]
            AXUIElementSetMessagingTimeout(targetItem, Self.menuMirrorTimeoutSeconds)
            if stepIdx == axPath.count - 1 {
                let pressErr = AXUIElementPerformAction(targetItem, kAXPressAction as CFString)
                return pressErr == .success
            }
            guard let submenu = locateSubmenu(ofMenuItem: targetItem) else {
                return false
            }
            currentMenu = submenu
        }
        return false
    }

    func sendHIDClick(at point: BarwisePoint) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            return false
        }
        let cgPoint = CGPoint(x: point.x, y: point.y)
        guard let down = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseDown,
            mouseCursorPosition: cgPoint,
            mouseButton: .left
        ),
              let up = CGEvent(
                mouseEventSource: source,
                mouseType: .leftMouseUp,
                mouseCursorPosition: cgPoint,
                mouseButton: .left
              )
        else {
            return false
        }
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        down.setIntegerValueField(.eventSourceUserData, value: BarwiseSyntheticEventTag.userData)
        up.setIntegerValueField(.eventSourceUserData, value: BarwiseSyntheticEventTag.userData)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    func startObservingMenuBarLayout(
        onLayoutChanged: @escaping @Sendable () -> Void,
        onMenuBarAgentRestarted: @escaping @Sendable () -> Void
    ) {
        lock.lock()
        onLayoutChangedCallback = onLayoutChanged
        onRestartedCallback = onMenuBarAgentRestarted
        isObserving = true
        lock.unlock()

        scheduleBackgroundSnapshotRefresh()

        DispatchQueue.main.async { [weak self] in
            self?.attachToMenuBarAgentOnMain()
        }
    }

    func stopObservingMenuBarLayout() {
        lock.lock()
        isObserving = false
        onLayoutChangedCallback = nil
        onRestartedCallback = nil
        onSnapshotUpdatedCallback = nil
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.detachOnMain()
        }
    }

    // MARK: - Background AX Scan (Off-Main, Bounded Timeout, Smart Process Filter)

    private func scanExtraMenuBarItemsOffMain(
        priorityBundles: Set<String>,
        targetedBundlesOnly: Bool = false
    ) -> ([AXMenuBarItemInfo], [BarwiseRect]) {
        guard AXIsProcessTrusted() else {
            return ([], [])
        }

        let candidates: [(bundleID: String, pid: pid_t)] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, let bundleID = app.bundleIdentifier else {
                return nil
            }
            // Skip Barwise itself and high-churn non-UI WebKit/XPC services.
            if bundleID == "com.barwise.app" {
                return nil
            }
            if Self.skippedXPCBundlePrefixes.contains(where: { bundleID.hasPrefix($0) }) {
                return nil
            }
            if targetedBundlesOnly {
                guard priorityBundles.contains(bundleID) || Self.knownSystemMenuBarBundles.contains(bundleID) else {
                    return nil
                }
                return (bundleID, app.processIdentifier)
            }
            // Include all regular/accessory apps, tracked apps/helpers, known system menu bar agents,
            // AND third-party `.prohibited` background helpers (non-`com.apple.*`) so menu bar LoginItem
            // agents are never missing from Layout discovery even before trackedApplications updates.
            let isCandidate =
                app.activationPolicy != .prohibited
                || priorityBundles.contains(bundleID)
                || Self.knownSystemMenuBarBundles.contains(bundleID)
                || !bundleID.hasPrefix("com.apple.")
            guard isCandidate else { return nil }
            return (bundleID, app.processIdentifier)
        }

        var results: [AXMenuBarItemInfo] = []
        for candidate in candidates {
            let children = extraMenuBarChildren(
                forPID: candidate.pid,
                bundleID: candidate.bundleID,
                timeoutSeconds: Self.scanMessagingTimeoutSeconds
            )
            guard !children.isEmpty else { continue }

            for (index, child) in children.enumerated() {
                let frame = readAXFrame(of: child)
                // On macOS 27, hidden AXExtrasMenuBar items can still report positive AXSize at
                // (0, 0) or off-screen coordinates; require an actual on-screen menu bar position
                // (x > 20 avoids the Apple menu sentinel at (0, 0), y in top menu bar band).
                let isVisible: Bool
                if let frame {
                    isVisible = frame.width > 0
                        && frame.height > 0
                        && frame.x > 20.0
                        && frame.y >= -2.0
                        && frame.y <= 60.0
                } else {
                    isVisible = false
                }
                let title = readAXString(child, attribute: kAXTitleAttribute as CFString)
                    ?? readAXString(child, attribute: kAXValueAttribute as CFString)
                let desc = readAXString(child, attribute: kAXDescriptionAttribute as CFString)
                let help = readAXString(child, attribute: kAXHelpAttribute as CFString)
                let identifier = readAXString(child, attribute: kAXIdentifierAttribute as CFString)
                let liveText = extractCompactLiveText(
                    element: child,
                    title: title,
                    help: help
                )

                results.append(
                    AXMenuBarItemInfo(
                        bundleID: candidate.bundleID,
                        pid: candidate.pid,
                        title: title,
                        itemIndex: index,
                        autosaveName: identifier,
                        accessibilityDescription: desc ?? help,
                        helpText: help,
                        liveText: liveText,
                        frame: isVisible ? frame : nil,
                        isVisibleOnBar: isVisible
                    )
                )
            }
        }

        let appMenuFrames = scanFrontmostAppMenuFramesOffMain()
        return (results, appMenuFrames)
    }

    private func scanFrontmostAppMenuFramesOffMain() -> [BarwiseRect] {
        guard let menuBarOwner = NSWorkspace.shared.menuBarOwningApplication
            ?? NSWorkspace.shared.frontmostApplication
        else {
            return []
        }
        let appElement = AXUIElementCreateApplication(menuBarOwner.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, Self.scanMessagingTimeoutSeconds)

        var menuBarRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, kAXMenuBarAttribute as CFString, &menuBarRef)
        guard err == .success, let menuBarRef, CFGetTypeID(menuBarRef) == AXUIElementGetTypeID() else {
            return []
        }
        let menuBar = unsafeDowncast(menuBarRef, to: AXUIElement.self)
        var childrenRef: CFTypeRef?
        let childErr = AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &childrenRef)
        guard childErr == .success, let children = childrenRef as? [AXUIElement] else {
            return []
        }
        return children.compactMap { child -> BarwiseRect? in
            guard let frame = readAXFrame(of: child), frame.width > 0, frame.height > 0 else {
                return nil
            }
            return frame
        }
    }

    /// Extracts a concise live status readout (e.g., `"60°C"`, `"80%"`, `"12:34"`, `"1.4 MB/s"`)
    /// from an `AXMenuBarItem`'s title, child static text, or structured `AXHelp` tooltip.
    private func extractCompactLiveText(
        element: AXUIElement,
        title: String?,
        help: String?
    ) -> String? {
        // Only treat compact text as a live status metric when it carries a numeric readout
        // (e.g., "60°C", "80%", "12 KB/s", "04:59"), ignoring generic AX button titles like "Show".
        if let rawTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTitle.isEmpty,
           rawTitle.count <= 24,
           rawTitle.rangeOfCharacter(from: .decimalDigits) != nil
        {
            return rawTitle
        }

        // Check direct AXStaticText children (used by some SwiftUI/AppKit custom status views).
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement]
        {
            var snippets: [String] = []
            for child in children.prefix(4) {
                let role = readAXString(child, attribute: kAXRoleAttribute as CFString) ?? ""
                guard role == (kAXStaticTextRole as String) else { continue }
                let text = (readAXString(child, attribute: kAXValueAttribute as CFString)
                    ?? readAXString(child, attribute: kAXTitleAttribute as CFString))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let text, !text.isEmpty {
                    snippets.append(text)
                }
            }
            if !snippets.isEmpty {
                let joined = snippets.joined(separator: " ")
                if joined.count <= 24, joined.rangeOfCharacter(from: .decimalDigits) != nil {
                    return joined
                }
            }
        }

        // Parse structured metric value from AXHelp (e.g., TG Pro: "Performance Core 1 (Highest CPU): 60°C\n...").
        if let help = help?.trimmingCharacters(in: .whitespacesAndNewlines), !help.isEmpty {
            let firstLine = help.split(whereSeparator: \.isNewline).first.map(String.init) ?? help
            if let colonRange = firstLine.range(of: ":", options: .backwards) {
                let trailing = firstLine[colonRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !trailing.isEmpty,
                   trailing.count <= 14,
                   trailing.rangeOfCharacter(from: .decimalDigits) != nil
                {
                    return trailing
                }
            }
        }
        return nil
    }

    // MARK: - AX Mirroring & Geometry Helpers

    private func recordTargetAXError(_ err: AXError, bundleID: String?) {
        guard let bundleID, !bundleID.isEmpty else { return }
        if err == .apiDisabled {
            lock.lock()
            let inserted = deniedBundleIDs.insert(bundleID).inserted
            let callback = inserted ? onTrustStateChangedCallback : nil
            let trusted = lastKnownTrustState
            lock.unlock()
            if inserted {
                logger.warning("AX permission denied (.apiDisabled) for bundle \(bundleID, privacy: .public)")
                if let callback {
                    DispatchQueue.main.async {
                        callback(trusted)
                    }
                }
            }
        } else if err == .success {
            lock.lock()
            let removed = deniedBundleIDs.remove(bundleID) != nil
            let callback = removed ? onTrustStateChangedCallback : nil
            let trusted = lastKnownTrustState
            lock.unlock()
            if removed, let callback {
                DispatchQueue.main.async {
                    callback(trusted)
                }
            }
        }
    }

    private func resolveLivePID(bundleID: String, preferredPID: Int32) -> pid_t? {
        if preferredPID > 0,
           let running = NSRunningApplication(processIdentifier: preferredPID),
           !running.isTerminated
        {
            return preferredPID
        }
        guard !bundleID.isEmpty else { return nil }
        return NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID)
            .first(where: { !$0.isTerminated })?
            .processIdentifier
    }

    private func extraMenuBarChildren(
        forPID pid: pid_t,
        bundleID: String? = nil,
        timeoutSeconds: Float
    ) -> [AXUIElement] {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, timeoutSeconds)

        var extrasRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, "AXExtrasMenuBar" as CFString, &extrasRef)
        guard err == .success, let extrasRef, CFGetTypeID(extrasRef) == AXUIElementGetTypeID() else {
            recordTargetAXError(err, bundleID: bundleID)
            return []
        }
        let extrasBar = unsafeDowncast(extrasRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(extrasBar, timeoutSeconds)
        var childrenRef: CFTypeRef?
        let childErr = AXUIElementCopyAttributeValue(extrasBar, kAXChildrenAttribute as CFString, &childrenRef)
        guard childErr == .success, let children = childrenRef as? [AXUIElement] else {
            recordTargetAXError(childErr, bundleID: bundleID)
            return []
        }
        recordTargetAXError(.success, bundleID: bundleID)
        return children
    }

    private func extraMenuBarItemElement(
        pid: pid_t,
        bundleID: String? = nil,
        itemIndex: Int,
        timeoutSeconds: Float
    ) -> AXUIElement? {
        let children = extraMenuBarChildren(
            forPID: pid,
            bundleID: bundleID,
            timeoutSeconds: timeoutSeconds
        )
        guard children.indices.contains(itemIndex) else { return nil }
        return children[itemIndex]
    }

    private func locateAXMenu(forStatusItem item: AXUIElement) -> AXUIElement? {
        // 1. Standard AXChildren -> AXMenu
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement]
        {
            for child in children {
                if readAXString(child, attribute: kAXRoleAttribute as CFString) == (kAXMenuRole as String) {
                    return child
                }
            }
        }
        // 2. Fallback: AXShownMenuUIElement
        var shownRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(item, "AXShownMenuUIElement" as CFString, &shownRef) == .success,
           let shownRef,
           CFGetTypeID(shownRef) == AXUIElementGetTypeID()
        {
            return unsafeDowncast(shownRef, to: AXUIElement.self)
        }
        // 3. Fallback: AXChildrenInNavigationOrder -> AXMenu
        var navRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(item, "AXChildrenInNavigationOrder" as CFString, &navRef) == .success,
           let navChildren = navRef as? [AXUIElement]
        {
            for child in navChildren {
                if readAXString(child, attribute: kAXRoleAttribute as CFString) == (kAXMenuRole as String) {
                    return child
                }
            }
        }
        return nil
    }

    private func describeChildRoles(of element: AXUIElement) -> String {
        var childrenRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef)
        guard err == .success else {
            return "AXError(\(err.rawValue))"
        }
        guard let children = childrenRef as? [AXUIElement] else {
            return "[]"
        }
        let roles = children.map { readAXString($0, attribute: kAXRoleAttribute as CFString) ?? "?" }
        return "[\(roles.joined(separator: ","))]"
    }

    private func describeActionNames(of element: AXUIElement) -> String {
        var namesRef: CFArray?
        let err = AXUIElementCopyActionNames(element, &namesRef)
        guard err == .success, let names = namesRef as? [String] else {
            return "AXError(\(err.rawValue))"
        }
        return "[\(names.joined(separator: ","))]"
    }

    private func locateSubmenu(ofMenuItem item: AXUIElement) -> AXUIElement? {
        var childrenRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &childrenRef)
        guard err == .success, let children = childrenRef as? [AXUIElement] else { return nil }
        return children.first {
            readAXString($0, attribute: kAXRoleAttribute as CFString) == (kAXMenuRole as String)
        }
    }

    private func readAXMenuEntries(
        menuElement: AXUIElement,
        pathPrefix: [Int],
        depth: Int
    ) -> [MirroredMenuEntry] {
        guard depth < 4 else { return [] }
        AXUIElementSetMessagingTimeout(menuElement, Self.menuMirrorTimeoutSeconds)
        var childrenRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(menuElement, kAXChildrenAttribute as CFString, &childrenRef)
        guard err == .success, let children = childrenRef as? [AXUIElement] else {
            return []
        }

        var entries: [MirroredMenuEntry] = []
        for (idx, child) in children.enumerated() {
            let role = readAXString(child, attribute: kAXRoleAttribute as CFString) ?? ""
            let rawTitle = readAXString(child, attribute: kAXTitleAttribute as CFString) ?? ""
            let title: String
            if !rawTitle.isEmpty {
                title = rawTitle
            } else {
                title = readAXString(child, attribute: kAXDescriptionAttribute as CFString)
                    ?? readAXString(child, attribute: kAXValueAttribute as CFString)
                    ?? ""
            }
            let markChar = readAXString(child, attribute: kAXMenuItemMarkCharAttribute as CFString)
            let isEnabled = readAXBool(child, attribute: kAXEnabledAttribute as CFString) ?? true
            let path = pathPrefix + [idx]

            let isSeparator = role == "AXSeparator" || (title.isEmpty && !isEnabled)
            if isSeparator {
                entries.append(
                    MirroredMenuEntry(
                        title: "",
                        isEnabled: false,
                        isSeparator: true,
                        axPath: path
                    )
                )
                continue
            }

            let cmdChar = readAXString(child, attribute: kAXMenuItemCmdCharAttribute as CFString)
            let cmdModifiers = readAXMenuModifierMask(of: child, hasCmdChar: !(cmdChar ?? "").isEmpty)

            var subEntries: [MirroredMenuEntry] = []
            if let submenu = locateSubmenu(ofMenuItem: child) {
                subEntries = readAXMenuEntries(menuElement: submenu, pathPrefix: path, depth: depth + 1)
            }

            entries.append(
                MirroredMenuEntry(
                    title: title,
                    isEnabled: isEnabled,
                    isSeparator: false,
                    markChar: markChar,
                    keyEquivalent: cmdChar?.lowercased(),
                    keyEquivalentModifierMask: cmdModifiers,
                    children: subEntries,
                    axPath: path
                )
            )
        }
        return entries
    }

    private func readAXMenuModifierMask(of element: AXUIElement, hasCmdChar: Bool) -> UInt? {
        guard hasCmdChar else { return nil }
        var ref: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXMenuItemCmdModifiersAttribute as CFString, &ref)
        guard err == .success, let rawNum = ref as? NSNumber else {
            return NSEvent.ModifierFlags.command.rawValue
        }
        let bits = rawNum.intValue
        // AXMenuItemCmdModifiers bitmask: 0 = Command, 1 = Shift, 2 = Option, 4 = Control, 8 = No Command
        var flags: NSEvent.ModifierFlags = []
        if (bits & 8) == 0 {
            flags.insert(.command)
        }
        if (bits & 1) != 0 {
            flags.insert(.shift)
        }
        if (bits & 2) != 0 {
            flags.insert(.option)
        }
        if (bits & 4) != 0 {
            flags.insert(.control)
        }
        return flags.rawValue
    }

    private func readAXFrame(of element: AXUIElement) -> BarwiseRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        let posErr = AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef)
        let sizeErr = AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef)
        guard posErr == .success, sizeErr == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID()
        else {
            return nil
        }

        var point = CGPoint.zero
        var size = CGSize.zero
        let posVal = unsafeDowncast(posRef, to: AXValue.self)
        let sizeVal = unsafeDowncast(sizeRef, to: AXValue.self)
        guard AXValueGetValue(posVal, .cgPoint, &point),
              AXValueGetValue(sizeVal, .cgSize, &size)
        else {
            return nil
        }
        return BarwiseRect(
            x: Double(point.x),
            y: Double(point.y),
            width: Double(size.width),
            height: Double(size.height)
        )
    }

    private func readAXString(_ element: AXUIElement, attribute: CFString) -> String? {
        var ref: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute, &ref)
        guard err == .success else { return nil }
        return ref as? String
    }

    private func readAXBool(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var ref: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute, &ref)
        guard err == .success else { return nil }
        return ref as? Bool
    }

    // MARK: - Main-RunLoop AXObserver & PID Watcher

    private func attachToMenuBarAgentOnMain() {
        lock.lock()
        let active = isObserving
        lock.unlock()
        guard active else {
            detachOnMain()
            return
        }

        guard AXIsProcessTrusted() else {
            detachOnMain()
            logger.info("Accessibility permission not granted yet; waiting for grant to attach MenuBarAgent AXObserver")
            scheduleTrustPollOnMain()
            return
        }
        cancelTrustPollOnMain()

        guard let pid = findMenuBarAgentPID() else {
            detachOnMain()
            logger.warning("MenuBarAgent PID not found; retrying in 1.5s")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.attachToMenuBarAgentOnMain()
            }
            return
        }

        if axObserver != nil && observedMenuBarAgentPID == pid {
            return
        }

        detachOnMain()

        lock.lock()
        hasAttemptedMenuBarAgentAttachFlag = true
        lock.unlock()

        var observer: AXObserver?
        let createErr = AXObserverCreate(pid, axLayoutChangedTrampoline, &observer)
        guard createErr == .success, let observer else {
            lock.lock()
            isMenuBarAgentAttachedFlag = false
            lastObserverErrorCode = createErr.rawValue
            let callback = onTrustStateChangedCallback
            let trusted = lastKnownTrustState
            lock.unlock()
            logger.error("AXObserverCreate failed for MenuBarAgent PID \(pid, privacy: .public): \(createErr.rawValue, privacy: .public)")
            if let callback {
                DispatchQueue.main.async {
                    callback(trusted)
                }
            }
            return
        }

        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let addErr = AXObserverAddNotification(
            observer,
            appElement,
            kAXLayoutChangedNotification as CFString,
            refcon
        )
        guard addErr == .success || addErr == .notificationAlreadyRegistered else {
            // Do NOT mark MenuBarAgent attached when notification registration fails (`M-028`).
            // On macOS 27.3+, this happens when the user selected "Choose Apps" without MenuBarAgent.
            lock.lock()
            isMenuBarAgentAttachedFlag = false
            lastObserverErrorCode = addErr.rawValue
            let callback = onTrustStateChangedCallback
            let trusted = lastKnownTrustState
            lock.unlock()
            logger.warning("AXObserverAddNotification(AXLayoutChanged) failed for MenuBarAgent PID \(pid, privacy: .public): AXError=\(addErr.rawValue, privacy: .public) (partial 27.3 scope?)")
            if let callback {
                DispatchQueue.main.async {
                    callback(trusted)
                }
            }
            return
        }

        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .defaultMode
        )

        axObserver = observer
        observedMenuBarAgentPID = pid
        lock.lock()
        let hadPriorError = (lastObserverErrorCode != nil || !isMenuBarAgentAttachedFlag)
        isMenuBarAgentAttachedFlag = true
        lastObserverErrorCode = nil
        let callback = hadPriorError ? onTrustStateChangedCallback : nil
        let trusted = lastKnownTrustState
        lock.unlock()
        watchMenuBarAgentExit(pid: pid)
        scheduleBackgroundSnapshotRefresh()
        logger.info("Attached AXLayoutChanged observer to MenuBarAgent (PID \(pid, privacy: .public))")
        if let callback {
            DispatchQueue.main.async {
                callback(trusted)
            }
        }
    }

    private func watchMenuBarAgentExit(pid: pid_t) {
        let source = DispatchSource.makeProcessSource(
            identifier: pid,
            eventMask: .exit,
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.logger.info("Detected MenuBarAgent exit (PID \(pid, privacy: .public)); scheduling reattach")
            self.detachOnMain()

            self.lock.lock()
            let restartedCallback = self.onRestartedCallback
            let stillObserving = self.isObserving
            self.lock.unlock()

            restartedCallback?()
            if stillObserving {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.attachToMenuBarAgentOnMain()
                }
            }
        }
        processExitSource = source
        source.resume()
    }

    private func attachIfObservingAndDetachedOnMain() {
        lock.lock()
        let active = isObserving
        lock.unlock()
        guard active, axObserver == nil, AXIsProcessTrusted() else { return }
        attachToMenuBarAgentOnMain()
    }

    private func scheduleTrustPollOnMain() {
        guard trustPollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if AXIsProcessTrusted() {
                self.notifyTrustChangeIfNeeded(true)
                self.cancelTrustPollOnMain()
                self.attachToMenuBarAgentOnMain()
            }
        }
        trustPollTimer = timer
        timer.resume()
    }

    private func cancelTrustPollOnMain() {
        trustPollTimer?.cancel()
        trustPollTimer = nil
    }

    private func detachOnMain() {
        cancelTrustPollOnMain()
        processExitSource?.cancel()
        processExitSource = nil

        if let observer = axObserver {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                .defaultMode
            )
            axObserver = nil
        }
        observedMenuBarAgentPID = nil
        lock.lock()
        isMenuBarAgentAttachedFlag = false
        lock.unlock()
    }

    fileprivate func handleAXLayoutChanged() {
        lock.lock()
        layoutGenerationCounter &+= 1
        let callback = onLayoutChangedCallback
        lock.unlock()
        scheduleBackgroundSnapshotRefresh()
        callback?()
    }

    private func findMenuBarAgentPID() -> pid_t? {
        NSWorkspace.shared.runningApplications.first { app in
            !app.isTerminated
                && (app.bundleIdentifier == "com.apple.MenuBarAgent"
                    || app.localizedName == "MenuBarAgent")
        }?.processIdentifier
    }
}

private func axLayoutChangedTrampoline(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let bridge = Unmanaged<AccessibilityBridge>.fromOpaque(refcon).takeUnretainedValue()
    bridge.handleAXLayoutChanged()
}
