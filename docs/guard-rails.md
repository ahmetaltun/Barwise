# Barwise — Guard-Rails

Hard technical, operational, and quality boundaries for all work in this repository. Violating any **P0 Guard-Rail** is a critical failure.

---

## P0 — Execution & Host Safety

1. **Safe local macOS 27 testing (no VM required on macOS 27+ hosts).**
   - This workstation runs **macOS 27.3 (`arm64`)**, so `build/Barwise.app` may be launched directly for live development verification when the user requests it.
   - All automated unit tests (`cargo test`, `swift test`, `./scripts/test-all.sh`) MUST still run strictly against synthetic fixture files in temporary directories and injected mock backends—never mutating live macOS preferences during unit tests.
2. **Respect live user macOS menu bar files & daemons during automated tests.**
   - Never touch `~/Library/Group Containers/group.com.apple.controlcenter/...` or `com.apple.MenuBar.plist` from unit tests or scripts.
   - Never overwrite the user's installed `/Applications/Barwise.app` unless explicitly asked.
3. **No destructive or unapproved git/system actions.**
   - Never force-push, rewrite shared history, or modify global user configs (`~/.gemini/config/`, global skills, global rules). All Barwise rules and skills stay inside this repository (`.agents/`).

---

## P0 — Platform, Scope & Privacy Boundaries

4. **Apple Silicon (`arm64`) + macOS 27 (Golden Gate) only.**
   - Target `aarch64-apple-darwin` for Rust and `arm64` for Swift.
   - Do not add `x86_64` build matrices or legacy macOS 13–26 per-window (`CGWindowList` / 10,000-pt divider) code paths.
5. **Optional, opt-in Screen Recording only (zero forced prompts).**
   - Barwise must work out of the box without Screen Recording using crisp app icons, SF Symbols, and live Accessibility (`AXTitle` / `AXValue` / `AXHelp`) status readouts.
   - `ScreenCaptureKit` (`SCScreenshotManager`) may be used strictly in `MenuBarImageCaptureService` to capture transparent-background native menu bar widget graphics (e.g., `Stats`, `AlDente`, `TG Pro`) ONLY when `CGPreflightScreenCaptureAccess()` is already `true` or the user explicitly clicks "Enable Live Visuals…" in Settings—never prompting automatically on launch and never storing captured images on disk.
6. **Least-privilege permissions.**
   - Do not require Full Disk Access (FDA). Request only:
     - **Accessibility** (`AXIsProcessTrustedWithOptions`), and
     - **Explicit two-file access** via `NSOpenPanel` + security-scoped bookmarks for the two macOS 27 menu bar plists.
7. **Strict naming hygiene.**
   - Never include any third-party commercial menu bar app's trademarked name in code, comments, identifiers, UI strings, filenames, or documentation. Use neutral descriptive terms ("reference app", "menu bar manager") only when needed in research comparisons.
8. **Focused feature discipline.**
   - Reject scope creep (no clipboard history, no telemetry/analytics, no user accounts, no widget ecosystem, no complex trigger scripting engine in v1). Every feature must serve **Menu Bar Customization** or the **Toggleable Secondary Bar**.

---

## P1 — System Mutation & Crash-Recovery Safety

9. **Journal before mutate.**
   - Before toggling any app's `isAllowed` flag or any `com.apple.controlcenter` system control key, `barwise-core::journal` MUST durably record the original value (atomic write + fsync + rename).
   - Never overwrite a user's already-disabled switch when restoring—restore only what Barwise itself changed.
10. **Surgical plist patching & stale-bookmark durability.**
    - Always call `CFPreferencesAppSynchronize` before reading `group.com.apple.controlcenter.plist` or `com.apple.MenuBar.plist`.
    - Never synthesize new `trackedApplications` entries from scratch; only flip `isAllowed` on existing entries and preserve all unknown keys/fields verbatim.
    - Never discard a resolved plist `URL` solely because `bookmarkDataIsStale == true` after `cfprefsd` atomic rewrites (`M-016`); accept it, refresh the bookmark in place, and cache active security-scoped URLs per session.
11. **Fail safe, never silent.**
    - Every error across Rust (`thiserror`) and Swift (`LocalizedError`) must carry an explanatory, actionable message (what failed, why, and what the user or developer can do).
    - If a macOS 27 point update changes an internal plist schema or breaks backend assumptions, fail gracefully (leave all items visible, show a clear diagnostic notice, preserve the recovery journal) rather than corrupting preferences.
12. **Clean quit & crash recovery.**
    - Normal termination (`applicationWillTerminate`, `SIGTERM`, `SIGINT`) must restore all Barwise-hidden switches before exiting.
    - On every launch, check for an uncommitted/open recovery journal before applying new hiding state.

---

## P1 — Architecture & Code Quality

13. **Respect the Rust ↔ Swift boundary.**
    - **Rust (`barwise-core`)**: pure domain logic, layout solver, binary plist codec, recovery journal, theme/contrast math, config persistence. No AppKit/CoreGraphics calls, `#![forbid(unsafe_code)]` in domain modules.
    - **Swift (AppKit + SwiftUI)**: UI views, `NSStatusItem`, `NSPanel`, overlay windows, `AXUIElement`, `CFPreferences`, `NSOpenPanel` bookmarks, `SMAppService`. Keep business logic out of SwiftUI views.
14. **Swappable `VisibilityBackend`.**
    - All hiding/ordering calls must pass through a clean `VisibilityBackend` protocol so future macOS 27.x changes can be isolated to one adapter.
15. **Stable code-signing identity for VM testing.**
    - Always bundle `Barwise.app` with a consistent bundle ID (`com.barwise.app`) and stable designated requirement (or local signing cert) so macOS 27 Accessibility and bookmark grants survive rebuilds in the VM.
16. **Fast, reliable tests & near-zero runtime error discipline.**
    - **No panics / force-unwraps in production:** Rust domain code uses `#![forbid(unsafe_code)]`, zero `.unwrap()` / `.expect()` outside tests, and typed `BarwiseError`. Swift production code uses Swift 6 strict concurrency (`StrictConcurrency`) with zero force-unwraps (`!`) or unchecked `try!`.
    - **Zero flaky waits in unit tests:** Swift coordinators must depend on injected protocols (`VisibilityBackend`, `AccessibilityClient`, `WorkspaceObserver`, `Clock`, `ScreenProvider`) and use a virtual `MockClock` (never real `Task.sleep()` waits).
    - **Run the fast test gate after every improvement:** Execute `./scripts/test-all.sh` (Rust `clippy -D warnings` + `cargo test` with bounded `proptest` invariants + `swift test` with mocks and UniFFI contract tests, target **< 5–8s**) before considering any change complete.
    - **Keep `graphify update .` fresh** after completing substantial tasks.
