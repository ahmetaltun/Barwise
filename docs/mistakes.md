# Barwise — Mistakes & Pitfalls Log

A living registry of mistakes encountered during development and high-severity macOS 27 pitfalls pre-seeded from research. **Consult this file before modifying related subsystems**, and append a new entry whenever a bug, failed VM test, or wrong assumption occurs.

---

## Entry Template

```markdown
### M-XXX — Short descriptive title
- **Date:** YYYY-MM-DD
- **Source:** `[Pre-Seeded Research]` | `[Host Build]` | `[VM Test — macOS 27.x (build)]`
- **Area:** `MenuBar` | `Accessibility` | `PlistStore` | `SecondaryBar` | `Overlay` | `UniFFI` | `Build/VM`
- **Symptom:** What went wrong or broke.
- **Root Cause:** Why it happened technically.
- **Fix:** How it was resolved.
- **Prevention Rule:** Concrete check or invariant so it never recurs.
```

---

## Pre-Seeded macOS 27 Pitfalls (Do Not Repeat!)

### M-001 — Oversized `NSStatusItem` spacer is silently dropped on macOS 27
- **Date:** 2026-12-14
- **Source:** `[Pre-Seeded Research]`
- **Area:** `MenuBar`
- **Symptom:** Creating a wide spacer status item (e.g., 10,000 pt) to push icons off-screen hides nothing; `MenuBarAgent` logs `Filtering out unsupported status item`.
- **Root Cause:** macOS 27's single-window `MenuBarAgent` drops any status item whose backing width reaches half the screen width (`>= screenWidth / 2`).
- **Fix:** Do not use wide spacers for hiding; use Option A (macOS 27 system switches + layout plist).
- **Prevention Rule:** Never rely on off-screen status item pushing on macOS 27.

### M-002 — Assessment-mode hiding (`MBAssessmentModeAssertion`) breaks core OS features
- **Date:** 2026-12-14
- **Source:** `[Pre-Seeded Research]`
- **Area:** `MenuBar`
- **Symptom:** While collapsed via `MenuBarClientCore`, clicking the Clock fails to open Notification Center; Focus, Now Playing, Live Activities, and mic/camera recording capsules vanish; apps launched outside `/Applications` disappear.
- **Root Cause:** `MenuBarAgent` applies hardcoded exam/assessment-mode OS policies whenever an `origin = 1` visibility restriction is active; no allowlist flag opts out.
- **Fix:** Use System Settings switches (`trackedApplications` + `com.apple.controlcenter` keys) as our primary `VisibilityBackend`.
- **Prevention Rule:** Do not introduce `MenuBarClientCore` assessment assertions as the default backend.

### M-003 — Reading/writing macOS 27 menu bar plists without synchronizing `cfprefsd` drops new apps
- **Date:** 2026-12-14
- **Source:** `[Pre-Seeded Research]`
- **Area:** `PlistStore`
- **Symptom:** Writing an updated `trackedApplications` or `TrailingItemPreferredPositions` plist overwrites newly launched apps added by `MenuBarAgent`, making `MenuBarAgent` treat them as brand-new items.
- **Root Cause:** `CFPreferences` caches plist state in memory while `MenuBarAgent` mutates the same files asynchronously. Also, `UserDefaults(suiteName: "group.com.apple.controlcenter")` targets the wrong container without Apple's private app-group entitlement.
- **Fix:** Always access via explicit file path through `CFPreferences` and call `CFPreferencesAppSynchronize` immediately before every read-modify-write cycle.
- **Prevention Rule:** Every plist read-modify-write helper must synchronize before reading and perform minimal surgical diffs.

### M-004 — Synthesizing `trackedApplications` entries from scratch or ignoring LoginItem helpers
- **Date:** 2026-12-14
- **Source:** `[Pre-Seeded Research]`
- **Area:** `PlistStore`
- **Symptom:** Manually constructed entries are ignored/overwritten by `MenuBarAgent`; apps whose status item lives in a helper binary (`Contents/Library/LoginItems`, e.g., `*Helper` / `*Monitor`) appear unlisted when looking only at top-level bundle keys.
- **Root Cause:** `MenuBarAgent` owns entry creation and keys entries by the outer app while listing helper bundle IDs inside `menuItemLocations`.
- **Fix:** Never create `trackedApplications` entries from scratch—only toggle `isAllowed` on existing entries. Resolve items by checking the entry key first, then matching `menuItemLocations` if no direct entry exists.
- **Prevention Rule:** Rust `plist_store` unit tests must cover both direct-app entries and outer-app-plus-helper `menuItemLocations` entries, preserving all unknown fields byte-accurately.

### M-005 — Naive ad-hoc code signing invalidates Accessibility TCC grants on every rebuild
- **Date:** 2026-12-14
- **Source:** `[Pre-Seeded Research]`
- **Area:** `Build/VM`
- **Symptom:** After rebuilding and copying `Barwise.app` to the VM, System Settings still shows Barwise toggled ON in Accessibility, yet `AXIsProcessTrusted()` returns `false` until toggled off and back on.
- **Root Cause:** Plain `codesign --sign -` binds the designated requirement to the binary's CDHash, which changes on every compile.
- **Fix:** Pin the designated requirement on ad-hoc builds (`-r="designated => identifier \"com.barwise.app\""`) or sign with a stable local development certificate trusted in the VM.
- **Prevention Rule:** `scripts/bundle-app.sh` must always apply a stable designated requirement and verify it with `codesign -d -r -`.

### M-006 — Running `Barwise.app` outside `/Applications` in the macOS 27 VM
- **Date:** 2026-12-14
- **Source:** `[Pre-Seeded Research]`
- **Area:** `Build/VM`
- **Symptom:** LaunchServices resolves a different bundle path or `MenuBarAgent` fails to recognize Barwise's own status item consistently.
- **Root Cause:** `MenuBarAgent` resolves app identities via LaunchServices and expects installed apps under `/Applications`.
- **Fix:** Always install test builds to `/Applications/Barwise.app` inside the macOS 27 VM (not Desktop, Downloads, or a mounted VirtioFS folder).
- **Prevention Rule:** VM deployment instructions and scripts must copy into `/Applications/Barwise.app` before launching.

### M-007 — Relying on `event.locationInWindow` or button highlight on macOS 27 `NSStatusItem`
- **Date:** 2026-12-14
- **Source:** `[Pre-Seeded Research]`
- **Area:** `MenuBar`
- **Symptom:** Sub-controls inside an `NSStatusItem` always trigger the center control on mouse-down; right-clicks may fire the left-click action; `button.highlight(true)` shows no visual change.
- **Root Cause:** `MenuBarAgent` intercepts mouse-down and synthesizes paired mouse-down/mouse-up events at the item's center, and ignores button highlight flags.
- **Fix:** Keep Barwise's menu bar anchor icon a single clean action target, distinguish clicks/modifiers via `NSEvent.currentEvent` / `NSEvent.modifierFlags` / passive monitors, and indicate open state by swapping the SF Symbol (e.g., filled vs. outline chevron/circle).
- **Prevention Rule:** Never place multiple hit-tested buttons inside a single `NSStatusItem` on macOS 27.

### M-008 — Misidentifying transparent utility overlays or padded menu wrappers as open popovers
- **Date:** 2026-12-14
- **Source:** `[Pre-Seeded Research]`
- **Area:** `SecondaryBar`
- **Symptom:** Secondary bar fails to auto-close (or closes prematurely and re-hides an active menu) when third-party utilities keep invisible high-level helper windows or when macOS 27 reports a menu's shadow/padding wrapper frame extending above the screen top.
- **Root Cause:** Some utilities keep persistent 1×1 low-opacity (`< 0.05`) overlays at high window levels, and some menus on external displays report an on-screen wrapper window larger by a symmetric margin around an off-screen child window of the same app and level.
- **Fix:** Ignore windows with opacity `< 0.05` or size `< 4×4` pt, and normalize symmetric wrapper frames in Rust geometry logic before deciding whether a menu/popover is open.
- **Prevention Rule:** Window-classification heuristics live in testable Rust geometry functions with unit test fixtures for edge cases.

---

## Development & VM Runtime Mistakes

### M-009 — UniFFI 0.33 `uniffi-bindgen generate` fails outside `rust/` or when passed a crate `uniffi.toml` via `--config`
- **Date:** 2026-12-14
- **Source:** `[Host Build]`
- **Area:** `UniFFI`
- **Symptom:** Running `uniffi-bindgen generate --config rust/barwise-core/uniffi.toml ...` from the repo root warned about old-style flat `--config` files and failed with `cargo metadata: could not find Cargo.toml`.
- **Root Cause:** In UniFFI 0.33, `uniffi-bindgen` executes `cargo metadata` in the current working directory to auto-discover crate-level `uniffi.toml` files, and `--config` is reserved strictly for global multi-crate override files (`[defaults]`, `[crates.<name>]`).
- **Fix:** Invoke `uniffi-bindgen` from inside `rust/` (`cd "$RUST_DIR"`) and omit `--config` so `rust/barwise-core/uniffi.toml` is auto-discovered cleanly.
- **Prevention Rule:** Always run `uniffi-bindgen` with `cwd = rust/` and never pass a per-crate `uniffi.toml` to `--config`.

### M-010 — Borderless SwiftUI overlay `NSWindow` collapses invisibly without `sizingOptions = []` and post-attachment `setFrame`
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `Overlay`
- **Symptom:** Enabling the Phase 0 Overlay Level Probe at `level 25` or `level 101` logged active overlay creation, yet nothing rendered visibly on the menu bar in the macOS 27 VM.
- **Root Cause:** Assigning `window.contentViewController = NSHostingController(...)` with default `sizingOptions` resizes the window to SwiftUI's intrinsic size (collapsing `Color.clear.glassEffect(...)` to zero/tiny bounds), and updating `window.level` without calling `orderFrontRegardless()` can leave z-order stale.
- **Fix:** Use `NSPanel` (`[.borderless, .nonactivatingPanel]`), set `hosting.sizingOptions = []`, apply `.frame(maxWidth: .infinity, maxHeight: .infinity)` in SwiftUI, call `panel.setFrame(frame, display: true)` *after* attaching `contentViewController`, and re-call `orderFrontRegardless()` when changing level.
- **Prevention Rule:** Every borderless `NSHostingController` overlay/panel in Barwise must set `hosting.sizingOptions = []` and call `setFrame(_:display:)` after assigning `contentViewController`.

### M-011 — `NSOpenPanel` for `~/Library/Group Containers/` needs `showsHiddenFiles = true` and `isDirectory` resource checks
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `PlistStore`
- **Symptom:** Opening the Phase 0 two-file `NSOpenPanel` probe for `group.com.apple.controlcenter.plist` and `com.apple.MenuBar.plist` failed to let the user easily pick files; additionally, `group.com.apple.MenuBar/Library/Preferences` did not exist yet on a fresh VM (`No such file or directory`).
- **Root Cause:** `~/Library` is hidden by default unless `panel.showsHiddenFiles = true`; `url.hasDirectoryPath` is unreliable for directory URLs in `panel(_:shouldEnable:)`; and `group.com.apple.MenuBar` may be absent until items are reordered (or stored differently on 27.2.1).
- **Fix:** Set `panel.showsHiddenFiles = true`, check `resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])` in `panel(_:shouldEnable:)`, fall back to `~/Library/Group Containers` when a target folder does not exist yet, and inspect actual menu bar plist locations in the VM.
- **Prevention Rule:** All `NSOpenPanel` flows targeting `~/Library/...` must enable `showsHiddenFiles = true`, use `.isDirectoryKey` in `shouldEnable`, and handle absent directories gracefully.

### M-012 — Default `NSPanel.constrainFrameRect(_:to:)` clamps overlays below the menu bar (`y = 31`) outside `layer = 24/25`
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `Overlay`
- **Symptom:** When probing `layer = 3` or `layer = 101`, `CGWindowListCopyWindowInfo` showed Barwise's overlay shifted down to `rect=(0, 31, 1262x31)` right beneath the menu bar instead of `y = 0`.
- **Root Cause:** AppKit's default `NSWindow.constrainFrameRect(_:to:)` pushes windows below the menu bar band unless the window level is `24`/`25` or the method is overridden.
- **Fix:** Subclass `NSPanel` for overlay windows and override `constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }`.
- **Prevention Rule:** Every Barwise menu bar overlay window must use an `NSPanel` subclass that overrides `constrainFrameRect(_:to:)`.

### M-013 — Calling `FileManager.fileExists(atPath:)` before setting `NSOpenPanel.directoryURL` fails on TCC Data-Vault folders
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `PlistStore`
- **Symptom:** `NSOpenPanel` opened in `~/Library/Group Containers` instead of `.../Library/Preferences`, leaving no `.plist` files visible to select.
- **Root Cause:** Data-Vault group containers (`group.com.apple.controlcenter/Library/Preferences`, `com.apple.MenuBar/Library/Preferences`) return `EPERM` to in-process `FileManager.fileExists(atPath:)`, making it return `false` even though the folder exists and out-of-process Powerbox (`NSOpenPanel`) can open it.
- **Fix:** Set `panel.directoryURL` directly without gating on `FileManager.fileExists(atPath:)`.
- **Prevention Rule:** Never guard `NSOpenPanel.directoryURL` with `FileManager.fileExists` for protected macOS `Group Containers` paths.

### M-014 — Assumed `group.com.apple.MenuBar` instead of `com.apple.MenuBar` on macOS 27.2.1
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `PlistStore`
- **Symptom:** `~/Library/Group Containers/group.com.apple.MenuBar/Library/Preferences` failed with `No such file or directory`.
- **Root Cause:** On macOS 27.2.1 (Build 26B131), the container directory is `~/Library/Group Containers/com.apple.MenuBar` (without a `group.` prefix), whereas Control Center uses `group.com.apple.controlcenter`.
- **Fix:** Updated `MenuBarPlistTarget.menuBarLayout.relativeDirectoryPath` and docs to `Library/Group Containers/com.apple.MenuBar/Library/Preferences`.
- **Prevention Rule:** Verify all Apple container directory names empirically on the target macOS 27 VM build before locking them into Phase 1 `plist_store`.

### M-015 — Unarchived `.app` bundle transfer to UTM VM dropped `Contents/MacOS/Barwise`
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `Build/VM`
- **Symptom:** Opening `~/Desktop/Barwise.app` inside the VM failed with Finder's *"You can't open the application 'Barwise' because it may be damaged or incomplete"*, and `ls -laR` revealed an empty `Contents/MacOS/` directory.
- **Root Cause:** Dragging/copying a raw `.app` directory directly into the UTM VM silently dropped the 2.88 MB Mach-O binary during transfer/overwrite.
- **Fix:** Archive bundles into a single `.zip` (`build/Barwise-VM-Transfer.zip`) before transfer, delete any stale `~/Desktop/Barwise.app` first, and extract cleanly onto `~/Desktop` inside the VM.
- **Prevention Rule:** Always transfer `.app` bundles to the UTM VM inside a verified `.zip` archive (or via `rsync`/`ditto` over VirtioFS) and verify `codesign --verify --deep --strict ~/Desktop/Barwise.app` before launching.

### M-016 — Rejecting `stale == true` bookmarks broke plist access right after `cfprefsd` atomic writes
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `PlistStore`
- **Symptom:** After granting 2-file access and successfully patching `trackedApplications` (`changed=4, notFound=0`), subsequent reads failed within seconds with `Stored bookmark for group.com.apple.controlcenter.plist is stale or mismatched`.
- **Root Cause:** `cfprefsd` atomically rewrites plist files via temp-file + `rename()`, changing the file's inode. On the next `URL(resolvingBookmarkData:bookmarkDataIsStale:)`, macOS resolves the valid URL cleanly **but sets `stale = true`**. `FileAccessManager.resolveURL` checked `stale == false` and rejected the resolved URL instead of accepting and refreshing the bookmark.
- **Fix:** Accept any resolved `url` matching `target.matches(url:)` even when `stale == true`, immediately regenerate and re-save fresh bookmark data from `url`, and retain the active security-scoped `URL` in memory for the session.
- **Prevention Rule:** Never discard a resolved `URL` solely because `bookmarkDataIsStale == true`; always refresh the bookmark in place and keep active security-scoped URLs cached for the session.
