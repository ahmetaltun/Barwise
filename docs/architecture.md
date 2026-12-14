# Barwise — Architecture, Testing Strategy & Decision Records

## 1. High-Level System Architecture

Barwise separates **deterministic domain logic & state machines** (Rust) from **macOS 27 OS integration** (AppKit) and **declarative UI** (SwiftUI), communicating over a strongly typed **UniFFI** boundary compiled into a static `aarch64-apple-darwin` library.

```mermaid
flowchart TB
    subgraph SwiftUI["SwiftUI Presentation Layer"]
        BarView["BarwiseBarView\n(Liquid Glass Floating Strip/Grid)"]
        SearchView["SearchPaletteView\n(Quick Keyboard Search)"]
        DropView["DragDropZoneView\n(Hidden / Always Hidden Pills)"]
        Settings["Settings & Onboarding\n(Layout Editor, Appearance Studio, Backup)"]
    end

    subgraph AppKit["AppKit & macOS 27 System Bridge (Protocol-Injected)"]
        AppCoord["AppCoordinator\n(Lifecycle, Clean Quit, Recovery)"]
        VisCoord["VisibilityCoordinator\n(SystemSwitchVisibilityBackend + Bookmarks)"]
        HoverCtrl["HoverClickController\n(Empty-Space CGEventTap + AX Bounds Cache)"]
        DragCtrl["DragDropCoordinator\n(⌘-Drag In + Custom Pointer Drag Out)"]
        PanelCtrl["SecondaryBarPanelController\n(Non-Activating NSPanel + Hotkeys)"]
        SearchCtrl["SearchPaletteController\n(Standalone Liquid Glass Palette)"]
        PresCtrl["PresentationCoordinator\n(Manual + Optional Mirroring/ScreenSharing)"]
        OverlayCtrl["MenuBarOverlayController\n(Per-Display Click-Through Windows)"]
        AXBridge["AccessibilityBridge\n(AXExtrasMenuBar, AXMenu Mirror, HID Fallback)"]
    end

    subgraph Rust["Rust Core (barwise-core via UniFFI — #![forbid(unsafe_code)])"]
        Layout["layout\n3-Section Model, Identity, Midpoint Solver"]
        State["state\nHover/Click Latch, Presentation & Frontmost Debounce"]
        Plist["plist_store\nSurgical Binary Plist Patcher"]
        Journal["journal\nAtomic Write-Ahead Crash-Recovery Log"]
        Search["search\nnucleo-matcher Fuzzy Ranking"]
        Theme["theme & config\nShapes, 6 Presets, Light/Dark, .barwise.json"]
        Geom["geometry\nMenu/Popover Frame Filtering & Notch Math"]
    end

    SwiftUI --> AppKit
    AppKit <-->|UniFFI Static Library| Rust
```

---

## 2. Responsibility Matrix

| Layer | Owns | Must NOT Own |
| :--- | :--- | :--- |
| **Rust (`barwise-core`)** | 3-Section model (`Visible`, `Hidden`, `AlwaysHidden`), per-display reveal settings, midpoint position math, binary plist parsing & surgical patching, atomic crash-recovery WAL journal, deterministic state machines (hover/click latch, Presentation Mode precedence, 500ms Show-While-Frontmost debounce), `nucleo-matcher` fuzzy search, theme presets & WCAG contrast math, schema-versioned `.barwise.json` export/import, window-frame classification heuristics. | AppKit UI, `NSWindow`/`NSPanel`, `AXUIElement`, `CFPreferences` I/O, `CGEventTap`, `unsafe` code, `.unwrap()`/`.expect()` in production paths. |
| **AppKit Bridge (`macos/Sources/Barwise/`)** | `NSStatusItem`, non-activating `NSPanel`s (Barwise Bar, Quick Search, ⌘-Drag drop zone), per-display overlay `NSWindow`s, `AXUIElement` scanning & `AXMenu` mirroring, HID fallback clicks, `CGEventTap` empty-space & ⌘-drag monitors, custom drag-out pointer tracking, `CFPreferences` synchronized I/O, `NSOpenPanel` bookmarks, `SMAppService`, `DispatchSourceProcess` watching `MenuBarAgent`. | Plist schema parsing, position math, crash-journal serialization, fuzzy matching, state-machine precedence rules, theme contrast math. |
| **SwiftUI (`macos/Sources/Barwise/UI/`)** | Barwise Bar view, Quick Search palette view, ⌘-Drag drop pills, Settings tabs, Layout Editor, Appearance Studio, Onboarding & Permission diagnostics. | Direct `AXUIElement`, `CFPreferences`, `CGEvent`, or raw FFI byte manipulation. |

---

## 3. Target Repository Layout

```text
Barwise/
├── AGENTS.md                        # Master agent handbook + continuous learning rules
├── README.md                        # Project overview & quick start
├── .gitignore
├── .agents/
│   ├── rules/                       # Project-local rules (scoped strictly to Barwise)
│   └── skills/                      # Project-local runbook skills
├── docs/
│   ├── guard-rails.md               # Hard safety, privacy, zero-crash & test guard-rails
│   ├── mistakes.md                  # Living mistakes & pre-seeded macOS 27 pitfalls
│   ├── learnings.md                 # Empirical VM & research discovery log
│   ├── roadmap.md                   # Phased roadmap (Phase 0 -> Phase 4+)
│   ├── architecture.md              # This file (architecture, testing pyramid, ADRs)
│   └── macos27-research.md          # Grounded macOS 27 Golden Gate technical reference
├── rust/
│   ├── Cargo.toml                   # Workspace root
│   └── barwise-core/
│       ├── Cargo.toml               # uniffi, plist, serde, serde_json, thiserror, nucleo-matcher, proptest (dev)
│       └── src/
│           ├── lib.rs               # UniFFI scaffolding & public API
│           ├── error.rs             # Explanatory BarwiseError (thiserror + UniFFI)
│           ├── layout/              # 3 sections, bundle/helper identity, midpoint solver
│           ├── state/               # Hover/click latch, Presentation & Frontmost debounce FSMs
│           ├── plist_store/         # Binary plist surgical patcher + fixture & proptest suites
│           ├── journal/             # Atomic write-ahead crash-recovery WAL + fault-injection tests
│           ├── search/              # nucleo-matcher fuzzy item search
│           ├── theme/               # Shapes, fills, 6 curated presets, Light/Dark contrast math
│           ├── config/              # Schema-versioned .barwise.json export/import + migrations
│           └── geometry/            # Menu/popover wrapper frame & utility-window filtering
├── macos/
│   ├── Package.swift                # Pure SwiftPM (arm64, Swift 6 strict concurrency, links libbarwise_core.a)
│   ├── Sources/
│   │   ├── CBarwiseCoreFFI/         # Generated UniFFI C header + module.modulemap
│   │   ├── BarwiseCoreBindings/     # Generated UniFFI Swift bindings
│   │   ├── Barwise/                 # Main macOS 27 app (AppKit + SwiftUI)
│   │   └── FakeItems/               # Tiny VM test fixture app (menus, popovers, MenuBarExtra)
│   ├── Resources/
│   │   └── Info.plist               # LSUIElement=true, LSMinimumSystemVersion=27.0
│   └── Tests/
│       └── BarwiseTests/            # Swift Testing suite (protocol mocks, MockClock, UniFFI contracts)
└── scripts/
    ├── build-rust.sh                # Compile aarch64-apple-darwin + generate UniFFI Swift/C
    ├── test-all.sh                  # Fast Tier 1 + Tier 2 gate (< 5–8s), run after every change
    ├── bundle-app.sh                # Build SwiftPM + assemble & stably sign build/Barwise.app
    └── deploy-vm.sh                 # Transfer helper (manual default; local.env VirtioFS/SSH ready)
```

---

## 4. Fast, Reliable 3-Tier Testing Architecture

To keep runtime errors near zero while keeping every edit-test cycle fast (**< 5–8 seconds**), Barwise enforces a strict 3-tier test pyramid via `scripts/test-all.sh`:

### Tier 1 — Rust Core Suite (`cargo clippy --all-targets -- -D warnings` + `cargo test`, target ~1–2s)
- **Deterministic Unit Tests:** Every module (`layout`, `state`, `plist_store`, `journal`, `search`, `theme`, `config`, `geometry`) tested with realistic binary plist fixtures, malformed inputs, and edge cases.
- **Bounded Property-Based Tests (`proptest`, ~64–128 cases per invariant):**
  - Surgical plist patching never drops or corrupts unknown keys/entries.
  - Midpoint position solver preserves strict monotonic ordering without NaN/infinity/collisions.
  - Recovery journal always restores exact pre-Barwise state and never enables previously user-disabled switches.
  - State machine transitions (`Presentation` ↔ `Show While Frontmost` ↔ `Hover/Click Latch` ↔ `Reveal Mode`) never enter illegal or stuck states.
  - `.barwise.json` export → import round-trips losslessly and rejects malformed schemas cleanly.
- **Zero-Crash Hygiene:** `#![forbid(unsafe_code)]` in domain crates; zero `.unwrap()` / `.expect()` in non-test production code; every failure returns typed `BarwiseError`.

### Tier 2 — Swift Host Suite (`swift test --arch arm64`, Swift Testing, target ~2–3s)
- **Protocol-Injected Coordinators:** Every OS-touching service sits behind a Swift protocol (`VisibilityBackend`, `AccessibilityClient`, `WorkspaceObserver`, `ScreenProvider`, `Clock`, `EventTapProvider`).
- **Virtual Clock (`MockClock`):** Debounces (500ms frontmost dwell), hover delays, auto-hide timers, and `MenuBarAgent` stall-check timeouts advance instantaneously in tests—**zero `Task.sleep()` flakiness**.
- **UniFFI Contract Tests:** Real `Swift ↔ barwise-core` calls verifying serialization, error propagation, config export/import, and plist patching across the FFI boundary.
- **Zero-Crash Hygiene:** Swift 6 strict concurrency checking (`StrictConcurrency`) enabled; zero force unwraps (`!`) or unchecked `try!` in production code.

### Tier 3 — macOS 27 UTM VM Verification Suite (Run at Phase Checkpoints & Releases)
- **`FakeItems` Fixture App:** Deterministic macOS 27 test harness exposing a static menu, dynamic `menuNeedsUpdate` menu with submenus, custom `NSPopover`, and SwiftUI `MenuBarExtra(.window)`.
- **Structured VM Checklist:** Verifies live `MenuBarAgent` switches, `AXMenu` mirroring, ⌘-drag in/out, empty-space hover/click, overlay `CGWindowLevel` across Spaces/full-screen, and `kill -9` crash recovery without slowing down inner-loop development.

---

## 5. Architectural Decision Records (ADRs)

### ADR-001: Primary Hiding Backend — System Switches + Layout Plist (Option A)
- **Decision:** Use `group.com.apple.controlcenter.plist` (`trackedApplications`), `com.apple.controlcenter` system control keys, and `com.apple.MenuBar.plist` (`TrailingItemPreferredPositions`) behind a swappable `VisibilityBackend` protocol, guarded by a Rust atomic crash-recovery journal.
- **Why:** Preserves Clock → Notification Center, Focus, Now Playing, Live Activities, and mic/camera privacy indicators, and reorders items without moving the mouse cursor.

### ADR-002: Host Build + UTM macOS 27 VM Testing (Option A)
- **Decision:** Build Rust + Swift on the host Mac (`macOS 15.8.3`, `Xcode 26.3`, `Rust 1.99.1`), package & stably sign `build/Barwise.app`, copy manually into the macOS 27 UTM VM (`/Applications/Barwise.app`) for now (with `local.env` support in `scripts/deploy-vm.sh` for future VirtioFS/SSH), and never execute the app on the host.

### ADR-003: Menu Bar Styling via Per-Display Overlay Windows + Appearance-Only Presets
- **Decision:** Render styling via per-display click-through overlay `NSWindow`s (`Full`, `Rounded`, `Split` pills; `Liquid Glass`, `Solid`, `Gradient`; Light & Dark variants; independent Barwise Bar theme). Ship 6 built-in curated presets + custom themes strictly decoupled from layout sections.

### ADR-004: Zero Screen Recording Permission in v1
- **Decision:** Use `NSRunningApplication` / `NSWorkspace` app icons and SF Symbols in Barwise Bar and Quick Search; defer optional real menu bar glyph capture to Post-v1.

### ADR-005: Pure SwiftPM (`Package.swift`) + `scripts/bundle-app.sh`
- **Decision:** Use Pure SwiftPM + deterministic bundle/signing script instead of XcodeGen (zero external generator dependency, clean UniFFI static library wiring, deterministic signing, clean CLI builds & tests).

### ADR-006: 3-Section Unified Model + Per-Display Reveal Mode
- **Decision:** Organize items into `Visible`, `Hidden`, and `Always Hidden`, paired with a per-display reveal mode (`Barwise Bar` floating panel vs. `Inline Expand` on top bar; `⌥`-click / shortcut includes `Always Hidden`).
- **Why:** Keeps the mental model simple while cleanly supporting both MacBook notch displays (Barwise Bar) and wide external monitors (Inline Expand).

### ADR-007: Opt-In Empty Menu Bar Space Triggers with Rust Permission Latch
- **Decision:** `Click Empty Space` and `Hover Empty Space` are independent opt-in toggles (both OFF by default), routing to the active display's reveal mode, using a cached AX bounds lookup and a deterministic Rust hover/click permission latch.

### ADR-008: Standalone Liquid Glass Quick Keyboard Search (`nucleo-matcher`)
- **Decision:** Quick Search opens as a compact standalone Liquid Glass palette via global hotkey, fuzzy-searching `Visible` + `Hidden` + `Always Hidden` with section badges using Rust `nucleo-matcher`, invoking the selected item's menu/popover on `Return`.

### ADR-009: Two-Way ⌘-Drag Direct-to-Drawer with Custom Drag-Out Tracking
- **Decision:** ⌘-dragging down from the menu bar opens a drop panel beneath Barwise's icon with `Hidden` and `Always Hidden` pills; dragging an item out of Barwise Bar onto the menu bar uses custom pointer tracking (never `NSDraggingSession`, avoiding Mission Control) plus a right-click context menu.

### ADR-010: Presentation Mode Precedence & Debounced Show While Frontmost
- **Decision:** Presentation Mode supports manual toggle (menu + hotkey) plus an optional Auto-Presentation toggle (OFF by default: display mirroring / macOS Screen Sharing). Presentation Mode overrides `Show While Frontmost` and suppresses hover triggers. `Show While Frontmost` applies a 500ms dwell debounce in Rust to prevent `⌘-Tab` thrashing against `MenuBarAgent`.

### ADR-011: Schema-Versioned `.barwise.json` Export / Import
- **Decision:** Persist and export/import config as schema-versioned JSON (`.barwise.json`) validated in Rust, allowing users to import either *Full Config* or *Themes Only* while gracefully preserving bundle IDs for uninstalled apps.
