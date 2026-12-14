import AppKit
import BarwiseKit
import Foundation
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "com.barwise.app", category: "lifecycle")
    private let coreBridge = CoreBridge()
    private let plistProbeController = PlistProbeController()
    private let overlayProbeController = OverlayProbeController()
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger.info("Barwise launched (Phase 0 diagnostics)")

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        updateStatusIcon(isProbeActive: false)

        if let button = item.button {
            button.action = #selector(statusItemClicked(_:))
            button.target = self
        }

        overlayProbeController.onProbeActiveChange = { [weak self] isActive in
            self?.updateStatusIcon(isProbeActive: isActive)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        logger.info("Barwise terminating")
        overlayProbeController.closeAllOverlays()
    }

    private func updateStatusIcon(isProbeActive: Bool) {
        let symbolName = isProbeActive ? "menubar.dock.rectangle" : "menubar.rectangle"
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Barwise")
        statusItem?.button?.image = image
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let menu = buildMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu(title: "Phase 0 Diagnostics")

        let health = coreBridge.health()
        let header = NSMenuItem(
            title: "Barwise Core v\(health.version) (\(health.targetArch)) — \(health.status)",
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let roundTrip = NSMenuItem(
            title: "Run UniFFI Round-Trip Check",
            action: #selector(runRoundTripCheck(_:)),
            keyEquivalent: ""
        )
        roundTrip.target = self
        menu.addItem(roundTrip)

        let plistProbe = NSMenuItem(
            title: "Test 2-File Plist Access & Export Sanitized Fixtures...",
            action: #selector(runPlistProbe(_:)),
            keyEquivalent: ""
        )
        plistProbe.target = self
        menu.addItem(plistProbe)

        let overlayProbe = NSMenuItem(
            title: "Overlay Level Probe HUD...",
            action: #selector(toggleOverlayProbeHUD(_:)),
            keyEquivalent: ""
        )
        overlayProbe.target = self
        menu.addItem(overlayProbe)

        let copyLog = NSMenuItem(
            title: "Copy Unified Log Command",
            action: #selector(copyLogCommand(_:)),
            keyEquivalent: ""
        )
        copyLog.target = self
        menu.addItem(copyLog)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Barwise", action: #selector(quitBarwise(_:)), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    @objc private func runRoundTripCheck(_ sender: Any?) {
        do {
            let valid = try coreBridge.echoChecked(message: "  hello  ")
            var emptyResult = "no error reported"
            do {
                _ = try coreBridge.echoChecked(message: "   ")
            } catch let error as CoreBridgeError {
                switch error {
                case .invalidInput(let message):
                    emptyResult = "rejected as invalid input: \(message)"
                case .internalError(let message):
                    emptyResult = "rejected as internal error: \(message)"
                }
            } catch {
                emptyResult = "rejected: \(error.localizedDescription)"
            }

            let text = "Valid input returned: \"\(valid)\"\nEmpty input: \(emptyResult)"
            logger.info("UniFFI round-trip check passed: \(valid, privacy: .public); empty input \(emptyResult, privacy: .public)")
            showAlert(title: "UniFFI Round-Trip OK", message: text)
        } catch {
            logger.error("UniFFI round-trip check failed: \(error.localizedDescription, privacy: .public)")
            showAlert(title: "UniFFI Round-Trip Failed", message: error.localizedDescription)
        }
    }

    @objc private func runPlistProbe(_ sender: Any?) {
        plistProbeController.runProbe()
    }

    @objc private func toggleOverlayProbeHUD(_ sender: Any?) {
        overlayProbeController.toggleHUD()
    }

    @objc private func copyLogCommand(_ sender: Any?) {
        let command = "log show --last 5m --info --predicate 'subsystem == \"com.barwise.app\"'"
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)
        logger.info("Copied unified log command to pasteboard")
    }

    @objc private func quitBarwise(_ sender: Any?) {
        NSApplication.shared.terminate(self)
    }

    private func showAlert(title: String, message: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.runModal()
    }
}
