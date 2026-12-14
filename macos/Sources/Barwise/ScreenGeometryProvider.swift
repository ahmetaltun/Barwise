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
            let cocoaPoint = Self.topLeftToCocoa(point)
            let screen = NSScreen.screens.first(where: { NSMouseInRect(cocoaPoint, $0.frame, false) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            let onscreen = Self.listOnScreenWindows()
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
    private static func geometry(
        for screen: NSScreen?,
        onscreenWindows: [WindowSnapshot]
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
        let dockPID = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.dock")
            .first?.processIdentifier ?? -1
        let barwisePID = ProcessInfo.processInfo.processIdentifier
        let cgFullscreenOrHidden = CoreBridge().isDisplayFullscreenOrMenuHidden(
            displayBounds: topLeftBounds,
            onscreenWindows: onscreenWindows,
            barwisePID: barwisePID,
            dockPID: dockPID
        )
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
        if let symbol = item.sfSymbolName {
            let cacheKey = "\(symbol)-\(Int(size.rounded()))"
            if let cached = symbolCache[cacheKey] {
                return cached
            }
            if let symImage = NSImage(systemSymbolName: symbol, accessibilityDescription: item.fullDisplayName) {
                let config = NSImage.SymbolConfiguration(pointSize: max(13, size * 0.78), weight: .medium)
                let resolved = symImage.withSymbolConfiguration(config) ?? symImage
                symbolCache[cacheKey] = resolved
                return resolved
            }
        }

        if let bundleID = item.bundleID {
            if let cached = iconCache[bundleID] {
                return cached
            }
            if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }),
               let appIcon = running.icon
            {
                iconCache[bundleID] = appIcon
                return appIcon
            }
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let appIcon = NSWorkspace.shared.icon(forFile: appURL.path)
                iconCache[bundleID] = appIcon
                return appIcon
            }
            if bundleID.hasPrefix("file://"), let url = URL(string: bundleID) {
                let appBundleURL = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                let appIcon = NSWorkspace.shared.icon(forFile: appBundleURL.path)
                iconCache[bundleID] = appIcon
                return appIcon
            }
            iconCache[bundleID] = fallbackIcon
            return fallbackIcon
        }

        return fallbackIcon
    }
}
