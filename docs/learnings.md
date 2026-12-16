# Barwise — Learnings & Empirical Discoveries

A curated log of technical facts, architecture insights, and verified macOS 27 UTM VM observations.

**Confidence Legend:**
- `[Research]` — Sourced from December 2026 macOS 27 engineering write-ups / open-source implementations; not yet verified in our own VM.
- `[Hypothesis]` — Proposed design assumption that needs a Phase 0/Phase N VM experiment.
- `[Verified in VM]` — Directly observed and confirmed inside our macOS 27 UTM VM (include macOS build number and date).

---

## Entry Template

```markdown
### L-XXX — Short title
- **Date:** YYYY-MM-DD
- **Confidence:** `[Research]` | `[Hypothesis]` | `[Verified in VM — macOS 27.x (build)]`
- **Area:** `MenuBar` | `Accessibility` | `PlistStore` | `SecondaryBar` | `Overlay` | `UniFFI` | `Build/VM`
- **Finding:** Concise factual observation.
- **Impact on Barwise:** How this shapes our code or UX.
```

---

## Baseline Learnings (Initial Research)

### L-001 — macOS 27 menu bar state lives in two protected group-container plists
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `PlistStore`
- **Finding:**
  1. Per-app menu bar allowlist: `~/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist` (`trackedApplications` nested binary plist `Data` containing a flat alternating `[key, entry, ...]` array with `bundle._0`, `isAllowed`, `location`, and `menuItemLocations` containing `bundle._0` or `adhocBinary._0.relative`).
  2. Menu bar item order: `~/Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar.plist` (**no `group.` prefix**; `TrailingItemPreferredPositions` dictionary mapping `"module:Clock"`, `"module:BentoBox-0"`, `"status:<bundleID>::<autosaveName>"` → `Double` distance from right edge).
  3. One-time `NSOpenPanel` selection (setting `panel.directoryURL` unconditionally with `showsHiddenFiles = true`) + saved bookmarks persist cleanly across launches without re-prompting and without Full Disk Access.
- **Impact on Barwise:** Phase 1 `barwise-core::plist_store` has a real verified schema fixture (`docs/fixtures/macos27_2_1_26B131_sanitized_plists.json`) for lossless surgical patching and property tests.

### L-002 — System menu bar controls are toggled via `com.apple.controlcenter` keys
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `PlistStore`
- **Finding:** Built-in menu extras (`WiFi`, `Bluetooth`, `AirDrop`, `FocusModes`, `ScreenMirroring`, `Display`, `Sound`, `NowPlaying`, `UserSwitcher`, `Timer`, `TimeMachine`, `VPN`) are controlled by integer values in `com.apple.controlcenter` (`currentHost`): `8` = hide, `2` = show when active, `18` = always show, missing = default. Spotlight uses `MenuItemHidden` (bool) in `com.apple.Spotlight`; Text Input uses `visible` (bool) in `com.apple.TextInputMenu`. Clock and Control Center cannot be switched off. Confirmed visually in Phase 1.5 VM testing.
- **Impact on Barwise:** We can manage system controls alongside third-party apps while storing their exact prior integer/missing state in the Rust recovery journal.

### L-003 — Hidden apps still expose live `AXExtrasMenuBar` menus
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `Accessibility`
- **Finding:** Even when an app's `isAllowed` switch is `false` (confirmed on `Rectangle` and `FakeItems` on macOS 27.2.1 `26B131`), querying its `AXExtrasMenuBar` via Accessibility still exposes its live `AXMenu` hierarchy, triggers `menuNeedsUpdate`, and accepts `AXPress` on menu items with zero top-bar flicker—except for custom popovers and SwiftUI `MenuBarExtra(.window)`, which use the transient-reveal HID click fallback.
- **Impact on Barwise:** Empirically proves flicker-free **AX Menu Mirroring** directly under the clicked Barwise Bar tile or Quick Search row on macOS 27.2.1.

### L-004 — `MenuBarAgent` emits `AXLayoutChanged` on its application element
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `Accessibility`
- **Finding:** Subscribing to `AXLayoutChanged` on `MenuBarAgent`'s application `AXUIElement` attaches cleanly on macOS 27.2.1 (`26B131`). Watching `MenuBarAgent`'s PID with `DispatchSourceProcess` empirically detected exit (`PID 1579`) within 32ms of a re-sync and automatically reattached `AXLayoutChanged` to the relaunched `MenuBarAgent` (`PID 1694`) 1.0s later.
- **Impact on Barwise:** Confirms low-CPU, event-driven menu bar observation with automatic restart recovery and zero polling timers.

### L-005 — Host Xcode 26.3 SDK compatibility with macOS 27 runtime
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `Build/VM`
- **Finding:** Compiling Swift on the host (`macOS 15.8.3`) with `Xcode 26.3` (macOS `26.2` SDK, Swift `6.2.4`) and `Rust 1.99.1` (`aarch64-apple-darwin`, UniFFI `0.33`) with `LSMinimumSystemVersion = 27.0` in `Info.plist` launches cleanly on **macOS 27.2.1 (Build 26B131)** inside UTM, renders the `NSStatusItem` anchor, logs to Unified Logging (`subsystem == "com.barwise.app"`), and executes full UniFFI round-trips (`core_version`, `core_health`, `echo_checked` + typed `BarwiseError`).
- **Impact on Barwise:** Host-build → VM-test pipeline is proven end-to-end without needing Xcode 27 on the host.

### L-006 — Per-display styling overlay window level behind `MenuBarAgent`
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `Overlay`
- **Finding:** On **macOS 27.2.1 (Build 26B131)**, `CGWindowListCopyWindowInfo` shows the menu bar (including status items) composited inside `Window Server` at **`layer = 24` (`kCGMainMenuWindowLevel`)**, `rect=(0, 0, width, 30)`—there is **no** separate `layer = 25` (`kCGStatusWindowLevel`) status-item layer:
  - `layer = 25` renders **above** menu bar icons (dimming/obscuring them).
  - `layer = 24` renders **behind** `Window Server` (`layer = 24`), keeping menu bar glyphs crisp on top; however, if macOS's opaque menu bar background ("Show menu bar background" / Reduce Transparency) is active, `Window Server (layer = 24)` covers the backdrop.
  - `layer = 3` (`floating`) and `layer = 101` (`popUpMenu`) are clamped downward to `y = 31` by default `NSWindow.constrainFrameRect(_:to:)` unless overridden in a custom `NSPanel` subclass.
  - `screen.frame.maxY - screen.visibleFrame.maxY` reported `31pt` while `Window Server`'s menu bar rect was `30pt` (1pt difference).
- **Impact on Barwise:** Phase 3's `MenuBarOverlayController` must subclass `NSPanel` overriding `constrainFrameRect(_:to:)` to allow placing backdrops at `y = 0` at `layer <= 24`, target `layer = 24` (behind `Window Server`) or `layer = 23` (to verify with transparent menu bar enabled), and match the exact menu bar height cleanly.

### L-007 — Pure SwiftPM + `scripts/bundle-app.sh` vs. XcodeGen
- **Date:** 2026-12-14
- **Confidence:** `[Research]`
- **Area:** `Build/VM`
- **Finding:** Pure SwiftPM (`Package.swift`) paired with a deterministic `scripts/bundle-app.sh` eliminates external generator dependencies (`xcodegen`), avoids `.xcodeproj` merge conflicts, integrates cleanly with UniFFI static libraries via a C module target, and makes host `swift build` / `swift test` + stable `codesign` completely scriptable.
- **Impact on Barwise:** Selected as Barwise's official build architecture (recorded in ADR-005).

### L-008 — Empty menu bar space hover/click on macOS 27 requires cached AX bounds and a permission latch
- **Date:** 2026-12-14
- **Confidence:** `[Research]`
- **Area:** `Accessibility`
- **Finding:** macOS 27 provides no system hover/empty-bar-click API, and `.itemsOnly` window lists are empty. Reliable detection uses a passive `CGEventTap` checked against an `AXExtrasMenuBar` bounds cache (rebuilt on `AXLayoutChanged`), excluding frontmost app menus, status items, the notch, and full-screen hidden bars—paired with a hover/click permission latch (`hoverAllowed`) so click-reveal and hover-reveal never conflict.
- **Impact on Barwise:** The hover/click latch state machine lives in Rust (`barwise-core::state`) so it is 100% deterministically unit- and property-tested on the host; empty-space toggles default OFF.

### L-009 — Two-way ⌘-drag on macOS 27 needs a drop panel and custom drag-out tracking
- **Date:** 2026-12-14
- **Confidence:** `[Research]`
- **Area:** `MenuBar`
- **Finding:** During a ⌘-drag, `MenuBarAgent` slides status items aside (moving the anchor icon itself), so drops must target a panel hanging below the anchor icon (and wait ~50ms after release before flipping `isAllowed = false`). Dragging an item *out* of the secondary bar back to the menu bar must use custom pointer tracking rather than `NSDraggingSession`, because holding a native drag session over the top screen edge triggers Mission Control.
- **Impact on Barwise:** Directly shapes `DragDropCoordinator` (dual `Hidden` / `Always Hidden` drop pills on drag-in + custom pointer tracker on drag-out).

### L-010 — `nucleo-matcher` provides ultra-fast, lightweight Rust fuzzy search
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `Search`
- **Finding:** `nucleo-matcher` (`0.3.1`, `CaseMatching::Ignore`) ranks hundreds of menu bar items in sub-millisecond time locally and pairs cleanly with UniFFI match-index highlights in `SearchPaletteController` (`⌃⌥⌘K`).
- **Impact on Barwise:** Verified end-to-end in `barwise-core::search` powering Quick Keyboard Search (`D1`) with zero external runtime overhead.

### L-011 — SwiftPM `.macOS(.v15)` + `BarwiseKit` keeps host `swift test` native on macOS 15.8.3
- **Date:** 2026-12-14
- **Confidence:** `[Verified on Host — macOS 15.8.3 / Xcode 26.3]`
- **Area:** `Build/VM`
- **Finding:** Declaring `platforms: [.macOS(.v15)]` in `macos/Package.swift` allows `swift test --arch arm64` (`BarwiseTests` against `BarwiseKit` + `libbarwise_core.a`) to execute natively on the `macOS 15.8.3` host in < 1s, while `Xcode 26.3` (SDK `26.2`) compiles `@available(macOS 26.0, *)` Liquid Glass views and `Barwise.app/Contents/Info.plist` enforces `LSMinimumSystemVersion = 27.0`.
- **Impact on Barwise:** Enables the full Tier 1 + Tier 2 `./scripts/test-all.sh` gate in ~5–6s without blocking on the macOS 27 VM.

### L-012 — UniFFI 0.33 emits Swift 6 `Sendable` bindings cleanly with `macro-scaffolding`
- **Date:** 2026-12-14
- **Confidence:** `[Verified on Host — Rust 1.99.1 / Swift 6.2.4]`
- **Area:** `UniFFI`
- **Finding:** `uniffi = "0.33"` uses `features = ["macro-scaffolding"]` (no `proc-macro` feature) and generates `#if compiler(>=6) extension ...: Sendable {}` conformances that compile with zero warnings under Swift 6 strict concurrency. Using `#![deny(unsafe_code)]` at `lib.rs` (for UniFFI macro glue) and `#![forbid(unsafe_code)]` + `deny(clippy::unwrap_used, clippy::expect_used)` per domain module enforces zero-unsafe domain logic cleanly.
- **Impact on Barwise:** Keeps `BarwiseCoreBindings` in pure Swift 6 mode with zero FFI drift via the workspace-pinned `rust/uniffi-bindgen` binary.

### L-013 — Real macOS 27.2.1 `TrailingItemPreferredPositions` & `trackedApplications` edge cases
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `PlistStore`
- **Finding:** Captured sanitized plists from macOS 27.2.1 (26B131) revealed four critical Phase 1 invariants:
  1. **Multi-item apps share one `trackedApplications` switch:** e.g. `com.thirdparty.app-03` has 6 distinct `TrailingItemPreferredPositions` keys (`CPU_mini`, `Disk_mini`, `GPU_mini`, `Network_speed`, `RAM_mini`, `Sensors_mini`) backed by one `isAllowed` entry.
  2. **Position ties exist in real plists:** two different items (`app-02::Item-0` and `app-03::Network_speed`) both held `210.5`, so the midpoint solver must handle equal neighbor values cleanly (perturbing/re-spacing safely instead of producing colliding midpoints).
  3. **Known system keys:** `module:Clock` (`0.0`), `module:BentoBox-0` (Control Center, `117.5`), `status:com.apple.campo::Item-0` (Spotlight, `143.5`), `status:com.apple.TextInputMenuAgent::Item-0` (Text Input, `175.5`).
  4. **Running outside `/Applications` changes identity:** launching `Barwise.app` from Desktop recorded `adhocBinary._0.relative` inside `menuItemLocations` and keyed `TrailingItemPreferredPositions` by process name (`status:Barwise::Item-0`) rather than bundle ID (`status:com.barwise.app::Item-0`).
- **Impact on Barwise:** Directly guides Phase 1 `barwise-core::layout` (bundle-grouped visibility vs. per-item ordering, tie-safe midpoint solver) and confirms our `adhocBinary` + `status:Barwise::Item-0` protection works when the user tests directly from `~/Desktop/Barwise.app` in the VM.

### L-014 — User VM Testing Workflow: `~/Desktop` (not `/Applications`)
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — User Preference]`
- **Area:** `Build/VM`
- **Finding:** During UTM macOS 27 VM testing, the user keeps and runs `Barwise.app` and `FakeItems.app` directly on `~/Desktop` inside the VM rather than installing them into `/Applications`.
- **Impact on Barwise:** All VM diagnostic, launch, signing, and verification commands must target `~/Desktop/Barwise.app` and `~/Desktop/FakeItems.app`, and Barwise must continue handling `adhocBinary` `menuItemLocations` and `status:<ProcessName>::Item-0` keys seamlessly.

### L-015 — `cfprefsd` atomic plist rewrites mark file bookmarks `stale == true` on macOS 27.2.1
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `PlistStore`
- **Finding:** Live Phase 1 VM testing confirmed `SystemSwitchVisibilityBackend` successfully patched `trackedApplications` (`changed=4, notFound=0` and `changed=1, notFound=0`) via `CFPreferencesSetAppValue` + `CFPreferencesAppSynchronize`. Immediately after `cfprefsd` flushed the plist to disk via atomic rename (new inode), `URL(resolvingBookmarkData:bookmarkDataIsStale:)` still resolved the URL but set `bookmarkDataIsStale = true`.
- **Impact on Barwise:** `FileAccessManager` must accept resolved URLs when `stale == true`, immediately re-save fresh bookmark data, and keep session-cached security-scoped URLs alive.

### L-016 — Phase 1 Option A hiding, cursor-free ordering, and WAL crash recovery verified end-to-end on macOS 27.2.1
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `MenuBar`
- **Finding:** On macOS 27.2.1 (`26B131`), patching `trackedApplications` via `barwise-core::plist_store` + `CFPreferencesSetAppValue` + `CFPreferencesAppSynchronize` hides and reveals `FakeItems` (all 4 icons) and other apps **immediately on its own without restarting `MenuBarAgent`**. System controls (`com.apple.controlcenter` / Spotlight / TextInput), cursor-free midpoint reordering (`TrailingItemPreferredPositions`), Show While Frontmost (500ms dwell), Inline Expand (`⌥`-click Always Hidden), Presentation Mode, Clean Quit restoration, and `kill -9` WAL crash recovery all verified visually with Clock → Notification Center and Focus intact. Using `panel.allowedContentTypes = [.propertyList]` and clearing `NSNavLastRootDirectory` eliminated Powerbox greyed-out `.plist` selection bugs across back-to-back pickers.
- **Impact on Barwise:** Phase 1 core architecture (ADR-001, ADR-006, ADR-010) is empirically proven on macOS 27.2.1, unblocking Phase 2 (`Barwise Bar`, AX Menu Mirroring, ⌘-Drag, Quick Search).

### L-017 — Hidden apps retain stale on-screen `AXExtrasMenuBar` frames on macOS 27.2.1
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `Accessibility`
- **Finding:** Even after `MenuBarAgent` visually hides an app via `trackedApplications` (`isAllowed = false`), querying that app's own `AXExtrasMenuBar` `AXMenuBarItem` children still returns their previous on-screen `AXPosition` and `AXSize` (e.g., `com.barwise.fakeitems#0=(749,3,33x24)`, `eu.exelban.Stats#0=(906,3,57x24)`).
- **Impact on Barwise:** (1) `AXExtrasMenuBar` geometry cannot be used as a `MenuBarAgent` stall detector (disabled by default; manual re-sync stays in Diagnostics). (2) `HoverClickController` (empty-space bounds cache) and `DragDropCoordinator` (visible menu bar drag slots) must filter out apps whose `isAllowed == false` in `trackedApplications` so hidden apps' stale AX frames do not occupy empty menu bar space.

### L-018 — Phase 2 VM verification summary (macOS 27.2.1 Build 26B131)
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `SecondaryBar`
- **Finding:** Verified end-to-end inside the macOS 27.2.1 VM across `FakeItems`, `Stats`, `Rectangle`, and `Spotlight`:
  1. Single-row Liquid Glass Barwise Bar opens instantaneously once AX scans run off-main (`0.15s` timeout, background snapshot cache) and `.barwiseBar` clicks fast-path past `CFPreferences` I/O (`M-017`).
  2. Transient Carbon `kVK_Escape` registration while Barwise Bar is open enables zero-focus-theft `Esc` dismissal (`M-020`), and Carbon global hotkeys (`⌃⌥B`, `⌃⌥⇧B`, `⌃⌥⌘K`, `⌃⌥P`) work with zero Input Monitoring permission (`⌃⌥K` conflicted with window tiling apps like Rectangle).
  3. Live `AXUIElementCopyElementAtPosition` resolves system controls (`Spotlight`, Control Center modules) during `⌘`-drag-in, custom pointer tracking handles both in-bar reordering (`barwise_bar_order`) and drag-out midpoint restoration without triggering Mission Control, and Quick Keyboard Search (`nucleo-matcher`) invokes hidden apps' native menus via zero-flicker AX Menu Mirroring.
- **Impact on Barwise:** Phase 2 (`2.1`–`2.6`) is empirically verified on macOS 27.2.1, unblocking Phase 3 (Menu Bar Visual Customization, 6 Presets & `.barwise.json` Export/Import).

### L-018 — Direct host-to-VM deploy & testing via Dual-NIC SSH (`bridge100` IPv6 link-local) + Read-Only VirtioFS Share
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `Build/VM`
- **Finding:** Giving the macOS 27 UTM VM two NICs (NIC 1 = Bridged for internet, NIC 2 = Shared/Host-Only on `bridge100`) paired with the read-only VirtioFS shared folder (`/Volumes/My Shared Files/Barwise`) and passwordless SSH (`~/.ssh/barwise_vm_ed25519`) enables full host-driven VM deployment, GUI app launch (`open ~/Desktop/Barwise.app`), and live Unified Log collection with zero network file copies. Key quirks verified empirically: (1) Host-to-bridged-guest traffic over Wi-Fi (`en0`) times out, while `bridge100` IPv6 link-local (`fe80::...%bridge100`, auto-discovered via `ndp -an`) works reliably even when host VPN/Firewall blocks IPv4 `bootpd` DHCP; (2) Over SSH login `zsh`, bare `log` invokes zsh's `log` builtin (`zsh:log:1: too many arguments`)—always call `/usr/bin/log`.
- **Impact on Barwise:** `scripts/vm-run.sh` (`deploy`, `logs`, `status`, `restart`, `quit`, `crash`, `exec`), `scripts/vm-verify.sh` (16-check automated runtime suite covering codesign, launch, AX/hotkey/CGEventTap logs, JSON state, live `MenuBarAgent` restart recovery, `SIGTERM` clean quit, and `SIGKILL` WAL crash recovery — verified 16/16 green in 18s), and `scripts/deploy-vm.sh` now automate the entire build → VM `~/Desktop` deploy → runtime verification loop directly from the host.

### L-019 — Phase 3 overlays (`layer = 24`), Full-Screen Space auto-hide & Reduce Transparency invariant
- **Date:** 2026-12-14
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `Overlay`
- **Finding:** Empirically verified Phase 3 end-to-end inside the macOS 27.2.1 (`26B131`) UTM VM:
  1. Click-through `UnconstrainedOverlayPanel` backdrops at `layer = 24` (`MAIN_MENU_BAR_LAYER`) render Liquid Glass `.glassEffect()`, solid fills, gradients, borders, shadows, and AX content-hugging Split Pills (`rects=[(6,2 396x27),(924,2 332x27)]`) cleanly **behind** crisp white/dark menu bar glyphs once `Reduce transparency` (`com.apple.universalaccess`) and macOS's opaque menu bar background are OFF.
  2. When `reduceTransparency = 1` is active, `Window Server` draws an opaque `layer = 24` strip covering custom backdrops (`M-023`); Barwise surfaces a direct warning and 1-click System Settings links without mutating OS settings.
  3. Because `NSScreen.visibleFrame` does not reflect native Full-Screen Spaces (`M-022`), evaluating on-screen `CGWindowList` in Rust (`is_display_fullscreen_or_menu_hidden`, excluding Barwise's own PID and `Dock`) paired with a `550ms` post-Space-animation settle recompute reliably auto-hides overlays in Safari full-screen and restores them cleanly on Desktop exit.
- **Impact on Barwise:** Phase 3 (`3.1`–`3.3`) is empirically verified on macOS 27.2.1, and the vertical-sidebar **Barwise Settings** window establishes the foundation for Phase 4 (Onboarding, Layout Editor polish, Launch at Login, and v1 release hardening).

### L-020 — Per-host `NSStatusItemSpacing` & `NSStatusItemSelectionPadding` on macOS 27.2.1 (`26B131`)
- **Date:** 2026-12-15
- **Confidence:** `[Verified in VM — macOS 27.2.1 (26B131)]`
- **Area:** `MenuBar`
- **Finding:** On macOS 27.2.1 (`26B131`), writing, reading back, and deleting `NSStatusItemSpacing` and `NSStatusItemSelectionPadding` in `kCFPreferencesAnyApplication` (`kCFPreferencesCurrentUser` + `kCFPreferencesCurrentHost`, `ByHost/.GlobalPreferences`) works cleanly across `0..=32 pt` with zero extra permissions (`Accessibility`, `FDA`, or `NSOpenPanel` not needed). Because macOS reads these keys when apps next launch (or after Log Out & Log Back In), spacing must **not** be reverted inside `handleCleanQuit` (otherwise logging out to apply spacing would undo the change).
- **Impact on Barwise:** Implemented `barwise-core::spacing` with a dedicated atomic first-write-wins `spacing-baseline.json` (preserving exact pre-Barwise `currentHost` values including `unset`), `MenuBarSpacingCoordinator`, `SystemMenuBarSpacingBackend` (with post-write read-back verification + read-only `anyHost` shadow detection), and a single-preview **Appearance → Menu Bar Item Spacing** selector (`Tiny`, `Small`, `Normal`, `Wide`, `Custom`).

### L-021 — macOS 27.3 introduces `System & App Protection Override` and persistent `AXVisualSupportAgent` indicator
- **Date:** 2026-12-15
- **Confidence:** `[Verified in VM — macOS 27.3]` (UI dialogs, menu bar pill, and popover directly observed in user's upgraded 27.3 system) + `[Research]` (Apple Developer News `oqng0zjk`, Apple Support `HT149699`, RC/final Live Activity toggle & `kAXTrustedCheckOptionTargetBundleIdentifier` details)
- **Area:** `Accessibility`
- **Finding:**
  1. macOS 27.3 splits *Device Control and Data Access* into **Accessibility** (entitled assistive tech only) and **System & App Protection Override** (all other AX/`CGEventTap` utilities, including Barwise and Rectangle).
  2. New grants use `+ → Recently Requested → Choose Apps / Override System Protections`; choosing *Override System Protections* requires clicking 5 red **OK** disclosure cards + admin auth, and marks the app with a red `!` badge (*Control your entire Mac and all apps*). Pre-existing grants survive the upgrade.
  3. Whenever a privileged app runs AX queries or holds an active `CGEventTap`, `com.apple.accessibility.AXVisualSupportAgent` displays a blue Live Activity pill with an active-app count in the menu bar (clicking opens a popover listing recent activity—e.g. `Barwise: Accessing keyboard and mouse...`). Disabling the per-app **Live Activities** toggle under `(i)` for all active apps switches the pill to a smaller permanent monochrome fallback menu bar icon; Apple blocked beta Terminal `defaults` workarounds in RC/final.
  4. Barwise's existing two-file `NSOpenPanel` design (`L-001`) completely avoids macOS 27.3's equally heavy **Full Disk Access** multi-card dialog.
- **Impact on Barwise:** Onboarding, Settings banners, diagnostics, and `README.md` must branch on macOS `>= 27.3` to guide users calmly through *System & App Protection Override* and Apple's official `(i) → Live Activities` option—without ever bypassing Apple's transparency indicator via private APIs.

### L-022 — Codebase audit for macOS 27.3+ surfaced 5 structural gaps to harden
- **Date:** 2026-12-15
- **Confidence:** `[Verified on Host — Static Code Audit]`
- **Area:** `Accessibility`
- **Finding:** A full audit across `macos/`, `rust/`, `scripts/`, and `README.md` identified 5 concrete gaps for macOS 27.3+:
  1. **Always-on `CGEventTap`:** `GlobalEventTapMonitor` unconditionally installs and enables a `.cgSessionEventTap` (`mouseMoved | leftMouseDown | leftMouseDragged | leftMouseUp`) plus a local `keyDown` monitor at launch, even with default triggers OFF and even while Paused or in Presentation Mode—directly causing `AXVisualSupportAgent` to report *"Accessing keyboard and mouse..."* continuously. (`DragDropCoordinator.handleGlobalEvent` also lacks a paused/presentation guard.)
  2. **Binary trust hides partial (`Choose Apps`) grants:** `AccessibilityBridge`, `PermissionHealthCoordinator`, and `GuidedOnboardingWindow` model trust as a single `Bool`; `attachToMenuBarAgentOnMain()` still sets `observedMenuBarAgentPID` and logs success even when `AXObserverAddNotification` fails; per-PID `AXError` failures are silently dropped as `[]`.
  3. **Unclassified `AXVisualSupportAgent`:** `com.apple.accessibility.AXVisualSupportAgent` is absent from `PROTECTED_IDENTIFIERS`, `PROTECTED_POSITION_KEYS`, `knownSystemMenuBarBundles`, and `BarwiseItemCatalog.resolveManageableTarget`—creating risks of empty-space click/hover misclassification on the pill, `"keyboard"` substring misclassification as Text Input, or solver/Split Pill distortion.
  4. **No structured OS version helper:** Zero `operatingSystemVersion` checks exist in `BarwiseKit`/`Barwise` to adapt 27.3+ onboarding copy and Settings deep-links while preserving 27.0–27.2 compatibility.
  5. **Signing identity fallback fragility:** `scripts/bundle-app.sh` falls back to the first `Apple Development:` identity without explicit `--requirements` pinning or cross-build DR assertion, risking accidental invalidation of 27.3 System & App Protection Override grants on rebuild.
- **Impact on Barwise:** Defines the scoped **Phase 4.3 — macOS 27.3+ Compatibility & Best-Practices Hardening** plan before final v1 release verification.

### L-023 — Empirical macOS 27.3 (`26C62`) telemetry, `AXVisualSupportAgent` keys & 17/17 VM verification
- **Date:** 2026-12-15
- **Confidence:** `[Verified in VM — macOS 27.3 (26C62)]`
- **Area:** `Accessibility`
- **Finding:**
  1. `com.apple.accessibility.AXVisualSupportAgent` runs with `activationPolicy == .accessory` (`policy = 1`, `LSUIElement = true`, `CFBundleDisplayName = "Accessibility Services"`, `NSLiveActivityDisplayName = "System & App Protection Override"`), is **absent** from `trackedApplications`, and registers `"status:com.apple.accessibility.AXVisualSupportAgent::Item-0"` in `com.apple.MenuBar.plist` `TrailingItemPreferredPositions`.
  2. `SecurityPrivacyExtension.appex` retains `Privacy_Accessibility` for *System & App Protection Override* and adds `Privacy_AccessibilityApps` for entitled assistive-only apps (`com.apple.accessibility.api`).
  3. UTM's Shared/Host-Only NIC can come up on `bridge101` (not only `bridge100`) after OS upgrades/reboots; auto-scanning `bridge10*` interfaces in `scripts/vm-run.sh` keeps host→VM SSH discovery resilient.
  4. Real pre-27.3 `layout-state.json` on the upgraded VM already contained a stale `Hidden` rule for `com.apple.accessibility.AXVisualSupportAgent`; adding `normalize_protected_system_rules()` in `load_layout_config` and `.barwise.json` import migrated it losslessly without dropping any user rules.
  5. Full `./scripts/vm-verify.sh` passed **17/17** on macOS 27.3 (`26C62`) with zero Error/Fault logs, preserved System & App Protection Override grant across release rebuilds, narrow demand-driven `CGEventTap` (`Click & Drag`, zero `mouseMoved`), `MenuBarAgent` restart auto-reattach, `SIGTERM` clean quit, and `SIGKILL` WAL crash recovery.
- **Impact on Barwise:** Phase 4.3 macOS 27.3+ hardening is verified end-to-end on real macOS 27.3 (`26C62`) with 75 Rust tests + 60 Swift tests + 17/17 VM checks green.

### L-024 — Transient reveal requires live per-PID AX polling + `AXUIElementCopyElementAtPosition` ownership verification + tagged synthetic `CGEvent`s
- **Date:** 2026-12-15
- **Confidence:** `[Verified in VM — macOS 27.3 (26C62)]`
- **Area:** `Accessibility`
- **Finding:** Because hidden macOS 27 apps can retain stale on-screen `AXExtrasMenuBar` frames (`L-017`), reading the background AX snapshot right after `beginTransientReveal` can return a stale coordinate occupied by a neighboring visible app (e.g., `Stats`). Live VM logs (`22:06:36–22:07:54`) confirmed that after switching to a `50ms` settle beat + targeted single-app live AX polling + `AXUIElementCopyElementAtPosition` ownership verification + tagged synthetic `CGEvent`s (`0x4257_4953`), every click (`Rectangle`, `FakeItems Popover/Window`, `Spotlight`, `Text Input`) verified and hit the exact target in `50ms` on the first try.
- **Impact on Barwise:** Permanently eliminates wrong-app transient-reveal clicks (`M-032`) and prevents Barwise's synthetic HID clicks from re-triggering empty-space clicks.

### L-025 — macOS 27.2+ SDK apps remove `AXExtrasMenuBar` items while hidden (`isAllowed = false`), and temporary left-edge `TrailingItemPreferredPositions` patching keeps transient reveals tidy
- **Date:** 2026-12-15
- **Confidence:** `[Verified in VM — macOS 27.3 (26C62)]` (AX tear-down observed in live logs; temporary left-edge positioning unit-tested & deployed to VM)
- **Area:** `MenuBar`
- **Finding:** On macOS 27.3 (`26C62`), apps linked against the macOS 27.2 SDK (`Rectangle 2.0.5`) expose zero `AXExtrasMenuBar` children while `isAllowed == false` (`AXExtrasMenuBar item not found`), then immediately expose their item at `50ms` once `isAllowed = true`; whereas apps linked against macOS 26.2 SDK (`FakeItems`) keep their `AXExtrasMenuBar` `AXMenu` readable while hidden (zero-flicker mirroring works for Static and Dynamic menus). Additionally, patching a hidden item's `TrailingItemPreferredPositions` to `maxOtherPos + 40pt` before flipping `isAllowed = true` (guarded against notch overflow) places temporarily revealed icons cleanly on the far left of visible items (never splitting `Stats` icons), and restoring original positions after re-hiding preserves permanent order.
- **Impact on Barwise:** `VisibilityCoordinator.beginTransientReveal(..., placeAtLeftEdge: true)` + `endTransientReveal` now automatically stage and restore temporary far-left placement during transient reveals.

### L-026 — macOS 27.3 live menu bar widget capture (`SCContentFilter` on `Menubar`) & `MenuBarAgent` hosted extras
- **Date:** 2026-12-16
- **Confidence:** `[Verified on Host — macOS 27.3 (26C62)]`
- **Area:** `SecondaryBar`
- **Finding:**
  1. On macOS 27.3 (`26C62`), third-party status items (`Stats`, `AlDente`, `TG Pro`) have zero per-item `layer = 25` windows in `CGWindowList` or `SCShareableContent`. All visible status items are composited inside `Window Server`'s single `layer = 24` `"Menubar"` window, and `SCContentFilter(desktopIndependentWindow: menuBarWin)` + `SCScreenshotManager.captureImage(..., backgroundColor: .clear)` captures crisp `@2x` **transparent-background (`rgba(0,0,0,0)`)** crops of every visible status item without wallpaper bleed.
  2. Built-in `Battery` (`com.apple.menuextra.battery`, `com.apple.controlcenter` key `Battery`) is hosted directly inside `com.apple.MenuBarAgent` alongside Control Center, Clock, and `menu-bar-overflow-indicator`.
  3. Switching `NSApp.setActivationPolicy(.regular)` while Settings or Setup Assistant is open—and back to `.accessory` when all standard windows close—makes Barwise appear natively in `Command+Tab` while keeping it a pure background menu bar utility when closed.
- **Impact on Barwise:** Added opt-in `MenuBarImageCaptureService` (preflight-only, never prompting on launch) + live AX readout extraction (`AXTitle`/`AXValue`/`AXStaticText`/`AXHelp`) + variable-width floating bar tiles, added `Battery` and 5 additional macOS 27 Control Center system controls, merged live AX + running `TrailingItemPreferredPositions` apps into `LayoutBoardModel`, memoized `LayoutBoardSnapshot` + downsampled cached app icons for 120fps Settings smoothness, and wired dynamic `.regular`/`.accessory` activation policy for `Command+Tab`.

### L-027 — Authoritative macOS 27 live status item frames live in `com.apple.MenuBarAgent`'s `AXWindows` tree (not per-app `AXExtrasMenuBar`) `[Verified in Host — macOS 27.3 Build 26C62]`
- **Date:** 2026-12-16
- **Observation:** Empirically verified on macOS 27.3 (`26C62`) and corroborated by open-source macOS 27 menu bar managers:
  1. Per-app `AXExtrasMenuBar` children continue to report **stale pre-reflow `AXPosition` coordinates** after `MenuBarAgent` hides items or pushes them into system overflow—causing screenshot crops using per-app `AXExtrasMenuBar` frames to capture neighboring visible apps (e.g. `Stats` modules) at clipped offsets.
  2. `com.apple.MenuBarAgent`'s own `AXWindows` tree (`1 AXWindow/AXDialog` per display → top-level `AXGroup` containers → nested `AXButton` or `AXHostingView/AXMenuBarItem` owned by the target app's PID) contains **strictly the items currently drawn on screen** with exact half-point rendered frames (e.g. `47×33` container wrapping `33×24` inner `AXButton`), plus the overflow indicator (`menu-bar-overflow-indicator`) when items overflow.
  3. On a 14" notched MacBook Pro (`1512pt`, `auxiliaryTopRightArea.minX = 848.5`), when visible items occupy `x = 933..1512`, only `~84.5pt` of free menu bar width exists beside the notch—meaning startup Pass 2 overflow capture must size batches adaptively (`1` app at a time when `freeWidth < 115pt`) so macOS never overflows the batch.
- **Impact on Barwise:** Added `AccessibilityBridge.liveMenuBarAgentDrawnItems()` (< 3ms) with overflow-indicator and sibling-overlap exclusion, switched all live widget captures (`Pass 1`, `Pass 2`, `captureVisibleMenuBarItems`, `onBeforeTransientClick`) to use strictly `MenuBarAgent` frames, added horizontal transparent padding trimming + proportional aspect-ratio scaling (`CapturedMenuBarItemVisual.displaySize(forIconSizePt:)`), and made startup Pass 2 batch size adapt to real measured notch clearance.
