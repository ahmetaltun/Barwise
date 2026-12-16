import AppKit
import BarwiseKit
import CoreGraphics
import Foundation

/// AppKit adapter providing:
/// - `ScreenProviding`: top-left display geometry, notch detection, full-screen hidden menu bar check,
///   and Cocoa <-> Top-Left coordinate conversion.
/// - `WindowListProviding`: public `CGWindowListCopyWindowInfo` metadata (zero Screen Recording).
/// - `AppIconResolver`: crisp app bundle icons & localized display names (P0-5: zero Screen Recording).
final class ScreenGeometryProvider: ScreenProviding, WindowListProviding, @unchecked Sendable {
    private static let coreBridge = CoreBridge()
    @MainActor private static var cachedDockPID: pid_t?

    private let anchorFrameProvider: @Sendable () -> BarwiseRect?

    init(anchorFrameProvider: @escaping @Sendable () -> BarwiseRect? = { nil }) {
        self.anchorFrameProvider = anchorFrameProvider
    }

    // MARK: - Coordinate Conversion (Primary Screen Top-Left <-> Cocoa Bottom-Left)

    @MainActor
    static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 900.0
    }

    @MainActor
    static func cocoaToTopLeft(_ rect: NSRect) -> BarwiseRect {
        let primaryH = primaryScreenHeight
        return BarwiseRect(
            x: Double(rect.origin.x),
            y: Double(primaryH - rect.maxY),
            width: Double(rect.size.width),
            height: Double(rect.size.height)
        )
    }

    @MainActor
    static func topLeftToCocoa(_ rect: BarwiseRect) -> NSRect {
        let primaryH = primaryScreenHeight
        return NSRect(
            x: CGFloat(rect.x),
            y: primaryH - CGFloat(rect.y + rect.height),
            width: CGFloat(rect.width),
            height: CGFloat(rect.height)
        )
    }

    @MainActor
    static func cocoaToTopLeft(_ point: NSPoint) -> BarwisePoint {
        let primaryH = primaryScreenHeight
        return BarwisePoint(
            x: Double(point.x),
            y: Double(primaryH - point.y)
        )
    }

    @MainActor
    static func topLeftToCocoa(_ point: BarwisePoint) -> NSPoint {
        let primaryH = primaryScreenHeight
        return NSPoint(
            x: CGFloat(point.x),
            y: primaryH - CGFloat(point.y)
        )
    }

    // MARK: - ScreenProviding

    func activeDisplayGeometry() -> DisplayMenuBarGeometry {
        runOnMainSync {
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            let onscreen = Self.listOnScreenWindows()
            return Self.geometry(for: screen, onscreenWindows: onscreen)
        }
    }

    func displayGeometry(containing point: BarwisePoint) -> DisplayMenuBarGeometry {
        runOnMainSync {
            let screen = NSScreen.screens.first(where: { screen in
                let bounds = Self.cocoaToTopLeft(screen.frame)
                return point.x >= bounds.x
                    && point.x <= bounds.x + bounds.width
                    && point.y >= bounds.y
                    && point.y <= bounds.y + bounds.height
            })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            // Fast path for high-frequency pointer moves (e.g., empty-space hover monitoring):
            // skip expensive CGWindowListCopyWindowInfo IPC whenever the pointer is well below the menu bar band.
            let nearMenuBar: Bool
            if let screen {
                let bandTopY = Self.cocoaToTopLeft(screen.frame).y
                let rawMenuHeight = Double(max(0, screen.frame.maxY - screen.visibleFrame.maxY))
                let checkBandHeight = max(rawMenuHeight, 44.0) + 24.0
                nearMenuBar = (point.y >= bandTopY - 12.0 && point.y <= bandTopY + checkBandHeight)
            } else {
                nearMenuBar = true
            }
            let onscreen: [WindowSnapshot]? = nearMenuBar ? Self.listOnScreenWindows() : nil
            return Self.geometry(for: screen, onscreenWindows: onscreen)
        }
    }

    func allDisplayGeometries() -> [DisplayMenuBarGeometry] {
        runOnMainSync {
            let onscreen = Self.listOnScreenWindows()
            let screens = NSScreen.screens
            if screens.isEmpty {
                return [Self.geometry(for: nil, onscreenWindows: onscreen)]
            }
            return screens.map { Self.geometry(for: $0, onscreenWindows: onscreen) }
        }
    }

    func connectedDisplayInfos() -> [ConnectedDisplayInfo] {
        runOnMainSync {
            let screens = NSScreen.screens
            if screens.isEmpty {
                return [
                    ConnectedDisplayInfo(
                        displayID: "main",
                        localizedName: "Main Display",
                        widthPt: 1440,
                        heightPt: 900,
                        hasNotch: false,
                        isMain: true
                    )
                ]
            }
            return screens.enumerated().map { index, screen in
                let isPrimary = (index == 0)
                let displayID: String
                if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                    displayID = isPrimary ? "main" : "display-\(num.uint32Value)"
                } else {
                    displayID = isPrimary ? "main" : "display-\(index)"
                }
                let hasNotch = screen.safeAreaInsets.top > 0
                    && screen.auxiliaryTopLeftArea != nil
                    && screen.auxiliaryTopRightArea != nil
                let name = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
                return ConnectedDisplayInfo(
                    displayID: displayID,
                    localizedName: name.isEmpty ? (isPrimary ? "Main Display" : "External Display \(index + 1)") : name,
                    widthPt: Int(screen.frame.width.rounded()),
                    heightPt: Int(screen.frame.height.rounded()),
                    hasNotch: hasNotch,
                    isMain: isPrimary
                )
            }
        }
    }

    func anchorStatusItemFrame() -> BarwiseRect? {
        anchorFrameProvider()
    }

    func currentMouseLocation() -> BarwisePoint {
        runOnMainSync {
            Self.cocoaToTopLeft(NSEvent.mouseLocation)
        }
    }

    // MARK: - WindowListProviding

    func listWindows() -> [WindowSnapshot] {
        Self.collectWindowSnapshots(options: [.optionAll])
    }

    private static func listOnScreenWindows() -> [WindowSnapshot] {
        collectWindowSnapshots(options: [.optionOnScreenOnly])
    }

    private static func collectWindowSnapshots(options: CGWindowListOption) -> [WindowSnapshot] {
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var snapshots: [WindowSnapshot] = []
        snapshots.reserveCapacity(rawList.count)

        for info in rawList {
            guard let windowNumber = info[kCGWindowNumber as String] as? UInt32,
                  let ownerPID = info[kCGWindowOwnerPID as String] as? Int32,
                  let layer = info[kCGWindowLayer as String] as? Int32,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict)
            else {
                continue
            }

            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? false

            snapshots.append(
                WindowSnapshot(
                    windowId: windowNumber,
                    ownerPid: ownerPID,
                    layer: layer,
                    alpha: alpha,
                    bounds: BarwiseRect(
                        x: Double(cgRect.origin.x),
                        y: Double(cgRect.origin.y),
                        width: Double(cgRect.size.width),
                        height: Double(cgRect.size.height)
                    ),
                    isOnscreen: isOnscreen
                )
            )
        }

        return snapshots
    }

    // MARK: - Display Geometry Extraction

    @MainActor
    private static func resolveDockPID() -> pid_t {
        if let cached = cachedDockPID,
           let app = NSRunningApplication(processIdentifier: cached),
           !app.isTerminated
        {
            return cached
        }
        let pid = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.dock")
            .first?.processIdentifier ?? -1
        if pid > 0 {
            cachedDockPID = pid
        }
        return pid
    }

    @MainActor
    private static func geometry(
        for screen: NSScreen?,
        onscreenWindows: [WindowSnapshot]?
    ) -> DisplayMenuBarGeometry {
        guard let screen else {
            return DisplayMenuBarGeometry(
                displayId: "main",
                screenBounds: BarwiseRect(x: 0, y: 0, width: 1440, height: 900),
                menuBarHeight: 30,
                notchRect: nil,
                isFullscreenHidden: false
            )
        }

        let displayID: String
        if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            displayID = (screen == NSScreen.screens.first) ? "main" : "display-\(num.uint32Value)"
        } else {
            displayID = "main"
        }

        let topLeftBounds = cocoaToTopLeft(screen.frame)
        let rawMenuHeight = Double(max(0, screen.frame.maxY - screen.visibleFrame.maxY))
        let cgFullscreenOrHidden: Bool
        if let onscreenWindows {
            let dockPID = resolveDockPID()
            let barwisePID = ProcessInfo.processInfo.processIdentifier
            cgFullscreenOrHidden = coreBridge.isDisplayFullscreenOrMenuHidden(
                displayBounds: topLeftBounds,
                onscreenWindows: onscreenWindows,
                barwisePID: barwisePID,
                dockPID: dockPID
            )
        } else {
            cgFullscreenOrHidden = false
        }
        let isFullscreenHidden = (rawMenuHeight < 2.0) || cgFullscreenOrHidden
        let effectiveMenuBarHeight = rawMenuHeight < 2.0 ? 30.0 : rawMenuHeight

        var notchRect: BarwiseRect?
        if screen.safeAreaInsets.top > 0,
           let leftArea = screen.auxiliaryTopLeftArea,
           let rightArea = screen.auxiliaryTopRightArea
        {
            let notchWidth = rightArea.minX - leftArea.maxX
            if notchWidth > 10 {
                let cocoaNotch = NSRect(
                    x: leftArea.maxX,
                    y: screen.frame.maxY - screen.safeAreaInsets.top,
                    width: notchWidth,
                    height: screen.safeAreaInsets.top
                )
                notchRect = cocoaToTopLeft(cocoaNotch)
            }
        }

        return DisplayMenuBarGeometry(
            displayId: displayID,
            screenBounds: topLeftBounds,
            menuBarHeight: effectiveMenuBarHeight,
            notchRect: notchRect,
            isFullscreenHidden: isFullscreenHidden
        )
    }

    private func runOnMainSync<T: Sendable>(_ work: @MainActor () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated(work)
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated(work)
        }
    }
}

/// Resolves crisp app icons and localized names strictly from `NSRunningApplication` / `NSWorkspace`
/// without any Screen Recording permission (`P0-5`).
@MainActor
enum AppMetadataResolver {
    private static var iconCache: [String: NSImage] = [:]
    private static var symbolCache: [String: NSImage] = [:]
    private static var nameCache: [String: String] = [:]
    private static let fallbackIcon: NSImage =
        NSImage(systemSymbolName: "app.dashed", accessibilityDescription: "App") ?? NSImage()

    static func displayName(forAppID id: String) -> String {
        if let cached = nameCache[id] {
            return cached
        }
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == id }),
           let name = running.localizedName, !name.isEmpty {
            nameCache[id] = name
            return name
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            let name = FileManager.default.displayName(atPath: url.path)
                .replacingOccurrences(of: ".app", with: "")
            if !name.isEmpty {
                nameCache[id] = name
                return name
            }
        }
        let fallback = BarwiseItemCatalog.defaultDisplayName(forBundleID: id)
        nameCache[id] = fallback
        return fallback
    }

    static func icon(forItem item: BarwiseBarItem, size: CGFloat) -> NSImage {
        icon(
            bundleID: item.bundleID,
            sfSymbolName: item.sfSymbolName,
            accessibilityDescription: item.fullDisplayName,
            size: size
        )
    }

    static func icon(
        bundleID: String?,
        sfSymbolName: String?,
        accessibilityDescription: String,
        size: CGFloat
    ) -> NSImage {
        if let symbol = sfSymbolName {
            let cacheKey = "\(symbol)-\(Int(size.rounded()))"
            if let cached = symbolCache[cacheKey] {
                return cached
            }
            if let symImage = NSImage(systemSymbolName: symbol, accessibilityDescription: accessibilityDescription) {
                let config = NSImage.SymbolConfiguration(pointSize: max(13, size * 0.78), weight: .medium)
                let resolved = symImage.withSymbolConfiguration(config) ?? symImage
                symbolCache[cacheKey] = resolved
                return resolved
            }
        }

        if let bundleID {
            let bucketPt: CGFloat = size <= 24 ? 24 : 40
            let cacheKey = "\(bundleID)@\(Int(bucketPt))"
            if let cached = iconCache[cacheKey] {
                return cached
            }
            var rawIcon: NSImage?
            if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }),
               let appIcon = running.icon
            {
                rawIcon = appIcon
            } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                rawIcon = NSWorkspace.shared.icon(forFile: appURL.path)
            } else if bundleID.hasPrefix("file://"), let url = URL(string: bundleID) {
                let appBundleURL = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                rawIcon = NSWorkspace.shared.icon(forFile: appBundleURL.path)
            }

            if let rawIcon {
                let thumb = rasterizedThumbnail(rawIcon, sizePt: bucketPt)
                iconCache[cacheKey] = thumb
                return thumb
            }
            iconCache[cacheKey] = fallbackIcon
            return fallbackIcon
        }

        return fallbackIcon
    }

    /// Downsamples multi-resolution `.icns` app icons (often 1024×1024) into a crisp `@2x` thumbnail
    /// so SwiftUI grids and floating bars stay 120fps smooth with minimal GPU texture memory.
    private static func rasterizedThumbnail(_ source: NSImage, sizePt: CGFloat) -> NSImage {
        let targetSize = NSSize(width: sizePt, height: sizePt)
        let image = NSImage(size: targetSize, flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high
            source.draw(
                in: rect,
                from: NSRect(origin: .zero, size: source.size),
                operation: .sourceOver,
                fraction: 1.0
            )
            return true
        }
        image.isTemplate = source.isTemplate
        return image
    }
}
