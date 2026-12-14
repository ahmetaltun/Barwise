import AppKit
import BarwiseKit
import Foundation
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "com.barwise.app", category: "lifecycle")
    private let coreBridge = CoreBridge()
    private let fileAccessManager = FileAccessManager()
    private let accessibilityBridge = AccessibilityBridge()
    private let workspaceObserver = SystemWorkspaceObserver()
    private let presentationSignalProvider = SystemPresentationSignalProvider()
    private let signalHandler = TerminationSignalHandler()

    private let plistProbeController = PlistProbeController()
    private let overlayProbeController = OverlayProbeController()

    private var visibilityCoordinator: VisibilityCoordinator?
    private var frontmostCoordinator: FrontmostAppCoordinator?
    private var presentationCoordinator: PresentationCoordinator?
    private var controlWindowController: Phase1ControlWindowController?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger.info("Barwise launched (Phase 1 engine + diagnostics)")

        let supportDir = Self.applicationSupportDirectory()
        let configPath = supportDir.appendingPathComponent("layout-state.json").path
        let journalPath = supportDir.appendingPathComponent("recovery-journal.json").path

        let backend = SystemSwitchVisibilityBackend(
            core: coreBridge,
            fileAccess: fileAccessManager
        )
        let visibility = VisibilityCoordinator(
            core: coreBridge,
            backend: backend,
            accessibility: accessibilityBridge,
            clock: SystemClock(),
            configPath: configPath,
            journalPath: journalPath
        )
        let frontmost = FrontmostAppCoordinator(
            workspace: workspaceObserver,
            visibility: visibility,
            clock: SystemClock()
        )
        let presentation = PresentationCoordinator(
            signalProvider: presentationSignalProvider,
            visibility: visibility
        )
        let inspector = Phase1ControlWindowController(
            visibility: visibility,
            presentation: presentation,
            fileAccess: fileAccessManager,
            accessibility: accessibilityBridge
        )

        visibilityCoordinator = visibility
        frontmostCoordinator = frontmost
        presentationCoordinator = presentation
        controlWindowController = inspector

        visibility.onStateDidChange = { [weak self] in
            self?.refreshStatusIcon()
            self?.controlWindowController?.model.syncFromCoordinators()
        }

        // Install SIGTERM/SIGINT clean-restore handlers before starting mutations (P1-12)
        signalHandler.install { [weak self] in
            self?.performCleanShutdown()
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        overlayProbeController.onProbeActiveChange = { [weak self] _ in
            self?.refreshStatusIcon()
        }

        visibility.start()
        frontmost.start()
        presentation.start()
        refreshStatusIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        logger.info("Barwise terminating cleanly")
        performCleanShutdown()
    }

    private func performCleanShutdown() {
        overlayProbeController.closeAllOverlays()
        presentationCoordinator?.stop()
        frontmostCoordinator?.stop()
        visibilityCoordinator?.handleCleanQuit()
    }

    private func refreshStatusIcon() {
        let isPresentation = presentationCoordinator?.isPresentationActive ?? false
        let isPaused = visibilityCoordinator?.engineState.isPaused ?? false
        let isRevealed = visibilityCoordinator?.engineState.isRevealed ?? false
        let hasStall = !(visibilityCoordinator?.stallDetectedTargets.isEmpty ?? true)

        let symbolName: String
        if hasStall {
            symbolName = "exclamationmark.triangle"
        } else if isPresentation {
            symbolName = "eye.slash"
        } else if isPaused {
            symbolName = "pause.circle"
        } else if isRevealed {
            symbolName = "menubar.dock.rectangle"
        } else {
            symbolName = "menubar.rectangle"
        }

        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Barwise")
        statusItem?.button?.image = image
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let modifiers = NSEvent.modifierFlags
        // Option-click when in Inline Expand mode toggles revealing Hidden + Always Hidden directly
        if modifiers.contains(.option),
           let visibility = visibilityCoordinator,
           visibility.activeDisplayRevealMode() == .inlineExpand {
            visibility.dispatch(.clickReveal(includeAlwaysHidden: true))
            return
        }

        let menu = buildMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu(title: "Barwise")

        let health = coreBridge.health()
        let statusLine: String
        if presentationCoordinator?.isPresentationActive == true {
            statusLine = "Barwise v\(health.version) — Presentation Mode"
        } else if visibilityCoordinator?.engineState.isPaused == true {
            statusLine = "Barwise v\(health.version) — Paused"
        } else {
            statusLine = "Barwise v\(health.version) (\(health.targetArch)) — Active"
        }
        let header = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let openInspector = NSMenuItem(
            title: "Open Phase 1 Engine Inspector...",
            action: #selector(openPhase1Inspector(_:)),
            keyEquivalent: ","
        )
        openInspector.target = self
        menu.addItem(openInspector)

        let isRevealed = visibilityCoordinator?.engineState.isRevealed ?? false
        let toggleInline = NSMenuItem(
            title: isRevealed ? "Conceal Revealed Items" : "Inline Expand Hidden Items",
            action: #selector(toggleInlineExpand(_:)),
            keyEquivalent: ""
        )
        toggleInline.target = self
        menu.addItem(toggleInline)

        let revealAlways = NSMenuItem(
            title: "Inline Expand + Always Hidden (⌥)",
            action: #selector(toggleInlineExpandAlwaysHidden(_:)),
            keyEquivalent: ""
        )
        revealAlways.target = self
        menu.addItem(revealAlways)

        menu.addItem(.separator())

        let presActive = presentationCoordinator?.isManualPresentationEnabled ?? false
        let togglePres = NSMenuItem(
            title: presActive ? "Exit Presentation Mode" : "Enter Presentation Mode",
            action: #selector(togglePresentationMode(_:)),
            keyEquivalent: ""
        )
        togglePres.state = presActive ? .on : .off
        togglePres.target = self
        menu.addItem(togglePres)

        let paused = visibilityCoordinator?.engineState.isPaused ?? false
        let togglePause = NSMenuItem(
            title: paused ? "Resume Barwise" : "Pause Barwise",
            action: #selector(togglePauseBarwise(_:)),
            keyEquivalent: ""
        )
        togglePause.state = paused ? .on : .off
        togglePause.target = self
        menu.addItem(togglePause)

        if let stalled = visibilityCoordinator?.stallDetectedTargets, !stalled.isEmpty {
            let resync = NSMenuItem(
                title: "Re-sync Menu Bar (\(stalled.count) stalled)",
                action: #selector(resyncMenuBar(_:)),
                keyEquivalent: ""
            )
            resync.target = self
            menu.addItem(resync)
        }

        let restoreAll = NSMenuItem(
            title: "Restore All Menu Bar Items",
            action: #selector(restoreAllItems(_:)),
            keyEquivalent: ""
        )
        restoreAll.target = self
        menu.addItem(restoreAll)

        menu.addItem(.separator())

        // Diagnostics submenu preserving Phase 0 tools cleanly
        let diagItem = NSMenuItem(title: "Diagnostics", action: nil, keyEquivalent: "")
        let diagMenu = NSMenu(title: "Diagnostics")

        let grantFiles = NSMenuItem(
            title: "Grant 2-File Plist Access...",
            action: #selector(grantTwoFileAccess(_:)),
            keyEquivalent: ""
        )
        grantFiles.target = self
        diagMenu.addItem(grantFiles)

        let grantAX = NSMenuItem(
            title: "Check / Request Accessibility Permission",
            action: #selector(requestAccessibility(_:)),
            keyEquivalent: ""
        )
        grantAX.target = self
        diagMenu.addItem(grantAX)

        let manualResync = NSMenuItem(
            title: "Manual Re-sync MenuBarAgent",
            action: #selector(resyncMenuBar(_:)),
            keyEquivalent: ""
        )
        manualResync.target = self
        diagMenu.addItem(manualResync)

        diagMenu.addItem(.separator())

        let roundTrip = NSMenuItem(
            title: "Run UniFFI Round-Trip Check",
            action: #selector(runRoundTripCheck(_:)),
            keyEquivalent: ""
        )
        roundTrip.target = self
        diagMenu.addItem(roundTrip)

        let plistProbe = NSMenuItem(
            title: "Export Sanitized Plist Fixtures...",
            action: #selector(runPlistProbe(_:)),
            keyEquivalent: ""
        )
        plistProbe.target = self
        diagMenu.addItem(plistProbe)

        let overlayProbe = NSMenuItem(
            title: "Overlay Level Probe HUD...",
            action: #selector(toggleOverlayProbeHUD(_:)),
            keyEquivalent: ""
        )
        overlayProbe.target = self
        diagMenu.addItem(overlayProbe)

        let copyLog = NSMenuItem(
            title: "Copy Unified Log Command",
            action: #selector(copyLogCommand(_:)),
            keyEquivalent: ""
        )
        copyLog.target = self
        diagMenu.addItem(copyLog)

        diagItem.submenu = diagMenu
        menu.addItem(diagItem)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Barwise", action: #selector(quitBarwise(_:)), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    // MARK: - Actions

    @objc private func openPhase1Inspector(_ sender: Any?) {
        controlWindowController?.showOrFocus()
    }

    @objc private func toggleInlineExpand(_ sender: Any?) {
        visibilityCoordinator?.dispatch(.clickReveal(includeAlwaysHidden: false))
    }

    @objc private func toggleInlineExpandAlwaysHidden(_ sender: Any?) {
        visibilityCoordinator?.dispatch(.clickReveal(includeAlwaysHidden: true))
    }

    @objc private func togglePresentationMode(_ sender: Any?) {
        presentationCoordinator?.toggleManualPresentation()
    }

    @objc private func togglePauseBarwise(_ sender: Any?) {
        guard let visibility = visibilityCoordinator else { return }
        visibility.dispatch(.setPaused(paused: !visibility.engineState.isPaused))
    }

    @objc private func restoreAllItems(_ sender: Any?) {
        _ = visibilityCoordinator?.restoreAllAndCloseJournal(pauseAfter: true)
    }

    @objc private func resyncMenuBar(_ sender: Any?) {
        _ = visibilityCoordinator?.triggerMenuBarResync(forceManual: true)
    }

    @objc private func grantTwoFileAccess(_ sender: Any?) {
        _ = fileAccessManager.grantAllMissingInteractive()
        visibilityCoordinator?.refreshAndReconcile()
    }

    @objc private func requestAccessibility(_ sender: Any?) {
        let trusted = accessibilityBridge.isTrusted(prompt: true)
        showAlert(
            title: "Accessibility Permission",
            message: trusted
                ? "Accessibility is granted. Barwise can observe MenuBarAgent layout changes."
                : "Accessibility is not granted yet. Enable Barwise in System Settings -> Privacy & Security -> Accessibility."
        )
    }

    @objc private func runRoundTripCheck(_ sender: Any?) {
        do {
            let valid = try coreBridge.echoChecked(message: "  hello  ")
            var emptyResult = "no error reported"
            do {
                _ = try coreBridge.echoChecked(message: "   ")
            } catch let error as CoreBridgeError {
                emptyResult = error.localizedDescription
            } catch {
                emptyResult = "rejected: \(error.localizedDescription)"
            }

            let text = "Valid input returned: \"\(valid)\"\nEmpty input: \(emptyResult)"
            logger.info("UniFFI round-trip check passed: \(valid, privacy: .public)")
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

    private static func applicationSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let dir = base.appendingPathComponent("Barwise", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
