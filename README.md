# Barwise

A focused, native **macOS 27 (Golden Gate)** menu bar manager for **Apple Silicon (`arm64`)** Macs, built with **SwiftUI + AppKit + Rust**.

## Core Pillars

1. **Menu Bar Customization** — Organize visible vs. tucked-away items cleanly without hijacking the mouse cursor, and style your menu bar with Liquid Glass, solid/gradient fills, borders, shadows, and Full / Rounded / Split-pill shapes (Light & Dark modes).
2. **Toggleable Secondary Menu Bar ("Barwise Bar")** — A Liquid Glass floating bar summoned by click, hover, or global hotkey to access tucked-away items without cluttering the main menu bar—with **zero Screen Recording permission required in v1**.

## Architecture Snapshot

- **Rust Core (`rust/barwise-core`, via UniFFI):** Section & layout engine, surgical binary plist codec, atomic crash-recovery journal, theme & contrast math, and window-frame geometry filtering—100% unit-testable on the host.
- **AppKit & SwiftUI (`macos/`, Pure SwiftPM):** Native macOS 27 integration (`NSStatusItem`, `VisibilityBackend`, `AXExtrasMenuBar` + `AXMenu` mirroring, non-activating `NSPanel`, per-display Liquid Glass overlays) and SwiftUI Settings / Barwise Bar UI.
- **Build & Test Model:** Compiled and unit-tested on the host (`arm64`), packaged into `build/Barwise.app`, and tested exclusively inside a **macOS 27 UTM Virtual Machine** (never executed on the host).

## Project Documentation

- [`AGENTS.md`](AGENTS.md) — Agent handbook & continuous learning protocol
- [`docs/guard-rails.md`](docs/guard-rails.md) — Hard safety, privacy, and architecture guard-rails
- [`docs/roadmap.md`](docs/roadmap.md) — Phased implementation plan (Phase 0 → Phase 4+)
- [`docs/architecture.md`](docs/architecture.md) — System design, Swift/Rust boundaries, and ADRs
- [`docs/macos27-research.md`](docs/macos27-research.md) — macOS 27 Golden Gate menu bar internals reference
- [`docs/mistakes.md`](docs/mistakes.md) — Living post-mortem & known pitfalls log
- [`docs/learnings.md`](docs/learnings.md) — Empirical VM & engineering discovery log
