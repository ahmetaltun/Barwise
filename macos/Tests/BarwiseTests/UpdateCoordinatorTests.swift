import BarwiseKit
import Foundation
import Testing

@MainActor
private final class MockUpdateChecker: UpdateChecking {
    var snapshot: UpdateStatusSnapshot
    var onSnapshotChanged: ((UpdateStatusSnapshot) -> Void)?
    private(set) var checkCount = 0

    init(snapshot: UpdateStatusSnapshot) {
        self.snapshot = snapshot
    }

    func checkForUpdates() {
        checkCount += 1
    }

    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        snapshot.automaticallyChecksForUpdates = enabled
        if !enabled {
            snapshot.automaticallyDownloadsUpdates = false
        }
        onSnapshotChanged?(snapshot)
    }

    func setAutomaticallyDownloadsUpdates(_ enabled: Bool) {
        if enabled {
            snapshot.automaticallyChecksForUpdates = true
        }
        snapshot.automaticallyDownloadsUpdates = enabled
        onSnapshotChanged?(snapshot)
    }
}

@Suite("Sparkle Update Configuration & Search")
struct UpdateCoordinatorTests {
    @Test("Validator accepts HTTPS feed URL and 32-byte base64 Ed25519 public key")
    func validatorAcceptsValidConfiguration() {
        let validKey = Data(repeating: 0x42, count: 32).base64EncodedString()
        let result = UpdateConfigurationValidator.validate(
            feedURLString: "https://github.com/ahmetaltun/Barwise/releases/latest/download/appcast.xml",
            publicEDKey: validKey
        )
        #expect(result.isValid)
    }

    @Test("Validator rejects insecure HTTP feed URL, empty key, and malformed Ed25519 key")
    func validatorRejectsInvalidConfigurations() {
        let validKey = Data(repeating: 0x42, count: 32).base64EncodedString()

        let insecureFeed = UpdateConfigurationValidator.validate(
            feedURLString: "http://example.com/appcast.xml",
            publicEDKey: validKey
        )
        #expect(!insecureFeed.isValid)

        let emptyKey = UpdateConfigurationValidator.validate(
            feedURLString: "https://github.com/ahmetaltun/Barwise/releases/latest/download/appcast.xml",
            publicEDKey: ""
        )
        #expect(!emptyKey.isValid)

        let shortKey = UpdateConfigurationValidator.validate(
            feedURLString: "https://github.com/ahmetaltun/Barwise/releases/latest/download/appcast.xml",
            publicEDKey: Data(repeating: 0x01, count: 16).base64EncodedString()
        )
        #expect(!shortKey.isValid)
    }

    @Test("Settings search catalog indexes Software Updates under General pane")
    func settingsSearchFindsUpdates() {
        let results = SettingsSearchCatalog.search("sparkle updates")
        #expect(results.first?.id == "general.updates")
        #expect(results.first?.pane == .general)
    }

    @Test("MockUpdateChecker maintains coherent auto-check and auto-download state")
    @MainActor
    func updateToggleCoherence() {
        let mock = MockUpdateChecker(
            snapshot: UpdateStatusSnapshot(
                currentVersion: "1.0.0",
                currentBuild: "10000",
                feedURLString: "https://github.com/ahmetaltun/Barwise/releases/latest/download/appcast.xml",
                isConfigured: true,
                canCheckForUpdates: true,
                automaticallyChecksForUpdates: true,
                automaticallyDownloadsUpdates: true
            )
        )
        #expect(mock.snapshot.versionSummary == "v1.0.0 (10000)")

        mock.setAutomaticallyChecksForUpdates(false)
        #expect(!mock.snapshot.automaticallyChecksForUpdates)
        #expect(!mock.snapshot.automaticallyDownloadsUpdates)

        mock.setAutomaticallyDownloadsUpdates(true)
        #expect(mock.snapshot.automaticallyChecksForUpdates)
        #expect(mock.snapshot.automaticallyDownloadsUpdates)

        mock.checkForUpdates()
        #expect(mock.checkCount == 1)
    }
}
