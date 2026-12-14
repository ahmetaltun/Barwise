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
- **Confidence:** `[Research]`
- **Area:** `Accessibility`
- **Finding:** Even when an app's `isAllowed` switch is `false`, querying its `AXExtrasMenuBar` via Accessibility still exposes its `AXMenu` hierarchy, triggers `menuNeedsUpdate`, and accepts `AXPress` on menu items—except for custom popovers (never drawn since launch) and SwiftUI `MenuBarExtra(.window)`, which require a real HID-sourced click on a temporarily visible item.
- **Impact on Barwise:** Enables flicker-free **AX Menu Mirroring** directly under the clicked icon in the Barwise Bar, with an automatic transient-reveal fallback for popovers and window-style `MenuBarExtra`s.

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
- **Confidence:** `[Research]`
- **Area:** `Search`
- **Finding:** `nucleo-matcher` (from Helix editor) is a mature, zero-bloat Rust fuzzy matching crate that outperforms `fzf`/`skim` and ranks hundreds of menu bar items in sub-millisecond time locally.
- **Impact on Barwise:** Used in `barwise-core::search` to power Quick Keyboard Search (`D1`) with fast host tests and zero external runtime overhead.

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
