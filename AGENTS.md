# Barwise — Agent Handbook (`AGENTS.md`)

Barwise is a focused, native **macOS 27 (Golden Gate)** menu bar manager for **Apple Silicon (`arm64`)** Macs, built with **SwiftUI + AppKit + Rust**.

Its core mission is deliberately narrow and high quality:
1. **Menu Bar Customization** — Organize visible vs. tucked-away items without hijacking the mouse cursor, and style the menu bar (Liquid Glass, solid/gradient fills, borders, shadows, Full / Rounded / Split-pill shapes, Light & Dark presets).
2. **Toggleable Secondary Menu Bar ("Barwise Bar")** — A clean, Liquid Glass floating panel that reveals tucked-away items on click, hover, or hotkey and invokes their menus/popovers cleanly.

---

## 1. Non-Negotiable Constraints

Read `docs/guard-rails.md` in full before making changes. The absolute red lines:

1. **NEVER run `Barwise.app` on the host machine.** Build and unit-test on the host (`macOS 15.8.3`, `Xcode 26.3`, `Rust 1.99.1`), then package and test runtime behavior **only inside the macOS 27 UTM Virtual Machine**. Never mutate host menu bar plists, host `MenuBarAgent`, or host Accessibility state.
2. **ARM64 + macOS 27 only.** Do not add Intel (`x86_64`) targets or legacy macOS 13–26 per-window `CGWindowList` / wide-spacer workarounds.
3. **Zero Screen Recording permission in v1.** v1 uses crisp app icons + SF Symbols in the Barwise Bar. Do not import `ScreenCaptureKit` or add screen-recording prompts in v1.
4. **Naming hygiene.** Never mention or reference competing commercial product names in code, comments, identifiers, UI copy, docs, or commit messages. This project is strictly **Barwise** (`com.barwise.app`).
5. **English everywhere.** All source code, comments, commit messages, and documentation must be in English.
6. **Crash-safe state mutations.** Every system menu bar switch change must be recorded in the Rust atomic write-ahead recovery journal (`barwise-core::journal`) *before* being applied, and cleanly restored on quit or crash recovery.

---

## 2. Architecture & Tooling Snapshot

- **Swift Tooling:** **Pure SwiftPM (`Package.swift`) + `scripts/bundle-app.sh`** (no XcodeGen / `.xcodeproj` drift; clean CLI builds and deterministic `.app` signing).
- **Direct macOS 27 VM Test Loop:** Build/unit-test strictly on host (`./scripts/test-all.sh`, `./scripts/bundle-app.sh`, `./scripts/bundle-fake-items.sh`), then deploy and run automated runtime tests **directly inside the macOS 27 UTM VM** via `./scripts/deploy-vm.sh`, `./scripts/vm-run.sh`, and `./scripts/vm-verify.sh` (Dual-NIC `bridge100` IPv6 link-local SSH + read-only VirtioFS share `/Volumes/My Shared Files/Barwise` → `~/Desktop`). Never execute `Barwise.app` on the host.
- **Rust Core (`rust/barwise-core`):** Pure, host-testable domain logic exposed to Swift via **UniFFI** (static `aarch64-apple-darwin` library). Owns layout/section state, binary plist surgical patching, atomic crash-recovery journal, theme/appearance geometry & contrast math, and config persistence.
- **AppKit / macOS 27 Bridge (`macos/Barwise/`):** Thin OS adapter for `NSStatusItem`, `VisibilityBackend` (Option A: `group.com.apple.controlcenter.plist` + `com.apple.MenuBar.plist` via one-time `NSOpenPanel` + security-scoped bookmarks), `AccessibilityBridge` (`AXExtrasMenuBar` + `AXMenu` mirroring + popover fallback), non-activating `NSPanel` (Barwise Bar), and per-display Liquid Glass overlay windows.
- **SwiftUI Layer (`macos/Barwise/UI/`):** Barwise Bar view, visual drag-and-drop Layout Editor, Appearance Studio, Settings, and Onboarding.

See `docs/architecture.md` and `docs/macos27-research.md` for full specifications.

---

## 3. Continuous Learning & Improvement Rules

We treat this repository as a compounding engineering system—every bug, VM test, and macOS 27 quirk should make future sessions faster and safer.

### Before Starting Any Task
1. **Review known pitfalls:** Scan `docs/mistakes.md` and relevant entries in `docs/learnings.md` before touching `MenuBar`, `Accessibility`, `plist_store`, `Overlay`, or build scripts.
2. **Verify assumptions vs. facts:** Respect confidence labels in `docs/learnings.md` (`[Research]`, `[Hypothesis]`, `[Verified in VM]`). Never treat an unverified hypothesis as proven macOS 27 runtime behavior.

### During & After Every Task or VM Test Session
3. **Log every mistake immediately:** Whenever a build error, FFI mismatch, VM test failure, macOS 27 API surprise, or wrong assumption occurs, append a concise entry to `docs/mistakes.md` with:
   - Symptom, Root Cause, Fix, and a concrete **Prevention Rule**.
4. **Capture empirical VM findings:** Whenever the user tests a build in the macOS 27 UTM VM and shares results (logs, screenshots, behavior), record verified observations in `docs/learnings.md` and upgrade any matching `[Research]` / `[Hypothesis]` entry to `[Verified in VM]` (with the exact macOS 27 build number when known).
5. **Promote recurring lessons:** If the same class of mistake happens twice—or a VM test reveals a critical platform invariant—promote the prevention rule into `docs/guard-rails.md` or `.agents/rules/` (keeping rules concise and non-duplicative).
6. **Keep roadmap and index fresh:**
   - Update checkboxes/status in `docs/roadmap.md` after completing milestones.
   - Run `graphify update .` at the project root after completing tasks that change project structure or code.
7. **Prune stale knowledge:** When an old workaround is replaced or a hypothesis is disproved, update or mark the entry superseded instead of letting contradictory notes accumulate.

---

## 4. Key Project Files & Local Skills

| File / Directory | Purpose |
| :--- | :--- |
| `docs/guard-rails.md` | Hard technical, safety, privacy, and code quality boundaries |
| `docs/mistakes.md` | Post-mortem log & pre-seeded macOS 27 pitfalls to avoid |
| `docs/learnings.md` | Verified empirical discoveries & VM test notes |
| `docs/roadmap.md` | Phased implementation roadmap (Phase 0 → Phase 4+) |
| `docs/architecture.md` | System architecture, Swift/Rust boundary, ADRs |
| `docs/macos27-research.md` | Grounded macOS 27 Golden Gate menu bar technical reference |
| `.agents/rules/` | Project-local agent rules (scoped strictly to Barwise) |
| `.agents/skills/` | Project-local skills (`rust-swift-uniffi`, `macos27-vm-deploy`, `continuous-learning`) |
