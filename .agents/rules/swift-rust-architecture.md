---
description: Enforces SwiftUI + AppKit + Rust modular boundaries, pure SwiftPM tooling, v1 privacy limits, and naming hygiene.
---

# SwiftUI + AppKit + Rust Architecture Rule

1. **Respect the 3-layer boundary:**
   - **Rust (`rust/barwise-core`):** Pure domain logic—section/layout solver, binary plist surgical patcher, atomic crash-recovery WAL journal, theme/contrast math, and window-frame geometry filtering. Keep `#![forbid(unsafe_code)]` in domain modules and test thoroughly via `cargo test` on the host.
   - **AppKit (`macos/Sources/Barwise/`):** Thin OS integration (`NSStatusItem`, `NSPanel`, per-display overlay `NSWindow`, `AXUIElement`, `CFPreferences`, `NSOpenPanel` bookmarks, `SMAppService`). Isolate all hiding/ordering behind a swappable `VisibilityBackend` protocol.
   - **SwiftUI (`macos/Sources/Barwise/UI/`):** Presentation only—no direct `AXUIElement`, `CFPreferences`, or raw FFI byte manipulation inside views.
2. **Pure SwiftPM + UniFFI:**
   - Use `macos/Package.swift` + `scripts/bundle-app.sh` (do not add XcodeGen or checked-in `.xcodeproj` files).
   - Keep UniFFI error types (`BarwiseError`) descriptive and actionable across both Rust and Swift.
3. **v1 Zero Screen Recording:**
   - Never import `ScreenCaptureKit` or call screen-capture APIs in v1. Barwise Bar renders crisp app icons (`NSRunningApplication` / `NSWorkspace`) and SF Symbols.
4. **Journal before mutate:**
   - Every system menu bar switch mutation must be durably written to `barwise-core::journal` before applying, and `CFPreferencesAppSynchronize` must run before every plist read.
5. **Naming hygiene & language:**
   - Use English for all code, comments, and docs.
   - Never mention any competing commercial menu bar app's trademarked name anywhere in this repository.
