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

### M-017 — Synchronous multi-process `AXUIElement` scans and `CFPreferences` I/O on `@MainActor` froze the app for seconds
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `Accessibility`
- **Symptom:** Clicking Barwise's menu bar icon took several seconds to respond, with periodic multi-second UI freezes and unfreezes inside the macOS 27 VM.
- **Root Cause:** `visibility.onStateDidChange` synchronously invoked `allExtraMenuBarItems()` three times back-to-back on `@MainActor` (`SecondaryBarCoordinator`, `HoverClickController`, `DragDropCoordinator`), iterating all ~100+ `NSWorkspace.shared.runningApplications` (including `.prohibited` background daemons) over Mach IPC with macOS's default 6-second `AXUIElement` timeout. Additionally, clicking the anchor icon in `.barwiseBar` mode unnecessarily ran synchronous `CFPreferencesAppSynchronize` plist I/O, and uncoalesced `AXLayoutChanged` bursts + unconditional `mouseMoved` main-actor tasks compounded main-thread saturation.
- **Fix:** Moved `AXExtrasMenuBar` / `AXMenuBar` scanning onto a coalesced background `DispatchQueue` with a strict `0.15s` `AXUIElementSetMessagingTimeout`, filtered out non-UI `.prohibited` daemons unless tracked in `trackedApplications` / known system menu bar agents, served `< 0.05ms` lock-protected in-memory snapshots to `@MainActor`, fast-pathed `.barwiseBar` reveal/conceal events in `VisibilityCoordinator` to skip plist I/O, debounced `AXLayoutChanged` reconcile (`250ms`), and gated `CGEventTap` `.mouseMoved` forwarding so it has zero cost when hover/drag is inactive.
- **Prevention Rule:** Never iterate `NSWorkspace.shared.runningApplications` with `AXUIElementCopyAttributeValue` synchronously on `@MainActor`; always scan off-main with a short explicit `AXUIElementSetMessagingTimeout`, coalesce bursts, and serve cached snapshots to UI coordinators.

### M-018 — Assuming hidden macOS 27 apps drop `AXExtrasMenuBar` size to zero caused false-positive stall warnings
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `Accessibility`
- **Symptom:** After cleanly hiding `FakeItems` or `Stats` (`Patched trackedApplications: changed=1, notFound=0`), the Inspector repeatedly displayed `MenuBarAgent stall detected for: com.barwise.fakeitems, eu.exelban.Stats` and switched the menu bar icon to a warning triangle.
- **Root Cause:** On macOS 27.2.1 (`26B131`), hidden apps' own `AXExtrasMenuBar` children still report their prior on-screen `(x, y, w×h)` frames even when `MenuBarAgent` stops drawing them (`L-017`). Checking `visibleExtraMenuBarItems()` therefore produced 100% false positives.
- **Fix:** Disabled automatic AX-frame stall detection by default (`enableAXStallVerification = false`, retaining manual re-sync in Diagnostics) and filtered `isAllowed == false` apps out of `HoverClickController` and `DragDropCoordinator` visible-frame caches.
- **Prevention Rule:** Never treat an app's `AXExtrasMenuBar` non-zero frame alone as proof that `MenuBarAgent` is currently drawing its icon on macOS 27; always cross-check against `trackedApplications` (`isAllowed`).

### M-019 — Combining `.canJoinAllSpaces` and `.moveToActiveSpace` crashed Quick Search with `NSInvalidArgumentException`
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `SecondaryBar`
- **Symptom:** Pressing `⌃⌥⌘K` to open the Quick Keyboard Search palette immediately crashed Barwise on first creation.
- **Root Cause:** `SearchPaletteController.ensurePanel()` set `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .moveToActiveSpace]`, which AppKit forbids as mutually exclusive (`NSInvalidArgumentException`). Separately, `SearchCoordinator` used `Dictionary(uniqueKeysWithValues:)` which can trap if two processes share an `appID` + `itemIndex`.
- **Fix:** Removed `.moveToActiveSpace` from `collectionBehavior`, switched `BarwiseItemCatalog` item IDs to use unique `offset`, and replaced `Dictionary(uniqueKeysWithValues:)` with `Dictionary(..., uniquingKeysWith:)`.
- **Prevention Rule:** Never combine `.canJoinAllSpaces` and `.moveToActiveSpace` on any `NSWindow`/`NSPanel`, and never use `Dictionary(uniqueKeysWithValues:)` on runtime-discovered items in production code.

### M-020 — `NSEvent.addLocalMonitorForEvents` never receives `Esc` while a non-activating `NSPanel` is visible
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `SecondaryBar`
- **Symptom:** Clicking outside hid the Barwise Bar, but pressing `Esc` did nothing.
- **Root Cause:** Because Barwise Bar is a `.nonactivatingPanel` (`canBecomeKey = false`), the user's foreground app retains keyboard focus, so Barwise's local event monitor never receives `Esc`.
- **Fix:** Dynamically register a temporary Carbon `RegisterEventHotKey(kVK_Escape, 0, ...)` ONLY while Barwise Bar or a drag session is active, and immediately unregister it on conceal.
- **Prevention Rule:** Non-activating floating panels must use a transient global Carbon `kVK_Escape` hotkey (registered only while visible) rather than a local `NSEvent` monitor to support `Esc` dismissal without stealing focus or requiring Input Monitoring.

### M-021 — Conflicting `.id(index)` inside `ForEach(..., id: \.element.id)` and re-entrant `setFrame` froze Quick Search row rendering
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `SecondaryBar`
- **Symptom:** Typing `"Rec"` in Quick Keyboard Search shrank the palette to 1 row (matching only `Rectangle`), yet displayed the stale previous row 0 (`FakeItems — FakeItems Dynamic Menu`) instead of `Rectangle`.
- **Root Cause:** `SearchPaletteView` placed `.id(index)` on rows inside `ForEach(..., id: \.element.id)` inside a `LazyVStack`, overriding row identity to `0` so SwiftUI reused the old row 0 cell. Additionally, `TextField`'s binding setter synchronously called `setFrame` and `makeKeyAndOrderFront` mid-render on every keystroke.
- **Fix:** Removed `.id(index)` (using `.id(match.id)` consistently with a plain `VStack`), switched `TextField` to `$model.query` + `.onChange`, moved panel height resizing to `DispatchQueue.main.async` without re-calling `makeKeyAndOrderFront` on every keystroke, and switched `nucleo-matcher` to `CaseMatching::Ignore`.
- **Prevention Rule:** Never override `ForEach` identity with `.id(index)`, and never call `NSWindow.setFrame` or `makeKeyAndOrderFront` synchronously inside a SwiftUI `TextField` binding setter.

### M-021 — Clean macOS 27 VM SSH scripts hit `python3` CLT stub, zsh `log` builtin, and transient `ndp` NUD states
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `Build/VM`
- **Symptom:** Early `scripts/vm-verify.sh` runs failed inside the macOS 27 VM with `zsh:log:1: too many arguments`, `xcode-select: note: No developer tools were found` on `python3`, and a mid-run `ndp -an` peer-discovery miss.
- **Root Cause:** (1) Over SSH login `zsh`, bare `log` invokes zsh's `log` builtin instead of `/usr/bin/log`; (2) the clean macOS 27 VM has no Xcode Command Line Tools installed, so `/usr/bin/python3` is a stub that prompts to install CLT; (3) IPv6 Neighbor Unreachability Detection (NUD) briefly marks active peers `expired` while probing, and re-running `ndp -an` per sub-command dropped the target mid-suite.
- **Fix:** Always invoke `/usr/bin/log`, parse JSON inside the VM using stock `/usr/bin/plutil -extract <key> raw -o -` (zero CLT needed), match `bridge100` peers by MAC presence (`$2 ~ /:/ && $4 != "permanent"`), and pin `BARWISE_VM_SSH_HOST` once per `vm-verify.sh` run.
- **Prevention Rule:** VM-side SSH scripts must use only stock macOS binaries (`/usr/bin/log`, `/usr/bin/plutil`, `/usr/libexec/PlistBuddy`, `awk`, `grep`, `ditto`)—never `python3` or bare `log`—and cache the resolved `bridge100` IPv6 peer for the duration of a multi-step test run.

### M-022 — `NSScreen.visibleFrame` does not reflect native Full-Screen Spaces on macOS 27
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `Overlay`
- **Symptom:** Entering native Full-Screen in Safari left Barwise's `Split Pills` overlay visible on top of Safari's full-screen toolbar.
- **Root Cause:** `ScreenGeometryProvider` checked only `screen.frame.maxY - screen.visibleFrame.maxY < 2.0`, which still reserves the desktop menu bar band (`30–31pt`) inside native macOS Full-Screen Spaces; additionally, `activeSpaceDidChangeNotification` fires at the start of macOS's ~500ms Space zoom animation before `Window Server` finishes hiding its `layer = 24` menu bar window.
- **Fix:** Added `barwise-core::geometry::is_display_fullscreen_or_menu_hidden` checking on-screen `CGWindowListCopyWindowInfo([.optionOnScreenOnly])` for full-screen `layer = 0` app windows and absence of `Window Server`'s `layer = 24` menu bar window (excluding Barwise's own PID and `Dock`), paired with a coalesced `550ms` `BarwiseClock` settle recompute on Space/frontmost-app transitions.
- **Prevention Rule:** Never rely solely on `NSScreen.visibleFrame` for full-screen menu bar detection; always evaluate on-screen `CGWindowList` (excluding Barwise's own PID) and re-check after Space transition animations settle.

### M-023 — macOS `reduceTransparency = 1` paints an opaque `Window Server` `layer = 24` bar covering custom overlays
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `Overlay`
- **Symptom:** Selecting `Split Pills` or other menu bar presets showed no visual change on the Desktop menu bar (even though the overlay was active and became visible the instant Safari hid the menu bar).
- **Root Cause:** The macOS 27 VM had `com.apple.universalaccess` `reduceTransparency = 1` enabled. Because macOS 27 composites both the menu bar background and glyphs in a single `Window Server` `layer = 24` surface (`L-006`), enabling Reduce Transparency (or "Show menu bar background") fills `layer = 24` opaquely and covers any `layer <= 24` backdrop behind it.
- **Fix:** Updated the `Reduce Transparency` advisory in `AppearanceSettingsView` and added an actionable warning item directly inside the right-click **Menu Bar Theme** submenu with 1-click links to macOS Display Accessibility and Menu Bar System Settings (without mutating user accessibility settings silently).
- **Prevention Rule:** Surface a clear, actionable Reduce Transparency / opaque menu bar warning both in Settings and in the Theme submenu whenever `accessibilityDisplayShouldReduceTransparency` is `true`, rather than elevating overlays above `layer = 24` (which dims menu bar icons).

### M-024 — Empty menu bar space click revealed and immediately dismissed Barwise Bar on the same `leftMouseDown`
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `SecondaryBar`
- **Symptom:** With **Click Empty Menu Bar Space to Reveal** enabled (including in `Split Pills` design), clicking the empty menu bar gap appeared to do nothing.
- **Root Cause:** In `AppDelegate.handleGlobalPointerEvent`, `hoverClickController.handlePointerEvent(event)` dispatched `.clickReveal`, which synchronously showed `secondaryBarPanelController` (`isPanelVisible = true`); immediately afterward in the same `.leftMouseDown` branch, the outside-click check saw `barPanel.isPanelVisible && !overBar && !overAnchor` and called `secondaryBarCoordinator.handleOutsideClick()`, concealing the bar on the very same click. Additionally, `HoverClickController` omitted Barwise's own anchor frame and hidden LoginItem helper IDs (`menuItemLocations`) from its bounds cache, and `frontmost.onFrontmostAppChanged` did not refresh `appMenuFrames` outside Split Pills mode.
- **Fix:** Returned a `Bool` from `HoverClickController.handlePointerEvent(_:)` indicating an empty-space click was handled so `AppDelegate` skips `handleOutsideClick()` on that event; excluded live `anchorStatusItemFrame()` and hidden `menuItemLocations` helpers from empty-space hits; used `menuBarOwningApplication ?? frontmostApplication` in `AccessibilityBridge`; refreshed AX bounds on app switches when empty-space triggers are active; and made `ScreenGeometryProvider.displayGeometry(containing:)` inclusive at `y = 0`.
- **Prevention Rule:** Any pointer event handler that synchronously opens or toggles a floating panel must return a handled/consumed flag so outside-click dismissal logic in the same event dispatch pass never dismisses the panel it just opened.

### M-024 — Setup Assistant "Finish" and "Skip for Now" buttons bypassed window close and left polling active
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `SecondaryBar`
- **Symptom:** Clicking the **Finish** button on the final "Ready" step (or **Skip for Now** on Welcome) in **Barwise Setup Assistant** did nothing—the window remained open and its 1.0s live polling timer kept running.
- **Root Cause:** `GuidedOnboardingView.footerBar` invoked `model.onClose?(true)` directly, whereas `AppDelegate` wired `model.onClose` only to mark onboarding completed and refresh UI (assuming `GuidedOnboardingWindowController.close(markCompleted:)` had already ordered the window out and stopped `pollTimer`).
- **Fix:** Separated UI close intent (`model.onRequestClose`, wired internally by `GuidedOnboardingWindowController.init` to `close(markCompleted:)`) from the controller's completion notification (`model.onClose`), guarded against double close notifications, auto-stopped `pollTimer` if the window is not visible, and closed the onboarding window on clean quit.
- **Prevention Rule:** SwiftUI window views must invoke a controller-owned close request closure (never directly call an external `onDidClose` delegate callback that assumes the `NSWindow` is already dismissed).

### M-025 — Side-effecting `AccessibilityBridge.isTrusted(prompt: false)` + unconditional overlay/Settings callbacks created a runaway CPU loop while Settings was open
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `Accessibility`
- **Symptom:** Leaving the **Barwise Settings** window open caused CPU usage to rise continuously.
- **Root Cause:** Four compounding issues formed an unbounded feedback loop: (1) `AccessibilityBridge.isTrusted(prompt: false)` unconditionally called `scheduleBackgroundSnapshotRefresh()` on every read even when already trusted; (2) `performBackgroundScan` fired `onSnapshotUpdated` even when the AX snapshot had not changed; (3) `OverlayCoordinator.recompute()` unconditionally fired `onOverlaysChanged` and `onAppearanceStateChanged` (and `MenuBarOverlayController.syncOverlays()` rebuilt `hosting.rootView` + called `setFrame`/`orderFrontRegardless`) even when nothing changed; (4) `BarwiseSettingsModel.syncFromCoordinators()` called `permissionHealth.refresh()` (calling `isTrusted(prompt: false)` again!), queried `SMAppService.mainApp.status` and `NSScreen` synchronously, and unconditionally reassigned all ~25 `@Published` properties (triggering continuous SwiftUI re-renders including multiple live `.glassEffect` preview swatches in `AppearanceSettingsView`). Separately, `ScreenGeometryProvider.displayGeometry(containing:)` called `CGWindowListCopyWindowInfo` on every `.mouseMoved` event even far below the menu bar.
- **Fix:** Made steady-state `AccessibilityBridge.isTrusted(prompt: false)` strictly read-only (only scheduling scans/reattach on trust transition or prompt), diff-guarded `performBackgroundScan`, `OverlayCoordinator.recompute()`, `OverlayCoordinator.handleSystemAppearanceChanged()`, `MenuBarOverlayController.syncOverlays()`, `SecondaryBarCoordinator.syncFromVisibility()`, `SecondaryBarPanelController.syncPanel()`, `GuidedOnboardingModel.refreshLiveChecks()`, and every `@Published` property in `BarwiseSettingsModel`; coalesced Settings syncs via `scheduleSyncFromCoordinators(refreshSystemHealth:)`; switched tiny Settings theme swatches to lightweight material (`preferLightweightGlass: true`); and skipped `CGWindowListCopyWindowInfo` in `ScreenGeometryProvider.displayGeometry(containing:)` when the pointer is outside the top menu bar band.
- **Prevention Rule:** Boolean permission getters (`isTrusted(prompt: false)`) must be strictly read-only with zero background scan side effects; every coordinator callback (`onSnapshotUpdated`, `onOverlaysChanged`, `onAppearanceStateChanged`, `onPresentationChanged`) and `@Published` sync must be diff-guarded so no-op recomputes produce zero UI work.

### M-026 — Read-only UTM VirtioFS share occasionally hid freshly signed `Contents/MacOS/Barwise` from guest `ditto`
- **Date:** 2026-12-14
- **Source:** `[VM Test — macOS 27.2.1 (26B131)]`
- **Area:** `Build/VM`
- **Symptom:** Running `./scripts/deploy-vm.sh` right after `./scripts/bundle-app.sh` failed inside the VM with `ditto: /Volumes/My Shared Files/Barwise/build/Barwise.app/./Contents/MacOS/Barwise: No such file or directory` and `code object is not signed at all`, even though the 7.6 MB signed binary existed on the host.
- **Root Cause:** After `bundle-app.sh` removes/recreates `build/Barwise.app` and `codesign` rewrites the Mach-O executable, macOS's guest VirtioFS dentry cache can expose `Contents/MacOS` as empty while keeping the surrounding bundle files visible.
- **Fix:** Updated `scripts/vm-run.sh` (`deploy`) to check `[[ -f "$SHARE/Barwise.app/Contents/MacOS/Barwise" ]]` inside the VM first and automatically fall back to streaming `ditto -c -k --keepParent` over the `bridge100` SSH connection into `~/Desktop` (`ditto -x -k - ~/Desktop`).
- **Prevention Rule:** Never assume a newly re-signed `.app` binary is immediately visible over read-only VirtioFS; always verify the Mach-O binary exists on the share before copying and provide an SSH streaming fallback before `codesign --verify`.

### M-027 — Always-on `CGEventTap` triggers constant macOS 27.3 `"Accessing keyboard and mouse"` activity (and stays active while paused)
- **Date:** 2026-12-15
- **Source:** `[VM Test — macOS 27.3]` + `[Host Code Audit]`
- **Area:** `Accessibility`
- **Symptom:** On macOS 27.3, `AXVisualSupportAgent`'s menu bar Live Activity popover constantly lists `Barwise — Accessing keyboard and mouse...` even with default empty-space triggers OFF, and `DragDropCoordinator` still processes ⌘-drag-in while Barwise is Paused.
- **Root Cause:** `AppDelegate.applicationDidFinishLaunching` unconditionally installs and enables `GlobalEventTapMonitor`'s `.cgSessionEventTap` (`mouseMoved | leftMouseDown | leftMouseDragged | leftMouseUp`) and local `keyDown` monitor for the entire app lifetime; `setTrackMouseMoved(false)` only filters callbacks in Swift rather than tearing down or narrowing the tap, and neither `togglePauseBarwise` nor `PresentationMode` disables the tap.
- **Fix:** Fixed in Phase 4.3 — refactored `GlobalEventTapMonitor` to a demand-driven `EventTapPolicy` (`EventTapDemand`: `.disabled`, `.clickOnly`, `.clickAndDrag`, `.fullPointer`; `CFMachPortInvalidate` on teardown; local Esc monitor active only while Barwise Bar or drag is open), added `command_drag_to_drawer_enabled` toggle, and guarded `DragDropCoordinator` + `.quickSearch` hotkey against paused/Presentation states. Verified on macOS 27.3 (`26C62`).
- **Prevention Rule:** Never hold an active `CGEventTap` when no enabled feature requires it or while Barwise is paused; never attempt to suppress Apple's `AXVisualSupportAgent` indicator using private APIs (`M-002`).

### M-028 — Binary `AXIsProcessTrusted()` + unconditional `observedMenuBarAgentPID` masks partial macOS 27.3 `Choose Apps` grants
- **Date:** 2026-12-15
- **Source:** `[Host Code Audit — macOS 27.3 Readiness]`
- **Area:** `Accessibility`
- **Symptom:** If a user selects **Choose Apps** instead of **Override System Protections** on macOS 27.3 (omitting `MenuBarAgent` or specific menu bar apps), Barwise can report `3/3 Healthy` and `Attached live` while `AXLayoutChanged` never fires and hidden app menus silently return empty.
- **Root Cause:** `AccessibilityBridge.attachToMenuBarAgentOnMain()` logs a warning when `AXObserverAddNotification` fails (`err != .success`) yet still assigns `observedMenuBarAgentPID` and logs success; `extraMenuBarChildren(forPID:)` collapses all non-`.success` `AXError` codes to `[]`; and `PermissionHealthSnapshot` models Accessibility as a single `Bool`.
- **Fix:** Fixed in Phase 4.3 — `AccessibilityBridge.attachToMenuBarAgentOnMain()` now marks `observedMenuBarAgentPID` attached only on `.success`/`.notificationAlreadyRegistered`, records `lastObserverErrorCode` and per-PID `.apiDisabled` denials into `AccessibilityRuntimeDiagnostics`, and `PermissionHealthCoordinator` exposes tri-state `AccessibilityTrustState` (`.missing`, `.scopedPartial`, `.fullOverride`) across Onboarding, Settings, and `DiagnosticReportBuilder`.
- **Prevention Rule:** Never mark an `AXObserver` attached when `AXObserverAddNotification` returns a non-`.success` error, and never collapse permission errors (`apiDisabled`, `cannotComplete`, target denial) silently into empty UI results without updating health diagnostics.

### M-029 — Unclassified `AXVisualSupportAgent` risks empty-space misfires, Text Input misclassification, and layout mutation on macOS 27.3
- **Date:** 2026-12-15
- **Source:** `[Host Code Audit — macOS 27.3 Readiness]`
- **Area:** `MenuBar`
- **Symptom:** macOS 27.3's mandatory `com.apple.accessibility.AXVisualSupportAgent` menu bar pill/fallback icon is unknown to Barwise: excluded from `.prohibited` AX scans (causing `HoverClickController` to treat clicks/hovers on the pill as `.emptySpace`), and on live hit-test in `BarwiseItemCatalog.resolveManageableTarget` its `"keyboard"` description can match the Text Input heuristic or fall through as a manageable third-party app.
- **Root Cause:** `com.apple.accessibility.AXVisualSupportAgent` is missing from `PROTECTED_IDENTIFIERS`, `PROTECTED_POSITION_KEYS`, `knownSystemMenuBarBundles`, and `resolveManageableTarget`'s early protected guard (which also runs after `"keyboard"` substring matching).
- **Fix:** Fixed in Phase 4.3 — added `com.apple.accessibility.AXVisualSupportAgent` (plus `status:com.apple.accessibility.AXVisualSupportAgent::Item-0` and `module:BentoBox-0`) to Rust `PROTECTED_IDENTIFIERS` and `IMMUTABLE_SYSTEM_POSITION_KEYS` (keeping `PROTECTED_POSITION_KEYS = ["module:Clock"]` as the `0.0` right-edge floor), added `com.apple.accessibility.AXVisualSupportAgent` to `knownSystemMenuBarBundles`, reordered `resolveManageableTarget` protected checks ahead of `"keyboard"` substring matching, and updated `OverlayCoordinator` Split Pills to hug steady fallback icons (`<= 44pt`) while ignoring transient wide Live Activity pills.
- **Prevention Rule:** Every non-hideable macOS system menu bar indicator must be explicitly protected before substring heuristics in Swift classification and inside Rust `PROTECTED_IDENTIFIERS` / `IMMUTABLE_SYSTEM_POSITION_KEYS`, while still having its on-screen frame tracked so empty-space hit-testing never treats it as blank bar space.

### M-030 — Adding a newly protected bundle ID to `PROTECTED_IDENTIFIERS` rejected pre-existing user `layout-state.json`
- **Date:** 2026-12-15
- **Source:** `[VM Test — macOS 27.3 (26C62)]`
- **Area:** `PlistStore`
- **Symptom:** After protecting `com.apple.accessibility.AXVisualSupportAgent` in `barwise-core::layout`, launching on the upgraded macOS 27.3 VM fell back to `LayoutConfig::default()` (`WAL recovery-journal.json` stayed `CleanlyClosed`) instead of applying the user's existing hidden rules.
- **Root Cause:** Before our fix, Barwise had already allowed the user to assign `com.apple.accessibility.AXVisualSupportAgent` to `Hidden` in `layout-state.json`. On next launch, `load_layout_config()` ran strict `config.validate()`, which returned `BarwiseError::ProtectedTarget` and caused `VisibilityCoordinator` to discard the whole persisted config in favor of defaults.
- **Fix:** Added `LayoutConfig::normalize_protected_system_rules()` invoked prior to `validate()` in both `load_layout_config()` and `.barwise.json` `parse_and_validate_bundle()`, cleanly stripping stale `AXVisualSupportAgent` rules and `barwise_bar_order` entries while preserving all other user rules and keeping `save_layout_config()` / `set_section()` strict. Verified 17/17 green in the macOS 27.3 VM.
- **Prevention Rule:** Whenever expanding `PROTECTED_IDENTIFIERS` to cover a newly discovered macOS system agent, always add a lossless load/import migration hook + unit test so existing user `layout-state.json` and `.barwise.json` files never fail validation and reset to defaults.

### M-031 — Default `NSHostingController.sizingOptions` + `.fixedSize(vertical: true)` banner blew up `NavigationSplitView` vertical layout
- **Date:** 2026-12-15
- **Source:** `[VM Test — macOS 27.3 (26C62)]`
- **Area:** `SecondaryBar`
- **Symptom:** Clicking **Presentation Mode** (or **Pause** / triggering a global banner or toast) in **Barwise Settings** shifted BOTH the sidebar and detail pane upward by ~245 pt, clipping `Backup & Troubleshooting` above the traffic lights, hiding the sidebar menu & footer, pushing the `Status` section above the toolbar, and disabling `Form` scrolling.
- **Root Cause:** `BarwiseSettingsWindowController` attached `NSHostingController` with default `sizingOptions` (`[.minSize, .intrinsicContentSize, .maxSize]`) via `NSWindow(contentViewController:)` before mutating `styleMask` to `.fullSizeContentView` + `toolbarStyle = .unified`. When `hasGlobalBanner` flipped `false → true`, `PermissionInlineGate` (and `DismissibleToastRow` / `GeneralSettingsView.permissionRow`) used `Text(...).fixedSize(horizontal: false, vertical: true)` inside `detailContent`'s `VStack`. During SwiftUI's `minSize` narrow-width probe, wrapped text demanded ~500–600 pt of vertical min height on top of the form, causing `NSHostingController` to lay out an oversized `NavigationSplitView` centered inside the fixed `960×680` `NSWindow` (pushing both columns upward and expanding `Form`'s scroll viewport past its content height so scrolling disabled).
- **Fix:** Constructed `NSWindow(contentRect:styleMask:backing:defer:)` with final `styleMask` and `toolbarStyle` up-front, set `hosting.sizingOptions = []` before attaching `contentViewController`, restored/clamped the window frame post-attachment (`BarwiseSettingsWindow`, `GuidedOnboardingWindow`, `OverlayProbeController`), replaced `.frame(minWidth:minHeight:)` with `.frame(maxWidth: .infinity, maxHeight: .infinity)` on `NavigationSplitView`, replaced `.safeAreaInset(edge: .bottom)` on the sidebar with a deterministic `VStack`, and replaced `.fixedSize(horizontal: false, vertical: true)` in Settings banners/toasts/rows with `.frame(maxWidth: .infinity, alignment: .leading)` + bounded `.lineLimit(...)`.
- **Prevention Rule:** Every `NSWindow`/`NSPanel` hosting a SwiftUI view via `NSHostingController` (including titled windows with `NavigationSplitView`) must construct the window with its final `styleMask` first, set `hosting.sizingOptions = []` before attaching `contentViewController`, restore/set window size after attachment, and avoid `.fixedSize(horizontal: false, vertical: true)` on dynamic banners/toasts above scrollable `Form`s.

### M-032 — Transient reveal blindly clicked stale `L-017` pre-hide AX coordinates at `t = 0ms`, opening neighbor apps (`Stats`) instead of the clicked item (`Rectangle`)
- **Date:** 2026-12-15
- **Source:** `[VM Test — macOS 27.3 (26C62)]`
- **Area:** `Accessibility`
- **Symptom:** Clicking a hidden app (`Rectangle`) in the floating Barwise Bar moved `Rectangle` temporarily to the primary menu bar but opened a neighbor app's menu/popover (`Stats`) on the first click, re-hid `Rectangle` after 2s, and then opened `Rectangle`'s correct menu on the second click (repeating intermittently whenever visible icon widths shifted).
- **Root Cause:** Four compounding bugs: (1) On macOS 27 (`L-017`), hidden apps keep reporting their stale pre-hide `AXPosition`, so `ItemInvocationCoordinator.runTransientRevealLifecycle` read `cachedAllExtraItems` at `t = 0ms`, broke out of its wait loop immediately before `MenuBarAgent` finished laying out the revealed icon, and fired `sendHIDClick` onto whatever neighbor app (`Stats`) had shifted into that X coordinate; (2) `runTransientRevealLifecycle` never verified live pixel ownership with `AXUIElementCopyElementAtPosition` (`extraMenuBarItem(at:)`) before posting a HID click; (3) `sendHIDClick` did not tag its synthetic `CGEvent`s, allowing `GlobalEventTapMonitor` + `HoverClickController` (with Empty-Space Click enabled) to treat Barwise's own click as an empty-space reveal; (4) `locateVisibleItem` matched `itemIndex == 0` before semantic identity, colliding Control Center modules with Clock/BentoBox, and `readMirroredMenu` lacked live PID fallback, `AXShownMenuUIElement`/navigation-order lookup, and diagnostic logging.
- **Fix:** Added targeted single-app live AX queries (`liveExtraMenuBarItems`), monotonic `menuBarLayoutGeneration()`, an initial `50ms` settle beat, mandatory live `AXUIElementCopyElementAtPosition` ownership verification (hard-refusing clicks whenever another app owns that coordinate and aborting safely on timeout instead of clicking blindly), `BarwiseSyntheticEventTag` filtering in `GlobalEventTapMonitor` + `transientRevealTarget != nil` suppression in `HoverClickController`, semantic system-control matching, live PID fallback + broader `AXMenu` discovery + key equivalents + `os.Logger` diagnostics in `AccessibilityBridge.readMirroredMenu`, and below-panel menu anchoring in `SecondaryBarPanelController`.
- **Prevention Rule:** Transient reveal must NEVER read cached pre-hide `AXExtrasMenuBar` frames at `t = 0ms` or fire a blind `sendHIDClick`; always query live per-target AX coordinates after a settle beat, verify pixel ownership with `AXUIElementCopyElementAtPosition` (aborting if a different app occupies that pixel), and tag all synthetic `CGEvent`s so Barwise's own `CGEventTap` ignores them.

### M-033 — `dmgbuild` `hide_extensions = ['Barwise.app']` stamped `com.apple.FinderInfo` onto signed `.app` and broke `codesign --verify --strict`
- **Date:** 2026-12-15
- **Source:** `[Host Build]`
- **Area:** `Build/VM`
- **Symptom:** Packaging a validly signed `build/Barwise.app` into a DMG failed structural verification (`verify_dmg.py`: `Source code signature was valid, packaged signature is not`); `codesign --verify --deep --strict --verbose=4` reported `Disallowed xattr com.apple.FinderInfo found on .../Barwise.app`.
- **Root Cause:** Setting `hide_extensions = ['Barwise.app']` in `dmgbuild.settings.py` causes `dmgbuild` to write a `com.apple.FinderInfo` extended attribute directly onto the copied `.app` bundle directory on the HFS+ DMG volume, which Apple's strict code-signing and notarization rules reject as detritus. Finder already hides `.app` bundle extensions natively.
- **Fix:** Set `hide_extensions = []` in `.agents/skills/premium-macos-dmg/scripts/build_dmg.py` so `dmgbuild` leaves the signed `.app` bundle's xattrs untouched.
- **Prevention Rule:** Never apply `hide_extensions` or Finder xattr mutations to a signed `.app` bundle during DMG packaging; always run `verify_dmg.py` (which compares packaged `.app` signature against source `.app`) before signing or releasing a DMG.

### M-034 — `actions/setup-python` with `cache: 'pip'` failed without a requirements file, plus macOS runner CI hardening
- **Date:** 2026-12-15
- **Source:** `[GitHub Actions — macos-26]`
- **Area:** `Build/VM`
- **Symptom:** The `Release` workflow failed immediately at `Set up Python` with `Error: No file in /Users/runner/work/Barwise/Barwise matched to [**/requirements.txt or **/pyproject.toml]`.
- **Root Cause:** `actions/setup-python` requires an explicit dependency file (`requirements.txt`, `pyproject.toml`, or `cache-dependency-path`) whenever `cache: 'pip'` is enabled. Additionally, a full CI audit identified four macOS runner reliability hazards: Node 20 action deprecation (`checkout@v4`/`cache@v4`/`setup-python@v5`), intermittent `hdiutil: Resource busy` failures, Apple `stapler` CDN propagation lag (`Error 65`) + silent `notarytool` logs on rejection, and missing Apple `DeveloperIDG2CA.cer` intermediate chain or `codesign:` partition-list flags in ephemeral keychains.
- **Fix:** Added `scripts/requirements-dmg.txt` with `cache-dependency-path: scripts/requirements-dmg.txt`, upgraded to Node 24 action majors (`checkout@v6`, `cache@v5`, `setup-python@v6`), added `scripts/notarize-and-staple.sh` (JSON status check, automatic `notarytool log` dump on failure, 5× `stapler` retry), added 3× `hdiutil` retry in `scripts/package-dmg.sh` and `verify_dmg.py`, imported `DeveloperIDG2CA.cer` + `codesign:` partition list + `default-keychain` in `release.yml`, and piped `SPARKLE_PRIVATE_KEY` via stdin (`--ed-key-env`) so the private key never touches disk.
- **Prevention Rule:** Whenever enabling `cache: 'pip'` in GitHub Actions, always commit a pinned requirements file and set `cache-dependency-path`; wrap macOS `hdiutil` and `xcrun stapler` calls in bounded retries and inspect `notarytool log` on any non-`Accepted` result.

### M-035 — Triggering `NSMenu.popUp` on `rightMouseDown` over empty menu bar space was intermittently cancelled by `rightMouseUp`
- **Date:** 2026-12-16
- **Source:** `[Live Test — macOS 27.3 (26C62)]`
- **Area:** `SecondaryBar`
- **Symptom:** Right-clicking empty space on the top menu bar frequently failed to show Barwise's context menu on the first try, requiring 2–3 clicks.
- **Root Cause:** Three compounding issues: (1) `HoverClickController` emitted `onRequestContextMenu` on `rightMouseDown` while the menu was anchored below the cursor (`y = menuBarHeight + 2`), so releasing the mouse button (`rightMouseUp` 40–120ms later) landed outside the menu rect and caused AppKit's modal `NSMenu` tracker to cancel the menu immediately; (2) `GlobalEventTapMonitor` ran its passive `CGEventTap` on `CFRunLoopGetMain()`, exposing it to `.tapDisabledByTimeout` drops during main-thread UI stalls; (3) `HoverClickController` relied solely on background-cached `AXMenuBar` frames that could be stale right after switching apps.
- **Fix:** Capture `rightMouseDown` (and `Control+leftMouseDown`) on empty space and emit `onRequestContextMenu` on `rightMouseUp` (`leftMouseUp` for Control-click); perform a `<1ms` live `AXUIElementCopyElementAtPosition` check (`liveEmptySpaceCheck`) on deliberate menu bar clicks; host `CGEventTap` on a dedicated `.userInteractive` `CFRunLoop` thread; and remove synchronous bookmark/AX refresh from `buildMenu()` in the empty-space menu path.
- **Prevention Rule:** Always present passive-tap `NSMenu.popUp` context menus on mouse-up (never mouse-down), run passive `CGEventTap`s on a dedicated runloop thread, and use live single-point AX hit-testing on deliberate clicks.

### M-036 — Header-only `CBarwiseCoreFFI` C target failed `libtool` under Xcode 27 SwiftBuild
- **Date:** 2026-12-16
- **Source:** `[Host Build — macOS 27.3 / Xcode 27.3]`
- **Area:** `Build/VM`
- **Symptom:** `swift build` under Xcode 27's default SwiftBuild engine failed with `Build input file cannot be found: '.../CBarwiseCoreFFI.o'` when archiving `libBarwiseKit.a`.
- **Root Cause:** `macos/Sources/CBarwiseCoreFFI/` contained only `barwise_coreFFI.h` and `module.modulemap` with zero `.c` translation units, so SwiftBuild listed `CBarwiseCoreFFI.o` in `BarwiseKit.LinkFileList` without compiling one.
- **Fix:** Added a minimal `macos/Sources/CBarwiseCoreFFI/stub.c` translation unit (untouched by `scripts/build-rust.sh`, which only refreshes `*.h` and `*.modulemap`).
- **Prevention Rule:** Every SwiftPM C interop target archived into static libraries must include at least one `.c` translation unit for Xcode 27 SwiftBuild compatibility.

### M-037 — Transient-reveal selection highlight rendered as solid white box via `.template` + `At Cursor` panel chased mouse during live refresh
- **Date:** 2026-12-16
- **Source:** `[Live Test — macOS 27.3 (26C62)]`
- **Area:** `SecondaryBar`
- **Symptom:** (1) Hidden menu bar apps did not show captured menu bar graphics at startup, and after clicking `AlDente` it turned into a solid light-gray/white rectangle in Barwise Bar; (2) in `At Cursor` mode, the already-open Barwise Bar jumped to follow the cursor every 1.5s.
- **Root Cause:** (1) `visibility.start()` hid apps before the initial AX/capture pass ran, so nothing was captured on launch; when clicking an item during transient reveal, `MenuBarImageCaptureService` captured macOS's solid selection highlight rectangle (opaque border + low luminance), and `BarwiseTileView` applied `.renderingMode(.template)` to that opaque rectangle, turning every pixel into solid `templateIconTint`; (2) `SecondaryBarCoordinator.computePanelFrame` re-read `screens.currentMouseLocation()` on every `syncFromVisibility()` while open instead of locking the initial open cursor point.
- **Fix:** Added a bounded pre-hide startup capture pass (`visibility.start(deferInitialReconcile:)` + `runOneShotSnapshotScan` + `captureVisibleMenuBarItems` before initial hide and before `setSection(.hidden)`), skipped captures while `transientRevealTarget != nil`, rejected solid-border/low-variance crops in `MenuBarImageCaptureService`, restricted `.renderingMode(.template)` strictly to verified transparent-background crops (`hasTransparentBackground == true`), and locked `lockedCursorPoint` on initial Barwise Bar open until conceal.
- **Prevention Rule:** Never apply `.renderingMode(.template)` to a captured image without verifying transparent borders (`hasTransparentBackground`), never capture menu bar widgets while a transient-reveal click/selection highlight is active, and always lock the initial cursor coordinate when opening an `At Cursor` panel.

### M-038 — `SCShareableContent` empty-title `layer = 24` filter matched Barwise's own `MenuBarOverlayPanel`
- **Date:** 2026-12-16
- **Source:** `[Live Test — macOS 27.3 (26C62)]`
- **Area:** `SecondaryBar`
- **Symptom:** When a solid menu bar theme (such as `Notch Stealth Black`) was active, `MenuBarImageCaptureService` could iterate over Barwise's own `layer = 24` overlay window (`title == ""`) in addition to `Window Server`'s `"Menubar"` window (`wid=10`), overwriting clean transparent-background widget captures with opaque dark/white rectangles; additionally, Screen Recording permission for `build/Barwise.app` (signed with local `Apple Development` cert) is distinct from `/Applications/Barwise.app` (`Developer ID`) and requires macOS Quit & Reopen after toggling ON.
- **Root Cause:** `content.windows.filter { $0.windowLayer == 24 && ($0.title == "Menubar" || ($0.title ?? "").isEmpty) }` matched Barwise's own untitled `layer = 24` overlay panel, and `Enable Live Visuals…` called `CGRequestScreenCaptureAccess()` without opening System Settings → Screen & System Audio Recording or offering a Quit & Reopen button.
- **Fix:** Strictly filtered `SCShareableContent` windows to `$0.windowLayer == 24 && $0.title == "Menubar" && $0.owningApplication?.processID != ownPID`, added `onBeforeTransientClick` pre-click capture (right after verified placement and before `sendHIDClick`) so notch-overflowed items like `AlDente` get crisp unselected captures, added `os.Logger` diagnostics, and wired `SystemSettingsOpener.openScreenRecordingSettings()` + Quit & Reopen guidance in Settings → Barwise Bar.
- **Prevention Rule:** When capturing `Window Server`'s menu bar window with `ScreenCaptureKit`, always require `$0.title == "Menubar"` AND `$0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier`.

### M-039 — Pre-existing `layer = 0` background window (Windscribe) held transient reveal stuck for 120s and deadlocked `HoverClickController`, while launch `AXLayoutChanged` hid items before Pass 1 capture
- **Date:** 2026-12-16
- **Source:** `[Live Test — macOS 27.3 (26C62)]`
- **Area:** `Invocation / SecondaryBar`
- **Symptom:** (1) Clicking Windscribe VPN in Barwise Bar left Windscribe's icon stuck on the top menu bar and made Barwise unresponsive to empty-space clicks/right-clicks for 2 minutes; (2) live menu bar widgets did not appear on startup until clicking each hidden app once.
- **Root Cause:** (1) Windscribe (Qt) keeps a permanent on-screen `layer = 0`, `alpha = 1` window at `(0, 34, 350x240)` even when closed. `detect_open_popover_windows` matched it via `y <= menuBarBottomY + 48`, so `sawPopoverOpen` stayed `true` for the full `maxPopoverWatchDurationMs` (120s), and `HoverClickController` rejected all clicks whenever `visibility.transientRevealTarget != nil`; (2) `VisibilityCoordinator.start(deferInitialReconcile: true)` did not suppress `scheduleCoalescedLayoutRefresh()` (which hid all 13 apps 250ms into launch while `runOneShotSnapshotScan` was queued behind `startObservingMenuBarLayout`'s serial `scanQueue` scan), and hidden apps beyond the notch overflow weren't drawn while all 13 were simultaneously unhidden.
- **Fix:** Snapshotted pre-click baseline windows in `ItemInvocationCoordinator` (ignoring unchanged baseline windows and requiring `layer <= 0` popovers to be horizontally anchored within 240pt of `clickPoint.x`), added `AXUIElementSetMessagingTimeout` on `itemElement` in `isMenuBarItemSelected`, updated `HoverClickController` + hotkeys + status item click to cancel any active transient reveal on deliberate interaction instead of deadlocking, suppressed premature `AXLayoutChanged` reconciles during `isInitialReconcileDeferred`, moved `runOneShotSnapshotScan` to a high-priority targeted scan off `scanQueue`, and added a cancellable Pass 2 batch capture (batches of 4) for notch-overflowed running hidden apps at startup.
- **Prevention Rule:** Always diff popover-watch windows against a pre-click baseline snapshot (and ignore distant `layer <= 0` windows), never let an active transient reveal block deliberate user clicks/hotkeys on Barwise, and always gate `scheduleCoalescedLayoutRefresh()` when initial launch reconcile is deferred.

### M-040 — Cropping `Window Server`'s `"Menubar"` using per-app `AXExtrasMenuBar` frames captured wrong apps and clipped text
- **Date:** 2026-12-16
- **Source:** `[Live Test — macOS 27.3 (26C62)]`
- **Area:** `SecondaryBar / Accessibility`
- **Symptom:** Hidden items in Barwise Bar (`AlDente`, `Balance Lock`, `Amphetamine`, `WireGuard`) showed clipped slices of `Stats` (`' Kb/s`, `PU 50%`, `GPU 48`), and captured widget sizes did not scale proportionally with `iconSizePt`.
- **Root Cause:** On macOS 27, per-app `AXExtrasMenuBar` reports stale pre-reflow `AXPosition` frames when items are hidden or moved into system overflow; cropping `Window Server`'s `"Menubar"` at those stale coordinates grabbed whichever visible app (`Stats`) now occupied those pixels. In addition, Pass 2 revealed batches of 4 apps inside `84.5pt` of free notch space (causing macOS to overflow all 4), and `BarwiseTileView` did not scale `captured.widthPt` proportionally to `targetHeight / captured.heightPt`.
- **Fix:** Switched all `MenuBarImageCaptureService` frame sourcing to `AccessibilityBridge.liveMenuBarAgentDrawnItems()` (walking `com.apple.MenuBarAgent`'s live `AXWindows` tree with overflow-indicator and sibling-overlap exclusion), trimmed excess horizontal transparent padding while preserving the shared vertical menu bar baseline, scaled display width proportionally in `CapturedMenuBarItemVisual.displaySize(forIconSizePt:)`, and made startup Pass 2 batch size adapt to real measured `leftmostDrawnX - auxRight.minX`.
- **Prevention Rule:** On macOS 27+, NEVER crop `Window Server`'s `"Menubar"` using per-app `AXExtrasMenuBar` frames; ALWAYS read rendered frames strictly from `com.apple.MenuBarAgent`'s `AXWindows` tree and reject any frame overlapping the overflow indicator or another item.

### M-041 — Background `.accessory` `NSMenu.popUp(..., in: nil)` dismissed immediately on `rightMouseUp` and quit apps lingered in Barwise Bar
- **Date:** 2026-12-16
- **Source:** `[Live Test — macOS 27.3 (26C62)]`
- **Area:** `HoverClick / SecondaryBar`
- **Symptom:** (1) Right-clicking empty menu bar space caused Barwise's context menu to flash open and close immediately; (2) after quitting a hidden app (e.g. WireGuard), its icon remained in Barwise Bar and timed out on click (`no live PID`).
- **Root Cause:** (1) `DispatchQueue.main.async` ran `menu.popUp(..., in: nil)` ~0.3ms after the passive `CGEventTap` saw `rightMouseUp` (before WindowServer finished delivering the mouse-up) while `.accessory` Barwise was inactive and had no owning view/window; (2) `BarwiseItemCatalog.buildAllItems` enumerated all `trackedApplications` without filtering against live `NSWorkspace.shared.runningApplications` or observing `didTerminateApplicationNotification` / `didLaunchApplicationNotification`.
- **Fix:** Anchored empty-space `NSMenu` to a reusable 1×1 transparent `.popUpMenu` `NSPanel` after a 40ms post-`rightMouseUp` settle with `NSApp.activate(ignoringOtherApps: true)`; filtered `BarwiseItemCatalog.buildAllItems` unconditionally against `runningBundleIDs` (including helper bundles) and subscribed to `NSWorkspace` launch/terminate notifications in `AppDelegate`.
- **Prevention Rule:** Always present global-tap `NSMenu`s for `.accessory` apps after a brief post-mouseup settle (`~40ms`) with activation + an explicit `NSView`/`NSPanel` anchor, and always filter floating-bar / search items against live running processes.
