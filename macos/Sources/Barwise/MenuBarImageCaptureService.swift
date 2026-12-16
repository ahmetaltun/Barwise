import AppKit
import BarwiseKit
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit
import os

/// Captured native menu bar visual for a single status item (e.g., Stats network speed,
/// AlDente battery gauge, TG Pro temperature, Amphetamine cup).
struct CapturedMenuBarItemVisual: @unchecked Sendable {
    let image: NSImage
    let widthPt: Double
    let heightPt: Double
    /// True when the captured glyphs are predominantly light (e.g., captured over a dark menu bar).
    let isMostlyLight: Bool
    /// True when the captured graphic has very low color saturation (monochrome template-like glyph).
    let isMonochrome: Bool
    /// True ONLY when the crop has a genuinely transparent background (safe for optional `.template` tinting).
    /// Opaque-background crops must NEVER be rendered as `.template` (which would turn them into a solid box).
    let hasTransparentBackground: Bool
    let capturedAt: Date

    /// Computes exact proportional display dimensions for Barwise Bar so captured menu bar widgets
    /// maintain crisp aspect ratios and shared vertical baseline alignment across all `iconSizePt` settings.
    func displaySize(forIconSizePt iconSizePt: UInt32) -> (width: Double, height: Double) {
        let baseIcon = Double(iconSizePt)
        let targetHeight = max(18.0, min(38.0, baseIcon + 2.0))
        let safeHeight = max(12.0, heightPt)
        let scale = targetHeight / safeHeight
        let scaledWidth = (widthPt * scale).rounded(.up)
        let targetWidth = min(180.0, max(baseIcon, scaledWidth))
        return (targetWidth, targetHeight)
    }
}

/// Captures crisp, transparent-background `@2x` native menu bar item graphics from macOS 27's
/// `Window Server` `"Menubar"` (`layer = 24`) window using `ScreenCaptureKit` (`SCScreenshotManager`).
///
/// Privacy & reliability guarantees:
/// - **Never prompts automatically on launch:** silently checks `CGPreflightScreenCaptureAccess()`.
///   Permission is requested strictly when the user explicitly clicks "Enable Live Visuals…".
/// - **Single-shot batch crop:** captures the `Menubar` band once off-main (~8ms) and crops all
///   currently visible status items by their live `AXExtrasMenuBar` frames.
/// - **Zero disk persistence:** cached strictly in memory.
@MainActor
final class MenuBarImageCaptureService {
    private let logger = Logger(subsystem: "com.barwise.app", category: "menubar-capture")

    private var visualsByPositionKey: [String: CapturedMenuBarItemVisual] = [:]
    private var visualsByBundleAndIndex: [String: CapturedMenuBarItemVisual] = [:]
    private var visualsByBundleFallback: [String: CapturedMenuBarItemVisual] = [:]
    private var lastEmptyProbeByBundleID: [String: Date] = [:]

    private var isCaptureInFlight = false
    private var lastCaptureTime: Date = .distantPast
    private let minCaptureIntervalSeconds: TimeInterval = 1.2

    /// Incremented whenever one or more cached item visuals are updated.
    private(set) var revision: UInt64 = 0

    /// Invoked on `@MainActor` when cached visuals change so open Barwise Bar refreshes cleanly.
    var onVisualsUpdated: (() -> Void)?

    var isScreenRecordingGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    func requestScreenRecordingAccess() -> Bool {
        let granted = CGRequestScreenCaptureAccess()
        logger.info("User-initiated Screen Recording access request returned granted=\(granted, privacy: .public)")
        return granted
    }

    /// Looks up the best cached native menu bar graphic for `item`.
    func cachedVisual(for item: BarwiseBarItem) -> CapturedMenuBarItemVisual? {
        if let posKey = item.positionKey, let hit = visualsByPositionKey[posKey] {
            return hit
        }
        if let bundleID = item.bundleID {
            let indexedKey = "\(bundleID)#\(item.axItemIndex)"
            if let hit = visualsByBundleAndIndex[indexedKey] {
                return hit
            }
            if item.siblingCount == 1, let fallback = visualsByBundleFallback[bundleID] {
                return fallback
            }
        }
        if case .app(let appID) = item.target {
            let indexedKey = "\(appID)#\(item.axItemIndex)"
            if let hit = visualsByBundleAndIndex[indexedKey] {
                return hit
            }
            if item.siblingCount == 1, let fallback = visualsByBundleFallback[appID] {
                return fallback
            }
        }
        return nil
    }

    /// Returns `true` if any of `bundleIDs` already has a cached native menu bar graphic.
    func hasCachedVisual(forBundleIDs bundleIDs: [String]) -> Bool {
        visualAgeSeconds(forBundleIDs: bundleIDs) != nil
    }

    /// Returns the age (in seconds) of the most recently captured visual for `bundleIDs`, or `nil` if uncached.
    func visualAgeSeconds(forBundleIDs bundleIDs: [String], now: Date = Date()) -> TimeInterval? {
        var newest: Date?
        for bid in bundleIDs where !bid.isEmpty {
            if let v = visualsByBundleFallback[bid] {
                if newest == nil || v.capturedAt > newest! { newest = v.capturedAt }
            }
            if let v = visualsByBundleAndIndex["\(bid)#0"] {
                if newest == nil || v.capturedAt > newest! { newest = v.capturedAt }
            }
        }
        guard let newest else { return nil }
        return max(0, now.timeIntervalSince(newest))
    }

    /// Returns `true` if the cached visual is a wide live-metric widget (e.g., AlDente, Stats, TG Pro)
    /// that should be prioritized first during open-bar freshness refreshes.
    func isWideMetricVisual(forBundleIDs bundleIDs: [String]) -> Bool {
        for bid in bundleIDs where !bid.isEmpty {
            if let v = visualsByBundleFallback[bid], v.widthPt >= 36.0 {
                return true
            }
            if let v = visualsByBundleAndIndex["\(bid)#0"], v.widthPt >= 36.0 {
                return true
            }
        }
        return false
    }

    /// Records that probing `bundleIDs` found 0 drawn menu bar items (e.g., daemon with menu bar icon disabled),
    /// putting it on a 60s cooldown so open-bar refreshes don't repeatedly waste time probing it.
    func recordEmptyProbe(forBundleIDs bundleIDs: [String], now: Date = Date()) {
        for bid in bundleIDs where !bid.isEmpty {
            lastEmptyProbeByBundleID[bid] = now
        }
    }

    func shouldSkipEmptyProbe(forBundleIDs bundleIDs: [String], cooldownSeconds: TimeInterval = 60.0, now: Date = Date()) -> Bool {
        guard !bundleIDs.isEmpty else { return true }
        return bundleIDs.allSatisfy { bid in
            guard let last = lastEmptyProbeByBundleID[bid] else { return false }
            return now.timeIntervalSince(last) < cooldownSeconds
        }
    }

    func clearEmptyProbeCooldowns() {
        lastEmptyProbeByBundleID.removeAll()
    }

    /// Returns the proportional display width (in points) for `item` at `iconSizePt`
    /// if a native menu bar graphic is cached.
    func displayWidthPt(for item: BarwiseBarItem, iconSizePt: UInt32) -> Double? {
        cachedVisual(for: item)?.displaySize(forIconSizePt: iconSizePt).width
    }

    /// Captures all currently visible `AXMenuBarItemInfo` items from `Window Server`'s `"Menubar"`
    /// window off the main thread (strictly no-op unless Screen Recording is already granted).
    /// Invokes `onComplete` on `@MainActor` with the number of captured items once the pass finishes.
    func captureVisibleItemsIfPermitted(
        axItems: [AXMenuBarItemInfo],
        hiddenAppIDs: Set<String>,
        preferredPositions: [PositionEntry],
        force: Bool = false,
        onComplete: (@MainActor (Int) -> Void)? = nil
    ) {
        guard CGPreflightScreenCaptureAccess() else {
            if force {
                logger.info("Skipping live menu bar capture: Screen Recording access is not granted for this bundle")
            }
            onComplete?(0)
            return
        }
        guard !isCaptureInFlight else {
            onComplete?(0)
            return
        }
        if !force && Date().timeIntervalSince(lastCaptureTime) < minCaptureIntervalSeconds {
            onComplete?(0)
            return
        }

        let visibleTargets = Self.buildCropTargets(
            from: axItems,
            excludingBundles: hiddenAppIDs,
            preferredPositions: preferredPositions
        )

        guard !visibleTargets.isEmpty else {
            if force {
                logger.info("Skipping live menu bar capture: 0 visible AX status items found")
            }
            onComplete?(0)
            return
        }

        isCaptureInFlight = true
        lastCaptureTime = Date()
        let scaleFactor = Double(NSScreen.screens.first?.backingScaleFactor ?? 2.0)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let captureLogger = logger

        Task.detached(priority: .utility) { [weak self] in
            let captured = await Self.captureTargetsOffMain(
                visibleTargets,
                scaleFactor: scaleFactor,
                excludingPID: ownPID,
                logger: captureLogger
            )

            await MainActor.run { [weak self] in
                guard let self else {
                    onComplete?(0)
                    return
                }
                self.isCaptureInFlight = false
                if !captured.isEmpty {
                    self.storeCapturedVisuals(captured)
                }
                if force || !captured.isEmpty {
                    self.logger.info(
                        "Live menu bar capture finished: captured \(captured.count)/\(visibleTargets.count) visible items (cache=\(self.visualsByBundleAndIndex.count))"
                    )
                }
                onComplete?(captured.count)
            }
        }
    }

    /// Captures a single verified, unselected status item immediately (e.g., during transient reveal
    /// right before dispatching the HID click, so items that overflowed behind the notch at launch
    /// still get a crisp widget snapshot without any selection highlight box).
    @discardableResult
    func captureSingleItemNow(
        axItem: AXMenuBarItemInfo,
        positionKey: String?
    ) async -> Bool {
        guard CGPreflightScreenCaptureAccess(),
              let frame = axItem.frame,
              frame.width >= 8.0,
              frame.width <= 260.0,
              frame.height >= 8.0,
              frame.height <= 44.0
        else {
            return false
        }

        let target = CropTarget(
            bundleID: axItem.bundleID,
            itemIndex: axItem.itemIndex,
            siblingCount: 1,
            positionKey: positionKey,
            frame: CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
        )
        let scaleFactor = Double(NSScreen.screens.first?.backingScaleFactor ?? 2.0)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let captureLogger = logger

        let captured = await Task.detached(priority: .userInitiated) {
            await Self.captureTargetsOffMain(
                [target],
                scaleFactor: scaleFactor,
                excludingPID: ownPID,
                logger: captureLogger
            )
        }.value

        guard !captured.isEmpty else { return false }
        storeCapturedVisuals(captured)
        logger.info("Captured pre-click live widget for \(axItem.bundleID, privacy: .public)#\(axItem.itemIndex) (\(Int(frame.width))x\(Int(frame.height))pt)")
        return true
    }

    /// Captures a specific batch of currently visible `AXMenuBarItemInfo` items directly (used by
    /// startup Pass 2 for hidden items that overflowed behind the notch during initial launch).
    @discardableResult
    func captureBatchItemsNow(
        axItems: [AXMenuBarItemInfo],
        preferredPositions: [PositionEntry]
    ) async -> Int {
        guard CGPreflightScreenCaptureAccess() else { return 0 }

        let targets = Self.buildCropTargets(
            from: axItems,
            excludingBundles: [],
            preferredPositions: preferredPositions
        )
        guard !targets.isEmpty else { return 0 }

        let scaleFactor = Double(NSScreen.screens.first?.backingScaleFactor ?? 2.0)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let captureLogger = logger

        let captured = await Task.detached(priority: .userInitiated) {
            await Self.captureTargetsOffMain(
                targets,
                scaleFactor: scaleFactor,
                excludingPID: ownPID,
                logger: captureLogger
            )
        }.value

        if !captured.isEmpty {
            storeCapturedVisuals(captured)
            logger.info("Startup batch capture stored \(captured.count)/\(targets.count) overflowed hidden widgets (cache=\(self.visualsByBundleAndIndex.count))")
        }
        return captured.count
    }

    private func storeCapturedVisuals(_ entries: [(target: CropTarget, visual: CapturedMenuBarItemVisual)]) {
        for entry in entries {
            lastEmptyProbeByBundleID.removeValue(forKey: entry.target.bundleID)
            if let posKey = entry.target.positionKey {
                visualsByPositionKey[posKey] = entry.visual
            }
            let indexedKey = "\(entry.target.bundleID)#\(entry.target.itemIndex)"
            visualsByBundleAndIndex[indexedKey] = entry.visual
            if entry.target.siblingCount == 1 && entry.target.itemIndex == 0 {
                visualsByBundleFallback[entry.target.bundleID] = entry.visual
            }
        }
        revision &+= 1
        onVisualsUpdated?()
    }

    private struct CropTarget: Sendable {
        let bundleID: String
        let itemIndex: Int
        let siblingCount: Int
        let positionKey: String?
        let frame: CGRect
    }

    private static func buildCropTargets(
        from axItems: [AXMenuBarItemInfo],
        excludingBundles: Set<String>,
        preferredPositions: [PositionEntry]
    ) -> [CropTarget] {
        var positionsByBundle: [String: [PositionEntry]] = [:]
        for pos in preferredPositions {
            if let bid = VisibilityCoordinator.extractBundleID(fromPositionKey: pos.key) {
                positionsByBundle[bid, default: []].append(pos)
            }
        }
        for key in positionsByBundle.keys {
            // Descending position == left-to-right screen order, matching liveMenuBarAgentDrawnItems().
            positionsByBundle[key]?.sort { $0.position > $1.position }
        }

        let validItems = axItems.filter { ax in
            guard ax.isVisibleOnBar,
                  !excludingBundles.contains(ax.bundleID),
                  let frame = ax.frame,
                  frame.width >= 8.0,
                  frame.width <= 260.0,
                  frame.height >= 8.0,
                  frame.height <= 44.0
            else {
                return false
            }
            return true
        }
        let drawnCountByBundle = Dictionary(grouping: validItems, by: \.bundleID).mapValues(\.count)

        return validItems.compactMap { ax in
            guard let frame = ax.frame else { return nil }
            let candidates = positionsByBundle[ax.bundleID] ?? []
            let drawnCount = drawnCountByBundle[ax.bundleID] ?? 1
            let siblingCount = max(drawnCount, candidates.count)

            let matchedPosKey: String? = {
                if let autosave = ax.autosaveName,
                   let exact = candidates.first(where: { $0.key.hasSuffix("::\(autosave)") })
                {
                    return exact.key
                }
                if let label = ax.displayLabel?.lowercased(),
                   let fuzzy = candidates.first(where: { $0.key.lowercased().contains(label) })
                {
                    return fuzzy.key
                }
                // For multi-item bundles (e.g. Stats), only match by index when all items are drawn
                // so a partial capture never mislabels widget #2 as widget #0.
                if drawnCount == candidates.count, ax.itemIndex < candidates.count {
                    return candidates[ax.itemIndex].key
                }
                if candidates.count == 1 {
                    return candidates[0].key
                }
                return nil
            }()

            return CropTarget(
                bundleID: ax.bundleID,
                itemIndex: ax.itemIndex,
                siblingCount: siblingCount,
                positionKey: matchedPosKey,
                frame: CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
            )
        }
    }

    nonisolated private static func captureTargetsOffMain(
        _ targets: [CropTarget],
        scaleFactor: Double,
        excludingPID ownPID: pid_t,
        logger: Logger
    ) async -> [(target: CropTarget, visual: CapturedMenuBarItemVisual)] {
        var captured: [(target: CropTarget, visual: CapturedMenuBarItemVisual)] = []

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                true,
                onScreenWindowsOnly: true
            )
            // Strictly match Window Server's "Menubar" window(s) — NEVER match empty-title
            // layer=24 windows (such as Barwise's own MenuBarOverlayPanel stealth background).
            let menuBarWindows = content.windows.filter {
                $0.windowLayer == 24
                    && $0.title == "Menubar"
                    && $0.owningApplication?.processID != ownPID
                    && $0.frame.width >= 200
                    && $0.frame.height >= 18
                    && $0.frame.height <= 64
            }

            if menuBarWindows.isEmpty {
                logger.warning("ScreenCaptureKit found 0 Window Server 'Menubar' windows")
                return []
            }

            for menuBarWin in menuBarWindows {
                let matchingTargets = targets.filter { target in
                    menuBarWin.frame.intersects(target.frame)
                }
                guard !matchingTargets.isEmpty else { continue }

                let filter = SCContentFilter(desktopIndependentWindow: menuBarWin)
                let config = SCStreamConfiguration()
                config.width = max(1, Int((menuBarWin.frame.width * scaleFactor).rounded()))
                config.height = max(1, Int((menuBarWin.frame.height * scaleFactor).rounded()))
                config.showsCursor = false
                config.backgroundColor = .clear
                config.captureResolution = .best

                let fullImage = try await SCScreenshotManager.captureImage(
                    contentFilter: filter,
                    configuration: config
                )
                let pxPerPtX = Double(fullImage.width) / max(1.0, Double(menuBarWin.frame.width))
                let pxPerPtY = Double(fullImage.height) / max(1.0, Double(menuBarWin.frame.height))
                let now = Date()

                for target in matchingTargets {
                    let localX = target.frame.origin.x - menuBarWin.frame.origin.x
                    let localY = target.frame.origin.y - menuBarWin.frame.origin.y
                    let cropPx = CGRect(
                        x: max(0, floor(localX * pxPerPtX)),
                        y: max(0, floor(localY * pxPerPtY)),
                        width: ceil(target.frame.width * pxPerPtX),
                        height: ceil(target.frame.height * pxPerPtY)
                    ).intersection(
                        CGRect(x: 0, y: 0, width: fullImage.width, height: fullImage.height)
                    )
                    guard cropPx.width >= 8, cropPx.height >= 8,
                          let croppedCG = fullImage.cropping(to: cropPx)
                    else {
                        continue
                    }

                    // Inspect cropped pixels:
                    // 1. Discard completely empty crops (hidden or notch-overflowed item).
                    // 2. Discard solid/filled selection-highlight boxes (> 70% opaque border + near-zero luminance variance).
                    guard let metrics = analyzePixels(of: croppedCG),
                          metrics.nonTransparentPixels >= 12,
                          !(metrics.opaqueBorderRatio > 0.70 && metrics.luminanceStdDev < 0.06)
                    else {
                        continue
                    }

                    // Trim excess horizontal transparent padding while keeping the full vertical
                    // menu bar line height so every item shares an identical visual baseline.
                    let finalCG: CGImage
                    if metrics.transparentRatio >= 0.30,
                       metrics.opaqueBorderRatio <= 0.25,
                       metrics.tightMaxX >= metrics.tightMinX
                    {
                        let padPx = max(2, Int((2.0 * pxPerPtX).rounded()))
                        let trimMinX = max(0, metrics.tightMinX - padPx)
                        let trimMaxX = min(croppedCG.width - 1, metrics.tightMaxX + padPx)
                        let trimWidth = trimMaxX - trimMinX + 1
                        if trimWidth >= 8,
                           trimWidth < croppedCG.width,
                           let trimmed = croppedCG.cropping(
                               to: CGRect(x: trimMinX, y: 0, width: trimWidth, height: croppedCG.height)
                           )
                        {
                            finalCG = trimmed
                        } else {
                            finalCG = croppedCG
                        }
                    } else {
                        finalCG = croppedCG
                    }

                    let widthPt = Double(finalCG.width) / pxPerPtX
                    let heightPt = Double(finalCG.height) / pxPerPtY
                    let nsImage = NSImage(cgImage: finalCG, size: NSSize(width: widthPt, height: heightPt))
                    let visual = CapturedMenuBarItemVisual(
                        image: nsImage,
                        widthPt: widthPt,
                        heightPt: heightPt,
                        isMostlyLight: metrics.avgLuminance >= 0.55,
                        isMonochrome: metrics.avgSaturation <= 0.14,
                        hasTransparentBackground: metrics.transparentRatio >= 0.30 && metrics.opaqueBorderRatio <= 0.25,
                        capturedAt: now
                    )
                    captured.append((target, visual))
                }
            }
        } catch {
            logger.warning("ScreenCaptureKit menu bar capture failed: \(error.localizedDescription, privacy: .public)")
        }

        return captured
    }

    private struct PixelMetrics {
        let nonTransparentPixels: Int
        let transparentRatio: Double
        let opaqueBorderRatio: Double
        let avgLuminance: Double
        let luminanceStdDev: Double
        let avgSaturation: Double
        let tightMinX: Int
        let tightMaxX: Int
    }

    nonisolated private static func analyzePixels(of cgImage: CGImage) -> PixelMetrics? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        guard let ctx = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var sampledTotal = 0
        var visibleCount = 0
        var lumSum = 0.0
        var lumSqSum = 0.0
        var satSum = 0.0
        var borderTotal = 0
        var borderVisible = 0
        var tightMinX = width
        var tightMaxX = -1

        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) {
                sampledTotal += 1
                let idx = y * bytesPerRow + x * 4
                let a = Double(buffer[idx + 3]) / 255.0
                let isBorder = (x <= 2 || x >= width - 3 || y <= 2 || y >= height - 3)
                if isBorder {
                    borderTotal += 1
                    if a >= 0.12 { borderVisible += 1 }
                }
                if a < 0.12 { continue }
                if x < tightMinX { tightMinX = x }
                if x > tightMaxX { tightMaxX = x }
                let r = min(1.0, (Double(buffer[idx]) / 255.0) / a)
                let g = min(1.0, (Double(buffer[idx + 1]) / 255.0) / a)
                let b = min(1.0, (Double(buffer[idx + 2]) / 255.0) / a)
                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                let sat = maxC > 0.001 ? (maxC - minC) / maxC : 0.0
                visibleCount += 1
                lumSum += lum
                lumSqSum += lum * lum
                satSum += sat
            }
        }
        guard sampledTotal > 0, visibleCount > 0 else {
            return PixelMetrics(
                nonTransparentPixels: 0,
                transparentRatio: 1.0,
                opaqueBorderRatio: 0.0,
                avgLuminance: 0.5,
                luminanceStdDev: 0.0,
                avgSaturation: 0.0,
                tightMinX: 0,
                tightMaxX: -1
            )
        }
        let avgLum = lumSum / Double(visibleCount)
        let variance = max(0.0, (lumSqSum / Double(visibleCount)) - (avgLum * avgLum))
        return PixelMetrics(
            nonTransparentPixels: visibleCount * 4,
            transparentRatio: Double(sampledTotal - visibleCount) / Double(sampledTotal),
            opaqueBorderRatio: borderTotal > 0 ? Double(borderVisible) / Double(borderTotal) : 0.0,
            avgLuminance: avgLum,
            luminanceStdDev: sqrt(variance),
            avgSaturation: satSum / Double(visibleCount),
            tightMinX: tightMinX,
            tightMaxX: tightMaxX
        )
    }
}
