import AppKit
import BarwiseKit
import Foundation
import os
import Sparkle

/// Concrete Sparkle 2 updater adapter for Barwise (`LSUIElement = true` non-sandboxed menu bar app).
///
/// Safety & UX invariants:
/// - Validates `SUFeedURL` (HTTPS) and `SUPublicEDKey` (32-byte Ed25519) before starting Sparkle so
///   unconfigured local development builds fail softly with an actionable Settings note.
/// - Hooks `updaterWillRelaunchApplication(_:)` to invoke Barwise's clean shutdown path (restoring
///   Barwise-hidden menu bar switches and flushing the WAL recovery journal) *before* Sparkle quits
///   and swaps the app bundle (Guard-Rail #12).
/// - Uses gentle scheduled reminders and suppresses unsolicited popups during Presentation Mode.
@MainActor
final class SparkleUpdaterController: NSObject, UpdateChecking {
    private let logger = Logger(subsystem: "com.barwise.app", category: "updates")
    private let bundle: Bundle
    private let fallbackVersion: String
    private var updaterController: SPUStandardUpdaterController?
    private var canCheckObservation: NSKeyValueObservation?
    private let configurationValidation: UpdateConfigurationValidator.ValidationResult

    var onWillRelaunchForUpdate: (() -> Void)?
    var isPresentationModeActive: (() -> Bool)?
    var onSnapshotChanged: ((UpdateStatusSnapshot) -> Void)?

    private(set) var snapshot: UpdateStatusSnapshot

    init(bundle: Bundle = .main, fallbackVersion: String) {
        self.bundle = bundle
        self.fallbackVersion = fallbackVersion

        let info = bundle.infoDictionary ?? [:]
        let feedURLString = info["SUFeedURL"] as? String
        let publicEDKey = info["SUPublicEDKey"] as? String
        let validation = UpdateConfigurationValidator.validate(
            feedURLString: feedURLString,
            publicEDKey: publicEDKey
        )
        self.configurationValidation = validation

        let currentVersion = (info["CFBundleShortVersionString"] as? String) ?? fallbackVersion
        let currentBuild = (info["CFBundleVersion"] as? String) ?? ""

        let initialNote: String? = switch validation {
        case .valid:
            nil
        case .invalid(let reason):
            reason
        }

        self.snapshot = UpdateStatusSnapshot(
            currentVersion: currentVersion,
            currentBuild: currentBuild,
            feedURLString: feedURLString,
            isConfigured: validation.isValid,
            canCheckForUpdates: false,
            automaticallyChecksForUpdates: false,
            automaticallyDownloadsUpdates: false,
            lastUpdateCheckDate: nil,
            statusNote: initialNote
        )

        super.init()

        guard validation.isValid else {
            logger.info("Sparkle updater skipped: \(initialNote ?? "unconfigured", privacy: .public)")
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: self
        )
        self.updaterController = controller

        canCheckObservation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshSnapshot()
            }
        }
        refreshSnapshot()
        logger.info("Sparkle updater initialized for \(self.snapshot.versionSummary, privacy: .public)")
    }

    func checkForUpdates() {
        guard let updaterController else {
            logger.warning("Manual update check ignored because Sparkle is not configured in Info.plist")
            return
        }
        // LSUIElement menu bar apps must explicitly activate so Sparkle's update dialog comes to front.
        NSApp.activate()
        updaterController.checkForUpdates(nil)
        refreshSnapshot()
    }

    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        guard let updater = updaterController?.updater else { return }
        updater.automaticallyChecksForUpdates = enabled
        if !enabled && updater.automaticallyDownloadsUpdates {
            updater.automaticallyDownloadsUpdates = false
        }
        refreshSnapshot()
    }

    func setAutomaticallyDownloadsUpdates(_ enabled: Bool) {
        guard let updater = updaterController?.updater else { return }
        if enabled && !updater.automaticallyChecksForUpdates {
            updater.automaticallyChecksForUpdates = true
        }
        updater.automaticallyDownloadsUpdates = enabled
        refreshSnapshot()
    }

    private func refreshSnapshot() {
        let info = bundle.infoDictionary ?? [:]
        let currentVersion = (info["CFBundleShortVersionString"] as? String) ?? fallbackVersion
        let currentBuild = (info["CFBundleVersion"] as? String) ?? ""
        let feedURLString = info["SUFeedURL"] as? String

        let next: UpdateStatusSnapshot
        if let updater = updaterController?.updater {
            next = UpdateStatusSnapshot(
                currentVersion: currentVersion,
                currentBuild: currentBuild,
                feedURLString: feedURLString,
                isConfigured: true,
                canCheckForUpdates: updater.canCheckForUpdates,
                automaticallyChecksForUpdates: updater.automaticallyChecksForUpdates,
                automaticallyDownloadsUpdates: updater.automaticallyDownloadsUpdates,
                lastUpdateCheckDate: updater.lastUpdateCheckDate,
                statusNote: nil
            )
        } else {
            let reason: String? = switch configurationValidation {
            case .valid: nil
            case .invalid(let message): message
            }
            next = UpdateStatusSnapshot(
                currentVersion: currentVersion,
                currentBuild: currentBuild,
                feedURLString: feedURLString,
                isConfigured: false,
                canCheckForUpdates: false,
                automaticallyChecksForUpdates: false,
                automaticallyDownloadsUpdates: false,
                lastUpdateCheckDate: nil,
                statusNote: reason
            )
        }

        if next != snapshot {
            snapshot = next
            onSnapshotChanged?(next)
        }
    }

    private nonisolated func runOnMainSync<T: Sendable>(_ work: @MainActor () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated(work)
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated(work)
        }
    }
}

// MARK: - SPUUpdaterDelegate

extension SparkleUpdaterController: SPUUpdaterDelegate {
    nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        runOnMainSync {
            logger.info("Sparkle will relaunch Barwise — performing clean shutdown before swap")
            onWillRelaunchForUpdate?()
        }
    }

    nonisolated func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        Task { @MainActor [weak self] in
            if let error {
                self?.logger.debug("Sparkle update cycle ended: \(error.localizedDescription, privacy: .public)")
            }
            self?.refreshSnapshot()
        }
    }
}

// MARK: - SPUStandardUserDriverDelegate

extension SparkleUpdaterController: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool {
        true
    }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        runOnMainSync {
            if isPresentationModeActive?() == true {
                logger.info("Deferring scheduled Sparkle update alert during Presentation Mode")
                return false
            }
            return true
        }
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard handleShowingUpdate else { return }
        Task { @MainActor in
            if state.userInitiated {
                NSApp.activate()
            }
        }
    }
}
