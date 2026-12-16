# Barwise

[![CI](https://github.com/ahmetaltun/Barwise/actions/workflows/ci.yml/badge.svg)](https://github.com/ahmetaltun/Barwise/actions/workflows/ci.yml)
[![Latest Release](https://img.shields.io/github/v/release/ahmetaltun/Barwise?display_name=tag)](https://github.com/ahmetaltun/Barwise/releases/latest)
[![Platform](https://img.shields.io/badge/macOS-27%20(Apple%20Silicon)-blue)](#requirements)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

A focused, free, open-source **macOS 27 (Golden Gate)** menu bar manager for **Apple Silicon (`arm64`)** Macs, built natively with **SwiftUI + AppKit + Rust**.

Barwise is built around two high-craft pillars:

1. **Menu Bar Customization** — Organize icons across **Visible**, **Hidden**, and **Always Hidden** sections without breaking Clock, Notification Center, Focus, or privacy capsules; reorder menu bar slots without hijacking your mouse cursor; add passive visual separators and custom horizontal spacing; and style your menu bar with Liquid Glass, solid fills, gradients, borders, shadows, and **Full Width / Rounded / Split Pills** shapes (Light & Dark modes).
2. **Toggleable Secondary Menu Bar ("Barwise Bar")** — A borderless, non-activating Liquid Glass floating panel summoned by click, hover, empty-space trigger, or global hotkey to invoke tucked-away menus and popovers cleanly—working out of the box with **zero Full Disk Access** and **zero required Screen Recording** (with optional opt-in Live Menu Bar Visuals for native status widgets).

---

## Requirements

- **macOS 27 (Golden Gate)** or later (`LSMinimumSystemVersion = 27.0`)
- **Apple Silicon (`arm64`)** Mac (M-series)

---

## Download & Install

1. Download the latest signed & notarized `Barwise-<version>-arm64.dmg` from [**GitHub Releases**](https://github.com/ahmetaltun/Barwise/releases/latest).
2. Open the `.dmg` and drag **Barwise** into **Applications**.
3. Launch **Barwise** from `/Applications` and follow the **Guided Setup Assistant** to grant its least-privilege permissions.

### Automatic Updates (Sparkle)
Barwise integrates [Sparkle 2](https://sparkle-project.org/) to check for signed updates from GitHub Releases (`releases/latest/download/appcast.xml`). Every update is verified over HTTPS with **EdDSA (Ed25519)** and Apple **Developer ID** code signing before installation, and Barwise cleanly restores managed menu bar state before relaunching. You can check manually via **Check for Updates…** or configure/disable automatic checks in **Barwise Settings → General → Software Updates**.

---

## Feature Highlights

### Menu Bar Organization & Control
- **3-Section Unified Model:** Organize third-party apps and supported macOS system controls (`Wi-Fi`, `Bluetooth`, `AirDrop`, `Focus`, `Sound`, `Display`, `Battery`, `Screen Mirroring`, `Spotlight`, `Text Input`, `Time Machine`, `VPN`, `Weather`, `Accessibility Shortcuts`, `Hearing`, `Keyboard Brightness`, `Voice Control`, etc.) into **Visible**, **Hidden**, and **Always Hidden** (`⌥`-click).
- **Visual Drag-and-Drop Layout Editor:** Stacked horizontal trays with crisp app icons and localized names, drag between sections, drag left/right inside `Visible` to reorder real `TrailingItemPreferredPositions` slots, multi-icon badges with an expandable **Fine-Tune Individual Slots** drawer, passive visual separators, live search filter, and **Per-Display Reveal Modes** (`Barwise Bar` vs. `Inline Expand`).
- **Two-Way ⌘-Drag Direct-to-Drawer:** `⌘`-drag any item down from the top menu bar onto `Hidden` / `Always Hidden` pills, or drag items out of Barwise Bar onto a chosen menu bar slot via custom pointer tracking (zero Mission Control misfires).
- **Show While Frontmost & New App Default:** Automatically reveal selected apps while active (500ms Rust dwell debounce to prevent `⌘-Tab` thrashing) and choose whether newly launched apps default to `Visible` or auto-tuck into `Hidden`.
- **Crash-Safe WAL Recovery Journal:** Every menu bar switch mutation is atomically journaled (`fsync` + rename) *before* being applied and restored cleanly on quit, pause, `SIGTERM`/`SIGINT`, Sparkle relaunch, or recovery after a crash.

### Barwise Bar, Quick Search & Presentation Mode
- **Zero-Flicker Invocation & Optional Live Visuals:** Mirrors hidden apps' native `AXMenu` directly beneath the clicked Barwise Bar tile or Quick Search row, with transient-reveal fallback for custom popovers and SwiftUI `MenuBarExtra(.window)`. Works out of the box with crisp app icons and live Accessibility status readouts, or enable optional in-memory **Live Menu Bar Visuals** in Settings to display native status widgets in Barwise Bar.
- **Flexible Summon & Auto-Hide:** Anchor click, anchor hover, optional opt-in empty menu bar space click/hover (guarded by a Rust hover/click permission latch), option to hide Barwise's own menu bar icon, and global Carbon hotkeys (zero Input Monitoring permission).
- **Quick Keyboard Search:** Compact Liquid Glass palette powered by Rust `nucleo-matcher` fuzzy ranking across `Visible`, `Hidden`, and `Always Hidden`.
- **Presentation / Clean Mode:** Manual toggle + optional Auto-Presentation on display mirroring or macOS Screen Sharing (also suppresses scheduled Sparkle update popups while presenting).

### Menu Bar Visual Customization, Spacing & Backup
- **6 Built-In Curated Presets + Custom Themes:** *Clear Glass*, *Frosted*, *Notch Stealth Black*, *Split Pills*, *Soft Gradient*, and *Minimal Hairline*, plus unlimited saved custom themes with live WCAG contrast ratings and quick-switching from the menu bar right-click menu.
- **Independent Barwise Bar Styling & Item Spacing:** *Match Menu Bar* or *Custom Theme* with separate Light & Dark Mode configurations, automatic full-screen Space hiding, and configurable horizontal item spacing for both the top menu bar and floating Barwise Bar.
- **Backup, Launch at Login & Diagnostics:** Schema-versioned `.barwise.json` Export / Import (*Full Config* or *Themes Only* with preview), native `SMAppService` Launch at Login, Guided Setup Assistant with partial Degraded Mode, and 1-click path-redacted **Diagnostic Report Export**.

---

## Default Keyboard Shortcuts

All global shortcuts use Carbon `RegisterEventHotKey` (zero Input Monitoring permission) and can be customized or disabled in **Barwise Settings → Triggers & Shortcuts**:

| Shortcut | Action |
| :--- | :--- |
| `⌃⌥B` | Toggle Barwise Bar / Inline Reveal |
| `⌃⌥⇧B` | Reveal + Always Hidden items |
| `⌃⌥⌘K` | Open Quick Keyboard Search |
| `⌃⌥P` | Toggle Presentation Mode |
| `⌥` + Click Barwise Icon | Reveal including Always Hidden items |
| Right-Click / `⌃`-Click Icon | Open Barwise management menu & theme switcher |

---

## Permissions & Privacy Model

Barwise runs **100% locally** with **zero telemetry, zero analytics, zero user accounts, zero Full Disk Access, and zero forced Screen Recording prompts**:

1. **Accessibility / System & App Protection Override (macOS 27.3+)** — Observes `MenuBarAgent` layout changes, mirrors hidden app menus without flicker, powers enabled pointer triggers (`⌘`-drag, opt-in empty-space clicks/hovers), and hugs Split Pill overlays around live menu bar bounds.
   - **macOS 27.3+ Note:** Apple split Accessibility into assistive-only *Accessibility* and **System & App Protection Override** (`System Settings → Privacy & Security → System & App Protection Override`). For new installations on 27.3+, click **`+` → Recently Requested → Barwise** and choose **Override System Protections** *(not "Choose Apps")* so Barwise can observe `MenuBarAgent` and all menu bar apps.
   - **macOS 27.3+ Menu Bar Indicator:** Apple displays a Live Activity pill (`AXVisualSupportAgent`) whenever any app uses this permission. Barwise never bypasses Apple's indicator—instead it tears down `CGEventTap` completely when Paused, in Presentation Mode, or when pointer triggers are disabled, and you can silence the Live Activity badge per app via **`(i)` → Live Activities** inside *System & App Protection Override*.
2. **Explicit 2-File Access (`NSOpenPanel` + Security-Scoped Bookmarks):**
   - `~/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist` (app visibility switches)
   - `~/Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar.plist` (cursor-free icon ordering)
3. **Optional Screen Recording (Opt-In Live Menu Bar Visuals Only):** Never required and never prompted on launch. If you explicitly click **Enable Live Visuals…** in **Barwise Settings → Barwise Bar**, Barwise uses `ScreenCaptureKit` strictly in-memory (zero disk persistence, zero idle capture when Barwise Bar is closed) to crop native menu bar widget visuals from Window Server's menu bar layer.
4. **Optional Network Access (Sparkle Updates Only):** The only outbound network request Barwise makes is Sparkle's HTTPS check to `github.com/ahmetaltun/Barwise/releases/latest/download/appcast.xml`. Automatic update checks can be disabled anytime in **Barwise Settings → General → Software Updates**.

> **macOS 27 Visual Styling Note:** If macOS **Reduce transparency** (`System Settings → Accessibility → Display`) is enabled, macOS's `Window Server` draws an opaque `layer = 24` surface over custom menu bar overlays. Barwise surfaces an actionable reminder with 1-click links to System Settings whenever Reduce Transparency is active.

---

## Architecture Snapshot

- **Rust Core (`rust/barwise-core`, via UniFFI 0.33):** `#![forbid(unsafe_code)]` domain logic compiled into a static `aarch64-apple-darwin` library — owns 3-section layout rules, tie-safe midpoint position solver, lossless binary plist codec, atomic crash-recovery WAL journal, deterministic FSMs, `nucleo-matcher` fuzzy search, theme/contrast math, overlay geometry, and `.barwise.json` schema validation.
- **Swift Domain Layer (`macos/Sources/BarwiseKit`):** Swift 6 strict-concurrency protocol-injected coordinators (`VisibilityCoordinator`, `OverlayCoordinator`, `SecondaryBarCoordinator`, `ItemInvocationCoordinator`, `HoverClickController`, `DragDropCoordinator`, `SearchCoordinator`, `PermissionHealthCoordinator`, `LayoutBoardModel`, `DiagnosticReportBuilder`, `UpdateChecking`), 100% host-testable with a virtual `MockClock`.
- **macOS App Layer (`macos/Sources/Barwise`):** Pure SwiftPM AppKit + SwiftUI host (`NSStatusItem`, `SystemSwitchVisibilityBackend`, `FileAccessManager`, `AccessibilityBridge`, `SparkleUpdaterController`, non-activating `BarwiseFloatingPanel`, per-display `UnconstrainedOverlayPanel`, Guided Setup Assistant, 6-pane `NavigationSplitView` Settings, `SMAppService` Launch at Login, sleep/wake/lock self-healing).

---

## Building from Source & Testing

> **Critical Host Safety Rule:** Never launch `Barwise.app` or mutate menu bar plists on your development host Mac. Compile, unit-test, and package on the host, then deploy and verify runtime behavior exclusively inside a **macOS 27 (`arm64`) UTM Virtual Machine**.

### Prerequisites
- Apple Silicon Mac (`arm64`)
- Rust toolchain (`aarch64-apple-darwin` + `clippy`) and Xcode 26.3+ (Swift 6 + `actool`)
- Named local code-signing identity (`Apple Development:` in Xcode or a self-signed certificate configured in `local.env`, see [`local.env.example`](local.env.example))
- Python 3.12+ with `Pillow` and `dmgbuild` (optional, for local DMG packaging)

### Host Build, Test & Packaging Commands
```bash
# Fast host test gate (< 10s): Rust clippy -D warnings + unit/proptest + UniFFI sync + SwiftPM arm64 tests
./scripts/test-all.sh

# Regenerate Rust staticlib & UniFFI bindings after Rust FFI changes
./scripts/build-rust.sh

# Assemble and stably sign release build/Barwise.app (embeds Sparkle.framework)
./scripts/bundle-app.sh

# Package and structurally verify drag-to-Applications DMG (pass --capture for Finder visual screenshot)
./scripts/package-dmg.sh --app build/Barwise.app --overwrite

# Deploy & run automated verification inside your macOS 27 UTM VM
./scripts/bundle-fake-items.sh
./scripts/vm-verify.sh
```

---

## Documentation & Community

- [`CONTRIBUTING.md`](CONTRIBUTING.md) — Development setup, safety rules, code standards, and pull request guide
- [`SECURITY.md`](SECURITY.md) — Private vulnerability reporting and security scope
- [`CHANGELOG.md`](CHANGELOG.md) — Release history and user-facing changes
- [`LICENSE`](LICENSE) — MIT License
- [`docs/releasing.md`](docs/releasing.md) — Maintainer release, notarization, DMG, and Sparkle appcast runbook
- [`docs/architecture.md`](docs/architecture.md) — System architecture, Swift/Rust boundaries, and testing pyramid
- [`docs/guard-rails.md`](docs/guard-rails.md) — Hard safety, privacy, and code-quality boundaries
- [`docs/roadmap.md`](docs/roadmap.md) — Phased implementation plan (Phase 0 → Phase 4+)
- [`docs/macos27-research.md`](docs/macos27-research.md) — Grounded macOS 27 Golden Gate menu bar technical reference
- [`docs/mistakes.md`](docs/mistakes.md) & [`docs/learnings.md`](docs/learnings.md) — Engineering post-mortems & empirical VM findings
