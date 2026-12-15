# Barwise — Implementation Roadmap

> **Locked-in Architectural & Feature Decisions:**
> - **Platform:** Apple Silicon (`arm64`) + **macOS 27 (Golden Gate)** only.
> - **Hiding Backend:** Option A — macOS 27 System Switches (`group.com.apple.controlcenter.plist` + `com.apple.controlcenter` keys) + Layout Order (`com.apple.MenuBar.plist`) behind a swappable `VisibilityBackend` protocol, backed by a Rust atomic crash-recovery journal.
> - **Section & Reveal Model:** **3-Section Unified Model** (`Visible` / `Hidden` / `Always Hidden`) + **per-display reveal mode** (`Barwise Bar` floating panel vs. `Inline Expand` on top bar; `⌥`-click or shortcut reveals `Always Hidden`).
> - **Build & Test Loop:** Host compilation (`macOS 15.8.3`, `Xcode 26.3`, `Rust 1.99.1`) using **Pure SwiftPM + `scripts/bundle-app.sh`** → direct automated deploy & verification inside the active macOS 27 UTM VM via `scripts/deploy-vm.sh`, `scripts/vm-run.sh`, and `scripts/vm-verify.sh` (Dual-NIC `bridge100` SSH + read-only VirtioFS share → `~/Desktop`, zero host execution).
> - **Visual Customization:** Per-display Liquid Glass / Core Animation overlay windows (Full, Rounded, Split/Paired pills, tint, gradients, borders, shadows, Light/Dark modes), **6 built-in curated presets + custom themes** (appearance-only, quick-switchable), and independent Barwise Bar theming.
> - **v1 Privacy:** **Zero Screen Recording permission** (crisp app icons + SF Symbols in Barwise Bar & Quick Search).
> - **Quality & Testing Gate:** **Fast 3-Tier Test Pyramid** (`scripts/test-all.sh`, target **< 5–8s** after every improvement): Rust unit + bounded `proptest` invariants + `clippy -D warnings`, Swift Testing with virtual-clock protocol mocks + UniFFI contract tests, plus `FakeItems` VM verification at milestones.

---

## Locked-In v1 Feature Matrix

### Menu Bar Organization & Control
- **A1** Visible / Hidden sections for third-party apps + supported system controls (`Wi-Fi`, `Bluetooth`, `AirDrop`, `Focus`, `Sound`, `Display`, `Screen Mirroring`, `Spotlight`, etc.)
- **A2** Visual Drag-and-Drop Layout Editor (writes `TrailingItemPreferredPositions`, zero cursor hijacking)
- **A3** Third **Always Hidden** section (hidden from both top bar and Barwise Bar; revealed via `⌥`-click or Settings)
- **A4** **Inline Expand** reveal mode (configurable per display alongside Barwise Bar)
- **A5** **Two-way ⌘-Drag Direct-to-Drawer** (⌘-drag down reveals dual drop pills `Hidden` / `Always Hidden`; drag out of Barwise Bar via custom pointer tracking or right-click returns item to chosen bar position without triggering Mission Control)
- **A6** **New App Default Rule** (newly launched menu bar apps default to `Visible` or auto-tuck into `Hidden`)
- **A7** **Show While Frontmost** per app (500ms Rust dwell debounce to prevent `⌘-Tab` thrashing)
- **A8** Clean restore on quit + Rust atomic crash-recovery WAL journal + "Restore All" panic button

### Toggleable Secondary Bar ("Barwise Bar")
- **B1** Non-activating Liquid Glass floating `NSPanel` with multi-row wrap
- **B2** Summon triggers: click anchor icon, hover anchor icon (with delay), global hotkey
- **B3** Auto-hide strategies: outside click/`Esc`, pointer leaves, delayed timer, or manual toggle
- **B4** Positioning: under Barwise icon, centered under notch, right edge, or at cursor
- **B5** Seamless invocation: AX Menu Mirroring (zero top-bar flicker) + transient-reveal popover / `MenuBarExtra(.window)` fallback
- **B6** **Click or Hover Empty Menu Bar Space** (independent opt-in toggles, both OFF by default, following display reveal mode, guarded by Rust hover/click permission latch)
- **B9** Adjustable icon size, spacing, and app-name tooltips/labels (crisp app icons + SF Symbols)

### Menu Bar Visual Customization
- **C1** Bar shapes: `Full Width`, `Rounded`, `Split / Paired Pills`
- **C2** Fills & materials: `Liquid Glass` (opacity + tint), `Solid Color` (including Notch Stealth Black), `Linear Gradient`
- **C3** Details: border stroke, drop shadow, corner radius, horizontal/vertical insets
- **C4** Separate Light Mode & Dark Mode styles
- **C5** Independent Barwise Bar styling (*Match Menu Bar* or *Custom Theme*)
- **C6** **6 Built-in Curated Presets + Custom Saved Themes** (appearance-only, quick-switchable from right-click menu)
- **C8** Auto-hide overlays in full-screen apps + multi-display / Spaces awareness
- **C9** **Horizontal Menu Bar & Floating Barwise Bar Item Spacing** (`Tiny` / `Small` / `Normal` / `Wide` + fully user-customizable `Custom` `0–32 pt` left/right spacing & optional independent selection/hover highlight padding; top bar via `ByHost/.GlobalPreferences` with first-write-wins baseline restore, and floating Barwise Bar with `Match Menu Bar` default or `Independent` real-time unified tile geometry)

### Focused Power-User Utilities
- **D1** **Quick Keyboard Search** (standalone compact Liquid Glass palette via global hotkey, Rust `nucleo-matcher` fuzzy search across `Visible` + `Hidden` + `Always Hidden` with section badges, `↑`/`↓` + `Return` invokes real menu/popover)
- **D3** **Presentation / Clean Mode** (manual menu + hotkey toggle, plus optional Auto-Presentation toggle OFF by default for display mirroring / macOS Screen Sharing; overrides `Show While Frontmost` and suppresses hover)
- **D5** **Schema-Versioned JSON Export / Import** (`.barwise.json` with *Full Config* or *Themes Only* import choice; safely preserves unknown/uninstalled apps)
- **D6** Launch at Login (`SMAppService`) & "Pause Barwise" toggle

---

## Phase 0 — Environment, Test Harness, Scaffolding & VM Smoke Test

**Goal:** Prove the Host-Build → UniFFI → Fast Test Runner → `Barwise.app` → macOS 27 UTM VM pipeline end-to-end before writing feature logic.

- [x] **0.1 Rust Workspace, UniFFI & Test Harness**
  - Create `rust/Cargo.toml` and `rust/barwise-core` (`staticlib` + `cdylib` for `uniffi-bindgen`) with `#![forbid(unsafe_code)]`, `thiserror`, `serde`, `proptest` (dev-dependency).
  - Export minimal health-check UniFFI API (`core_version()`, `BarwiseError`).
  - Verify `cargo clippy --all-targets -- -D warnings` and `cargo test` run cleanly in < 1s.
- [x] **0.2 Pure SwiftPM Package, Virtual-Clock Test Harness & UniFFI Contract Tests**
  - Create `macos/Package.swift` linking `libbarwise_core.a` + `CBarwiseCoreFFI` + `BarwiseCoreBindings` with Swift 6 strict concurrency enabled.
  - Create minimal `Barwise` app target (`LSUIElement = true`, single `NSStatusItem` anchor icon) and `BarwiseTests` (Swift Testing) with `MockClock` + UniFFI round-trip contract test.
- [x] **0.3 Build, Test & Packaging Scripts**
  - `scripts/build-rust.sh` (`aarch64-apple-darwin` build + UniFFI Swift/C generation).
  - `scripts/test-all.sh` (fast Tier 1 + Tier 2 gate: Rust clippy + `cargo test` + Swift build + `swift test`, target < 5–8s).
  - `scripts/bundle-app.sh` (assemble `build/Barwise.app` with `Info.plist`, `LSMinimumSystemVersion = 27.0`, `LSUIElement = true`, pinned designated requirement `identifier "com.barwise.app"`).
  - `scripts/deploy-vm.sh` (manual output instructions by default; optional `local.env` hooks for future VirtioFS or SSH transfer; **never executes on host**).
- [x] **0.4 Phase 0 VM Smoke Test (Empirical Validation)**
  - Copy `build/Barwise.app` into VM `/Applications/Barwise.app` and verify clean launch + UniFFI call.
  - Verify `NSOpenPanel` + security-scoped bookmark access to `group.com.apple.controlcenter.plist` and `com.apple.MenuBar.plist`; capture sanitized fixture structure.
  - Empirically measure exact `CGWindowLevel` for an overlay window sitting cleanly behind `MenuBarAgent` text/icons across Spaces.
  - Record verified facts in `docs/learnings.md` (`[Verified in VM]`).

**Exit Criteria:** `scripts/test-all.sh` passes in < 5–8s; `scripts/bundle-app.sh` produces a stably signed `build/Barwise.app`; Phase 0 VM smoke test observations logged in `docs/learnings.md`.

---

## Phase 1 — Rust Core (`barwise-core`), Safe Hiding Engine & Core State Machines

**Goal:** Bulletproof, crash-safe hiding, revealing, cursor-free ordering, Presentation Mode, and Show While Frontmost on macOS 27.

- [x] **1.1 Rust Binary Plist Codec (`barwise-core::plist_store`)**
  - Surgical read/patch of `trackedApplications` (`isAllowed` only, preserving unknown fields verbatim; supporting direct bundles, `adhocBinary`, and LoginItem helper `menuItemLocations`).
  - Read/patch of `TrailingItemPreferredPositions`.
  - Unit tests with real binary plist fixtures + bounded `proptest` verifying lossless preservation of unrelated entries/fields.
- [x] **1.2 Rust Layout, Sections & Deterministic State Machines (`barwise-core::layout`, `barwise-core::state`)**
  - 3-Section Unified Model (`Visible`, `Hidden`, `AlwaysHidden`), per-display reveal mode (`BarwiseBar` vs. `InlineExpand`), and New App Default rule (`A6`).
  - Midpoint position solver (`A2`) + anti-thrashing move budget.
  - Deterministic state machines for:
    - **Presentation Mode (`D3`)** overriding `Show While Frontmost` and hover triggers.
    - **Show While Frontmost (`A7`)** with 500ms dwell debounce.
    - **Hover / Click Permission Latch (`B6`)** ensuring click-reveal and hover-reveal never conflict.
  - Bounded `proptest` transition invariants ensuring no illegal/stuck visibility states.
- [x] **1.3 Rust Atomic Crash-Recovery Journal (`barwise-core::journal`)**
  - Atomic write-ahead log (`fsync` + rename) recording original app `isAllowed` and `com.apple.controlcenter` values prior to mutation.
  - Fault-injection unit + property tests (simulated partial writes, crashes, already-disabled user switches preserved untouched).
- [x] **1.4 Swift `VisibilityBackend`, `AccessibilityBridge` & Coordinators**
  - Protocol-injected `SystemSwitchVisibilityBackend` (`CFPreferencesAppSynchronize` + file-path CFPreferences + system keys), `FileAccessManager` (`NSOpenPanel` + bookmarks), `AccessibilityBridge` (`AXExtrasMenuBar`, `AXLayoutChanged` on `MenuBarAgent`, `DispatchSourceProcess` restart watcher).
  - `VisibilityCoordinator`, `PresentationCoordinator` (manual + optional auto-detect for display mirroring / macOS Screen Sharing), and `FrontmostAppCoordinator` (debounced via virtual `Clock`).
  - Clean-quit restoration (`applicationWillTerminate`, `SIGTERM`, `SIGINT`) + launch-time crash recovery.
  - Host Swift Testing suite covering all coordinators with protocol mocks and virtual clock (0ms waits).
- [x] **1.5 `FakeItems` Fixture App & VM Verification**
  - Build `FakeItems` test fixture (static menu, dynamic `menuNeedsUpdate` menu, popover, SwiftUI `MenuBarExtra(.window)`).
  - Verify hide/reveal (`Barwise Bar` & `Inline Expand`), `Always Hidden`, reorder, `Show While Frontmost`, `Presentation Mode`, and `kill -9` crash recovery in the macOS 27 VM.

**Exit Criteria:** `scripts/test-all.sh` green (< 5–8s); items hide, reveal, reorder, and survive crashes in VM with Clock → Notification Center, Focus, and privacy indicators untouched.

---

## Phase 2 — Barwise Bar, ⌘-Drag Direct-to-Drawer & Quick Keyboard Search

**Goal:** Instant, flicker-free access to tucked-away items via Barwise Bar, empty-space triggers, direct two-way ⌘-drag, and fuzzy keyboard search.

- [x] **2.1 Non-Activating Barwise Bar (`SecondaryBarPanelController` + `BarwiseBarView`)**
  - Borderless, non-activating Liquid Glass `NSPanel` at `.popUpMenu` level with multi-row wrapping, configurable icon size/spacing/tooltips, positioning (`Under Icon`, `Under Notch`, `Right Edge`, `At Cursor`), triggers (`Click`, `Hover` with delay, `Global Hotkey`), and auto-hide modes.
  - `⌥`-click / shortcut support to include `Always Hidden` items (`A3`).
- [x] **2.2 Seamless Item Invocation (`B5`)**
  - Primary: **AX Menu Mirroring** (`AXExtrasMenuBar` → `AXMenu` triggering `menuNeedsUpdate` → native `NSMenu` under clicked icon → `AXPress`, zero top-bar flicker).
  - Fallback: Transient reveal + HID-sourced click for popovers and `MenuBarExtra(.window)`, using Rust `barwise-core::geometry` to filter `< 4×4` pt / `< 0.05` opacity utility overlays and unwrap symmetric padded menu wrapper frames.
- [x] **2.3 Empty Menu Bar Space Hover & Click (`B6`)**
  - Passive `CGEventTap` + cached AX bounds lookup (rebuilt on `AXLayoutChanged`, excluding app menus, status items, notch, and full-screen hidden bars) driven by the Rust hover/click latch.
  - Independent opt-in toggles (both OFF by default), routing to the display's reveal mode (`Barwise Bar` or `Inline Expand`).
- [x] **2.4 Two-Way ⌘-Drag Direct-to-Drawer (`A5`)**
  - Drag-in: Global `⌘`-mouse-down monitor in menu bar → drop panel beneath anchor icon showing `Hidden` and `Always Hidden` pills → reads dragged item (with drag-image window fallback) → waits ~50ms after drop before flipping switch.
  - Drag-out: Custom pointer-tracked drag from Barwise Bar onto the menu bar (never `NSDraggingSession`, preventing Mission Control activation) with insertion marker → writes midpoint to `TrailingItemPreferredPositions` and switches item back on; plus right-click context menu.
- [x] **2.5 Quick Keyboard Search (`D1`)**
  - Rust `barwise-core::search` powered by `nucleo-matcher` (fuzzy matching across `Visible` + `Hidden` + `Always Hidden` with unit + benchmark tests).
  - Standalone compact Liquid Glass search palette (`SearchPaletteController`) triggered by global hotkey: live ranking, section badges, `↑`/`↓` + `Return` invokes real menu/popover, `Esc` dismisses.
- [x] **2.6 Host Tests & VM Verification**
  - Virtual-clock Swift tests for `SecondaryBarCoordinator`, `HoverClickController`, `DragDropCoordinator`, `SearchCoordinator`; Rust unit + property tests for `geometry` and `search`.
  - VM verification with `FakeItems` + real apps (`Stats`, `Rectangle`, `Spotlight`) across static menus, dynamic menus, popovers, ⌘-drag in/out, in-bar reorder, empty-space triggers, and Quick Search (`⌃⌥⌘K`).

**Exit Criteria:** All interactions work smoothly with zero focus theft, zero Mission Control misfires, and `scripts/test-all.sh` green in < 5–8s.

---

## Phase 3 — Menu Bar Visual Customization & Presets

**Goal:** Make the macOS 27 menu bar readable, cohesive, and deeply personal—with instant preset switching and independent Barwise Bar styling.

- [x] **3.1 Rust Theme, Presets & Schema-Versioned Config (`barwise-core::theme`, `barwise-core::config`)**
  - Shapes: `FullWidth`, `Rounded`, `Split` (notch-aware paired pills).
  - Fills: `LiquidGlass` (opacity + tint), `SolidColor`, `LinearGradient`.
  - Details: border width/color, shadow radius/opacity, corner radius, horizontal/vertical insets.
  - Separate Light Mode & Dark Mode configurations + WCAG contrast/luminance helpers.
  - Independent Barwise Bar theme (*Match Menu Bar* vs. *Custom Theme*).
  - **6 Built-in Curated Presets** (`C6`: *Clear Glass*, *Frosted*, *Notch Stealth Black*, *Split Pills*, *Soft Gradient*, *Minimal Hairline*) + user-saved custom themes (appearance-only).
  - **Schema-Versioned JSON Export / Import (`D5`)** (`.barwise.json`) supporting *Full Config* or *Themes Only* import, strict validation, and graceful handling of uninstalled bundle IDs.
- [x] **3.2 AppKit Per-Display Overlay Engine (`MenuBarOverlayController`)**
  - One click-through overlay `NSWindow` per active display at the Phase 0 VM-verified `CGWindowLevel`.
  - Reacts to display connect/disconnect, resolution changes, notch geometry, Spaces, Light/Dark changes, and full-screen apps (auto-hides in full-screen).
  - Quick theme preset switcher in Barwise anchor right-click menu.
- [x] **3.3 Host Tests & VM Verification**
  - Rust unit + property tests for theme validation, contrast math, split-pill geometry, and JSON export/import round-trips (including corrupt/future-version schema error handling).
  - Swift virtual-clock tests for `OverlayCoordinator` (display/full-screen/appearance transitions).
  - VM verification across all 3 shapes, 6 presets, Light ↔ Dark mode, Spaces, and full-screen video/apps.

**Exit Criteria:** Flicker-free overlays across Spaces & full-screen apps, instant preset switching, validated JSON export/import, and `scripts/test-all.sh` green.

---

## Phase 4 — Guided Onboarding, Settings Upgrades & v1 Release Hardening

**Goal:** A calm, polished, native macOS 27 daily-driver experience with guided permissions setup, visual drag-and-drop layout editing, and near-zero runtime errors. *(Builds directly on the vertical-sidebar **Barwise Settings** window, Appearance Studio, Triggers, and `.barwise.json` Backup already shipped in Phase 3.)*

- [x] **4.1 Guided Onboarding & Degraded-Mode Permissions Flow**
  - Step-by-step first-launch setup: Welcome → Accessibility grant → guided 2-file `NSOpenPanel` grant (pre-navigated to each folder with only the target plist enabled) → live verification checklist, plus a "Re-run Setup Assistant..." action in General.
  - Clear degraded-mode state (warning anchor icon + actionable menu item & Settings banner) if Accessibility or plist bookmark permissions are missing or revoked.
- [x] **4.2 Native 6-Pane Barwise Settings & UX Hardening**
  - **Window & Navigation:** Upgraded to native macOS 27 `NavigationSplitView` (`General`, `Menu Bar Layout`, `Barwise Bar`, `Appearance`, `Triggers & Shortcuts`, `Backup & Troubleshooting`) with zero duplicate controls, cross-pane Settings Search, `⌘1`–`⌘6`, window frame autosave, sidebar warning badges, dismissible toast/error queue, and standard `NSApp.mainMenu` (`⌘C`/`⌘V`/`⌘A`/`⌘W`) while staying `.accessory`.
  - **Menu Bar Layout:** Visual Drag-and-Drop Layout Editor (`A2`) with crisp app icons, trailing `⋯` action menus on every chip, filtered-mode reorder safety guard, rejected-drop toasts, collapsible passive visual separators, multi-icon slot drill-down, and per-display reveal modes supporting explicit `Use Default` vs custom overrides.
  - **Barwise Bar, Appearance & Triggers:** Consolidated floating Barwise Bar settings with live embedded preview + *Keep Live Barwise Bar Open* pin toggle; added unsaved-theme edit guard (`Revert` / discard confirmation), duplicate theme name check, inactive Light/Dark mode notice, debounced live-preview sliders (zero disk `fsync` storms), exposed `Barwise Icon Hover Delay`, and live Carbon hotkey registration conflict diagnostics + Rust duplicate-shortcut validation.
  - **Backup & Troubleshooting:** Preview-before-import `.barwise.json` confirmation sheet (with optional spacing sync), Launch at Login (`SMAppService`, `D6`), Diagnostic Support Report export, Emergency Restore All, and collapsed **Developer & Verification Probes**.
- [x] **4.3 macOS 27.3+ Compatibility & Best-Practices Hardening**
  - **OS Version Detection & Tri-State Trust Model:** Added `MacOSVersion` (`>= 27.3`) helper in `BarwiseKit`; upgraded binary Accessibility trust to tri-state `AccessibilityTrustState` (`missing` / `scopedPartial` / `fullOverride`); fixed `AccessibilityBridge.attachToMenuBarAgentOnMain()` false-positive attachment on `AXObserverAddNotification` failure; tracked per-PID `.apiDisabled` denials across `PermissionHealthCoordinator` and `DiagnosticReportBuilder`.
  - **Demand-Driven `CGEventTap` & Pause/Presentation Hygiene:** Refactored `GlobalEventTapMonitor` to `EventTapPolicy` (`disabled` / `clickOnly` / `clickAndDrag` / `fullPointer`, `CFMachPortInvalidate` on teardown, off when paused, in Presentation Mode, or when pointer triggers are disabled; added `Enable ⌘-Drag Direct to Barwise Bar` toggle; local Esc monitor active only while a floating panel/drag is open); guarded `DragDropCoordinator` and `.quickSearch` hotkey while paused.
  - **`AXVisualSupportAgent` & System Indicator Protection:** Protected `com.apple.accessibility.AXVisualSupportAgent` (and `status:com.apple.accessibility.AXVisualSupportAgent::Item-0` + `module:BentoBox-0`) in Rust `PROTECTED_IDENTIFIERS` / `IMMUTABLE_SYSTEM_POSITION_KEYS` with lossless `normalize_protected_system_rules()` migration for pre-27.3 configs; reordered `resolveManageableTarget` protected checks ahead of `"keyboard"` substring matching; added `AXVisualSupportAgent` to `knownSystemMenuBarBundles` and Split Pill steady-icon (`<= 44pt`) filtering. *(Verified 17/17 on macOS 27.3 Build 26C62; zero private API bypasses.)*
  - **macOS 27.3+ Guided Onboarding, Settings Copy, Deep-Links & Signing Stability:** Added version-aware 27.3+ *System & App Protection Override* onboarding steps + official `(i) → Live Activities` tip, centralized `SystemSettingsOpener` (verified `Privacy_Accessibility` anchor on 27.3 `26C62`), updated `README.md`, and hardened `scripts/bundle-app.sh`, `scripts/vm-run.sh` (`bridge10*` auto-discovery), and `scripts/vm-verify.sh`.
- [ ] **4.4 Full VM Regression, Sparkle Distribution & Open-Source Release Hardening (macOS 27.3+)**
  - [x] Integrate Sparkle 2 (`2.11.0`) via SwiftPM (`UpdateChecking` protocol in `BarwiseKit`, `SparkleUpdaterController` with `LSUIElement` gentle reminders, Presentation Mode suppression, and `updaterWillRelaunchApplication` clean-shutdown hook), Software Updates UI in General Settings + menu bar, and inside-out `Sparkle.framework` bundling/signing in `scripts/bundle-app.sh`.
  - [x] Add layout-first premium macOS DMG packaging (`dmg.config.json`, `scripts/package-dmg.sh`), EdDSA `appcast.xml` generator (`scripts/generate-appcast.py`), version bump helper (`scripts/bump-version.sh`), minimal fast GitHub Actions (`.github/workflows/ci.yml` + `release.yml`), and evidence-based OSS GitHub documentation (`README.md`, `LICENSE`, `SECURITY.md`, `CONTRIBUTING.md`, `CHANGELOG.md`, `docs/releasing.md`, issue/PR templates).
  - [ ] Final VM regression pass: test sleep/wake, screen lock/unlock, `MenuBarAgent` restart, `kill -9` crash recovery, partial vs full System & App Protection Override recovery, demand-driven tap lifecycle, `AXVisualSupportAgent` pill/fallback interaction, rebuild/reinstall with pinned signing identity, `.barwise.json` round-trip restore, and end-to-end Sparkle update flow (`v1.0.0` → `v1.0.1`) in the macOS 27.3 VM.

---

## Post-v1 Backlog (Explicitly Deferred)

- Optional `ScreenCaptureKit` Retina strip capture + Rust `glyph` cropping/template-inversion pipeline (for users who opt into real menu bar icon previews).
- Custom anchor icon picker & hidden-item counter badge.
- Liquid Glass shape-merge animation.
- Contextual layout profiles & conditional hardware/network triggers.
- Alternative `VisibilityBackend` fallback if a future macOS 27.x / 28 update changes system plist mechanics.
