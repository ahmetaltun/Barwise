import AppKit
import BarwiseKit
import Foundation
import OSLog
import ServiceManagement
import UniformTypeIdentifiers
import os

/// Wraps `SMAppService.mainApp` for Launch at Login (`D6`) with safe status reporting.
final class SystemLoginItemManager: LoginItemManaging, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.barwise.app", category: "login-item")

    func currentStatus() -> LoginItemStatus {
        mapStatus(SMAppService.mainApp.status)
    }

    func setEnabled(_ enabled: Bool) throws -> LoginItemStatus {
        let service = SMAppService.mainApp
        do {
            if enabled {
                try service.register()
                logger.info("Registered Barwise Launch at Login (SMAppService.mainApp)")
            } else {
                try service.unregister()
                logger.info("Unregistered Barwise Launch at Login (SMAppService.mainApp)")
            }
            return mapStatus(service.status)
        } catch {
            let status = mapStatus(service.status)
            logger.warning("SMAppService.mainApp setEnabled(\(enabled, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            if status == .requiresApproval {
                return .requiresApproval
            }
            throw error
        }
    }

    func openLoginItemsSettings() {
        DispatchQueue.main.async {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    private func mapStatus(_ raw: SMAppService.Status) -> LoginItemStatus {
        switch raw {
        case .enabled:
            return .enabled
        case .notRegistered:
            return .notRegistered
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .unavailable("Install Barwise.app cleanly to enable Launch at Login")
        @unknown default:
            return .unavailable("Unknown Login Item status")
        }
    }
}

/// `UserDefaults`-backed persistence for first-launch onboarding completion (`4.1`).
final class UserDefaultsOnboardingStore: OnboardingStateStoring, @unchecked Sendable {
    private static let key = "com.barwise.hasCompletedOnboarding.v1"

    var hasCompletedOnboarding: Bool {
        get { UserDefaults.standard.bool(forKey: Self.key) }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }
}

/// Observes macOS sleep/wake and screen lock/unlock transitions for self-healing recovery (`4.3`).
final class SystemPowerSessionObserver: PowerSessionObserving, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.barwise.app", category: "power-session")
    private let lock = NSLock()
    private var workspaceTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []

    func startObserving(
        onWillSleepOrLock: @escaping @Sendable () -> Void,
        onDidWakeOrUnlock: @escaping @Sendable () -> Void
    ) {
        stopObserving()

        let wsCenter = NSWorkspace.shared.notificationCenter
        let willSleep = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.logger.info("System will sleep; concealing active Barwise floating UI")
            onWillSleepOrLock()
        }
        let screensSleep = wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.logger.info("Displays slept; concealing active Barwise floating UI")
            onWillSleepOrLock()
        }
        let didWake = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.logger.info("System woke from sleep; scheduling self-healing recovery pass")
            onDidWakeOrUnlock()
        }
        let screensWake = wsCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.logger.info("Displays woke; scheduling self-healing recovery pass")
            onDidWakeOrUnlock()
        }

        let distCenter = DistributedNotificationCenter.default()
        let screenLocked = distCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.logger.info("Screen locked; concealing active Barwise floating UI")
            onWillSleepOrLock()
        }
        let screenUnlocked = distCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.logger.info("Screen unlocked; scheduling self-healing recovery pass")
            onDidWakeOrUnlock()
        }

        lock.lock()
        workspaceTokens = [willSleep, screensSleep, didWake, screensWake]
        distributedTokens = [screenLocked, screenUnlocked]
        lock.unlock()
    }

    func stopObserving() {
        lock.lock()
        let ws = workspaceTokens
        let dist = distributedTokens
        workspaceTokens = []
        distributedTokens = []
        lock.unlock()

        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in ws {
            wsCenter.removeObserver(token)
        }
        let distCenter = DistributedNotificationCenter.default()
        for token in dist {
            distCenter.removeObserver(token)
        }
    }
}

/// Collects recent `com.barwise.app` Unified Logs (`/usr/bin/log show --last 15m` with
/// in-process `OSLogStore` fallback) and saves a self-contained sanitized diagnostic report (`4.2`).
@MainActor
enum DiagnosticLogExporter {
    private static let logger = Logger(subsystem: "com.barwise.app", category: "diagnostics")

    struct ExportOutcome: Sendable {
        let savedFileName: String
        let logSource: String
    }

    static func collectRecentLogs() async -> (logs: String, source: String) {
        await Task.detached(priority: .userInitiated) {
            if let cliLogs = runLogShowCLI(lastWindow: "15m"), !cliLogs.isEmpty {
                return (cliLogs, "/usr/bin/log show --last 15m")
            }
            let storeLogs = readInProcessOSLogStore()
            return (storeLogs, "OSLogStore (current session fallback)")
        }.value
    }

    static func exportInteractive(
        inputBuilder: @escaping @MainActor (_ logs: String, _ logSource: String) -> DiagnosticReportInput,
        onComplete: @escaping @MainActor (Result<ExportOutcome, Error>) -> Void
    ) {
        Task { @MainActor in
            let (logs, source) = await collectRecentLogs()
            let input = inputBuilder(logs, source)
            let report = DiagnosticReportBuilder.buildReport(input)

            let stampFormatter = DateFormatter()
            stampFormatter.locale = Locale(identifier: "en_US_POSIX")
            stampFormatter.dateFormat = "yyyyMMdd-HHmmss"
            let filename = "Barwise-Diagnostics-\(stampFormatter.string(from: Date())).txt"

            let panel = NSSavePanel()
            panel.title = "Export Barwise Diagnostic Report"
            panel.message = "Save a self-contained report with sanitized paths, runtime state, and recent com.barwise.app Unified Logs."
            panel.nameFieldStringValue = filename
            panel.allowedContentTypes = [.plainText]
            panel.canCreateDirectories = true

            NSApp.activate()
            guard panel.runModal() == .OK, let destination = panel.url else {
                return
            }

            do {
                try report.write(to: destination, atomically: true, encoding: .utf8)
                logger.info("Exported diagnostic report to \(destination.lastPathComponent, privacy: .public) (source: \(source, privacy: .public))")
                onComplete(.success(ExportOutcome(savedFileName: destination.lastPathComponent, logSource: source)))
            } catch {
                logger.error("Failed to save diagnostic report: \(error.localizedDescription, privacy: .public)")
                onComplete(.failure(error))
            }
        }
    }

    nonisolated private static func runLogShowCLI(lastWindow: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = [
            "show",
            "--last", lastWindow,
            "--info",
            "--predicate", "subsystem == \"com.barwise.app\"",
            "--style", "compact",
        ]

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            return nil
        }

        // Guard against slow logd queries with a strict 6-second timeout.
        let deadline = Date().addingTimeInterval(6.0)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            return nil
        }

        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0,
              let text = String(data: data, encoding: .utf8)
        else {
            return nil
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Cap at the most recent 600 lines so diagnostic files stay crisp and readable.
        let allLines = trimmed.components(separatedBy: .newlines)
        if allLines.count > 600 {
            let tail = allLines.suffix(600)
            return "... (truncated \(allLines.count - 600) older lines)\n" + tail.joined(separator: "\n")
        }
        return trimmed
    }

    nonisolated private static func readInProcessOSLogStore() -> String {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let since = store.position(date: Date().addingTimeInterval(-900))
            let predicate = NSPredicate(format: "subsystem == %@", "com.barwise.app")
            let entries = try store.getEntries(at: since, matching: predicate)
            let formatter = ISO8601DateFormatter()
            var lines: [String] = []
            for entry in entries {
                if let logEntry = entry as? OSLogEntryLog {
                    let ts = formatter.string(from: logEntry.date)
                    lines.append("\(ts) [\(logEntry.category)] \(logEntry.composedMessage)")
                }
            }
            if lines.count > 600 {
                lines = Array(lines.suffix(600))
            }
            return lines.joined(separator: "\n")
        } catch {
            return "(Unable to query OSLogStore: \(error.localizedDescription))"
        }
    }
}
