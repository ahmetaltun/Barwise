import AppKit
import BarwiseKit
import Foundation
import UniformTypeIdentifiers
import os

/// Manages one-time `NSOpenPanel` + security-scoped bookmark access for the two
/// macOS 27 menu bar plists (`M-011`, `M-013`, `M-016`, `L-001`, `L-015`).
///
/// Key macOS 27 invariants:
/// 1. `cfprefsd` flushes plist edits via atomic temp-file + `rename()`, changing the file's
///    inode and causing `URL(resolvingBookmarkData:bookmarkDataIsStale:)` to set `stale == true`.
///    We cache the resolved security-scoped `URL` in memory for the session and refresh stale
///    bookmarks in place rather than discarding them (`M-016`).
/// 2. Use native `panel.allowedContentTypes = [.propertyList]` instead of `shouldEnable`
///    delegate filtering so Powerbox never leaves `.plist` files greyed out across back-to-back
///    pickers, and clear `NSNavLastRootDirectory` before each panel so step 2 opens the right folder.
final class FileAccessManager: NSObject, FileAccessProviding, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.barwise.app", category: "file-access")
    private let lock = NSLock()
    private var cachedURLs: [MenuBarPlistTarget: (url: URL, didStartScope: Bool)] = [:]

    deinit {
        stopAllSecurityScopes()
    }

    func hasBookmark(for target: MenuBarPlistTarget) -> Bool {
        resolveURL(for: target, promptIfMissing: false) != nil
    }

    func resolveURL(for target: MenuBarPlistTarget, promptIfMissing: Bool) -> URL? {
        // 1. Fast path: reuse live session-cached URL (immune to cfprefsd inode replacement mid-session)
        lock.lock()
        let cached = cachedURLs[target]?.url
        lock.unlock()
        if let cached, target.matches(url: cached) {
            return cached
        }

        // 2. Resolve persisted bookmark, refreshing in place whenever stale == true (M-016)
        if let bookmarkData = UserDefaults.standard.data(forKey: target.bookmarkKey) {
            var stale = false
            var lastResolveError: String?

            let resolvedURL: URL?
            do {
                resolvedURL = try URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &stale
                )
            } catch {
                lastResolveError = error.localizedDescription
                do {
                    resolvedURL = try URL(
                        resolvingBookmarkData: bookmarkData,
                        options: [],
                        relativeTo: nil,
                        bookmarkDataIsStale: &stale
                    )
                    lastResolveError = nil
                } catch let fallbackError {
                    lastResolveError = "\(error.localizedDescription) | fallback: \(fallbackError.localizedDescription)"
                    resolvedURL = nil
                }
            }

            if let url = resolvedURL, target.matches(url: url) {
                cacheSessionURL(url, for: target)
                if stale {
                    logger.info("Bookmark for \(target.fileName, privacy: .public) was stale after atomic plist rewrite; refreshing in place")
                    saveBookmark(for: url, target: target)
                }
                return url
            }

            let detail = lastResolveError ?? "filename mismatch"
            logger.warning("Stored bookmark for \(target.fileName, privacy: .public) could not be resolved (\(detail, privacy: .public))")
        }

        guard promptIfMissing else {
            return nil
        }

        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                promptForURLOnMain(target: target)
            }
        }

        var selected: URL?
        DispatchQueue.main.sync {
            selected = MainActor.assumeIsolated {
                promptForURLOnMain(target: target)
            }
        }
        return selected
    }

    func clearBookmarks() {
        stopAllSecurityScopes()
        for target in MenuBarPlistTarget.allCases {
            UserDefaults.standard.removeObject(forKey: target.bookmarkKey)
        }
        logger.info("Cleared all saved plist security-scoped bookmarks")
    }

    @MainActor
    func grantInteractive(for target: MenuBarPlistTarget) -> Bool {
        promptForURLOnMain(target: target) != nil
    }

    @MainActor
    func grantAllMissingInteractive() -> [MenuBarPlistTarget: Bool] {
        var results: [MenuBarPlistTarget: Bool] = [:]
        for target in MenuBarPlistTarget.allCases {
            if let existing = resolveURL(for: target, promptIfMissing: false) {
                results[target] = target.matches(url: existing)
            } else {
                let picked = promptForURLOnMain(target: target)
                results[target] = (picked != nil)
            }
        }
        return results
    }

    @MainActor
    private func promptForURLOnMain(target: MenuBarPlistTarget) -> URL? {
        // Clear AppKit's cached last directory so back-to-back panels always navigate
        // to target.relativeDirectoryPath instead of staying in the first container folder.
        UserDefaults.standard.removeObject(forKey: "NSNavLastRootDirectory")
        UserDefaults.standard.removeObject(forKey: "NSNavLastCurrentDirectory")

        let stepPrefix = (target == .controlCenter) ? "Step 1/2" : "Step 2/2"
        let panel = NSOpenPanel()
        panel.title = "\(stepPrefix): Select \(target.fileName)"
        panel.message = "\(stepPrefix) — Select \(target.fileName)"
        panel.prompt = "Grant Access"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.allowedContentTypes = [.propertyList]

        let home = FileManager.default.homeDirectoryForCurrentUser
        // Unconditional directoryURL: TCC Data-Vault folders return EPERM to in-process
        // FileManager.fileExists, whereas Powerbox (NSOpenPanel) opens them directly (M-013).
        panel.directoryURL = home.appendingPathComponent(target.relativeDirectoryPath, isDirectory: true)

        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else {
            logger.info("User cancelled NSOpenPanel for \(target.fileName, privacy: .public)")
            return nil
        }

        guard target.matches(url: url) else {
            logger.error("Selected file \(url.lastPathComponent, privacy: .public) does not match \(target.fileName, privacy: .public)")
            let alert = NSAlert()
            alert.messageText = "Wrong File Selected"
            alert.informativeText = "Expected \(target.fileName), but you selected \(url.lastPathComponent). Please pick \(target.fileName) in ~/\(target.relativeDirectoryPath)."
            alert.alertStyle = .warning
            alert.runModal()
            return nil
        }

        cacheSessionURL(url, for: target)
        saveBookmark(for: url, target: target)
        return url
    }

    private func cacheSessionURL(_ url: URL, for target: MenuBarPlistTarget) {
        let didStart = url.startAccessingSecurityScopedResource()
        lock.lock()
        let previous = cachedURLs[target]
        cachedURLs[target] = (url: url, didStartScope: didStart)
        lock.unlock()

        if let previous, previous.didStartScope, previous.url != url {
            previous.url.stopAccessingSecurityScopedResource()
        }
    }

    private func stopAllSecurityScopes() {
        lock.lock()
        let active = cachedURLs
        cachedURLs.removeAll()
        lock.unlock()

        for (_, entry) in active where entry.didStartScope {
            entry.url.stopAccessingSecurityScopedResource()
        }
    }

    private func saveBookmark(for url: URL, target: MenuBarPlistTarget) {
        do {
            let data: Data
            do {
                data = try url.bookmarkData(
                    options: [.withSecurityScope],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            } catch {
                data = try url.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            }
            UserDefaults.standard.set(data, forKey: target.bookmarkKey)
            logger.info("Saved security-scoped bookmark for \(target.fileName, privacy: .public)")
        } catch {
            logger.error("Failed to create bookmark for \(target.fileName, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
