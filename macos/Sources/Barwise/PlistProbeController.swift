import AppKit
import BarwiseKit
import Foundation
import UniformTypeIdentifiers
import os

/// Phase 0 probe: resolves security-scoped bookmarks for the two menu bar
/// plists, reads them read-only, sanitizes them, and exports a JSON fixture.
@MainActor
final class PlistProbeController: NSObject, NSOpenSavePanelDelegate {
    private let logger = Logger(subsystem: "com.barwise.app", category: "plist-probe")
    private var panelTarget: MenuBarPlistTarget?

    func runProbe() {
        var reports: [SanitizedPlistReport] = []

        for target in MenuBarPlistTarget.allCases {
            guard let url = resolveURL(for: target) else {
                logger.warning("Plist probe skipped for \(target.fileName, privacy: .public): no selection")
                continue
            }
            if let report = readAndSanitize(url: url, target: target) {
                reports.append(report)
            }
        }

        guard reports.isEmpty == false else {
            logger.warning("Plist probe produced no reports")
            showAlert(
                title: "Plist Probe",
                message: "No plists were read. Selection may have been cancelled."
            )
            return
        }

        offerSave(reports: reports)
    }

    // MARK: - Bookmark / panel resolution

    private func resolveURL(for target: MenuBarPlistTarget) -> URL? {
        if let bookmarkData = UserDefaults.standard.data(forKey: target.bookmarkKey) {
            var stale = false
            let resolvedURL =
                (try? URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &stale
                )) ?? (try? URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &stale
                ))
            if let url = resolvedURL, target.matches(url: url) {
                logger.info("Resolved bookmark for \(target.fileName, privacy: .public) (stale=\(stale, privacy: .public))")
                return url
            }
            logger.warning("Bookmark for \(target.fileName, privacy: .public) is missing or stale; asking user to select")
        }

        return promptForURL(target: target)
    }

    private func promptForURL(target: MenuBarPlistTarget) -> URL? {
        panelTarget = target

        let panel = NSOpenPanel()
        panel.title = "Select \(target.fileName)"
        panel.message = "Choose \(target.fileName) in the folder shown (Cancel to skip if absent)."
        panel.prompt = "Select"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.delegate = self

        let home = FileManager.default.homeDirectoryForCurrentUser
        // Always set directoryURL unconditionally: TCC Data-Vault folders return
        // EPERM (fileExists == false) in-process, whereas out-of-process Powerbox
        // (NSOpenPanel) can still navigate directly into them (M-013).
        panel.directoryURL = home.appendingPathComponent(target.relativeDirectoryPath, isDirectory: true)

        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else {
            logger.info("User cancelled selection for \(target.fileName, privacy: .public)")
            return nil
        }

        guard target.matches(url: url) else {
            logger.error("Selected file does not match \(target.fileName, privacy: .public)")
            return nil
        }

        do {
            let bookmarkData: Data
            do {
                bookmarkData = try url.bookmarkData(
                    options: [.withSecurityScope],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            } catch {
                bookmarkData = try url.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            }
            UserDefaults.standard.set(bookmarkData, forKey: target.bookmarkKey)
            logger.info("Saved bookmark for \(target.fileName, privacy: .public)")
        } catch {
            logger.error("Failed to create bookmark for \(target.fileName, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }

        return url
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        guard let panelTarget else { return false }
        if url.hasDirectoryPath {
            return true
        }
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
           values.isDirectory == true,
           values.isPackage != true {
            return true
        }
        return panelTarget.matches(url: url)
    }

    // MARK: - Read & sanitize

    private func readAndSanitize(url: URL, target: MenuBarPlistTarget) -> SanitizedPlistReport? {
        let didStartScope = url.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                url.stopAccessingSecurityScopedResource()
            }
        }
        if didStartScope == false {
            logger.info("Security-scoped access returned false for \(target.fileName, privacy: .public) (expected for unsandboxed direct NSOpenPanel URLs); attempting read")
        }

        // Flush any cached preferences for this file before reading (M-003).
        CFPreferencesAppSynchronize(url.path as CFString)

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            logger.error("Failed to read \(target.fileName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            showAlert(
                title: "Failed to Read \(target.fileName)",
                message: error.localizedDescription
            )
            return nil
        }

        do {
            let report = try PlistSanitizer.sanitize(data: data, target: target)
            logger.info("Sanitized \(target.fileName, privacy: .public) (\(data.count) bytes read)")
            return report
        } catch {
            logger.error("Failed to sanitize \(target.fileName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            showAlert(
                title: "Failed to Sanitize \(target.fileName)",
                message: error.localizedDescription
            )
            return nil
        }
    }

    // MARK: - Export

    private func offerSave(reports: [SanitizedPlistReport]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

        let data: Data
        do {
            data = try encoder.encode(reports)
        } catch {
            logger.error("Failed to encode sanitized reports: \(error.localizedDescription, privacy: .public)")
            return
        }

        let panel = NSSavePanel()
        panel.title = "Export Sanitized Plist Fixtures"
        panel.nameFieldStringValue = "barwise-phase0-sanitized-plists.json"
        panel.allowedContentTypes = [UTType.json]
        panel.canCreateDirectories = true

        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else {
            logger.info("User cancelled sanitized fixture export")
            return
        }

        do {
            try data.write(to: url, options: [.atomic])
            logger.info("Saved sanitized fixtures to \(url.lastPathComponent, privacy: .public)")
        } catch {
            logger.error("Failed to save sanitized fixtures: \(error.localizedDescription, privacy: .public)")
            showAlert(title: "Export Failed", message: error.localizedDescription)
        }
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
