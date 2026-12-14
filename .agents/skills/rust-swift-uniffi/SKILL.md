---
name: rust-swift-uniffi
description: >-
  Build the Rust core crate (barwise-core) for Apple Silicon (aarch64-apple-darwin),
  regenerate UniFFI Swift bindings, and verify both Rust and Swift host builds and unit tests.
  Use this skill whenever editing Rust FFI exports, adding new core modules, or syncing Swift bindings.
---

# Rust ↔ Swift UniFFI Build & Sync Skill

Follow this procedure whenever modifying `rust/barwise-core` or its UniFFI interface so Rust static libraries and Swift bindings never drift.

## Prerequisites

- Host toolchain: Rust (`aarch64-apple-darwin` target) and Xcode 26.3 Swift toolchain.
- Never launch `Barwise.app` on the host—only build and run host unit tests.

## Steps

1. **Run Rust static checks & unit tests first:**
   ```bash
   cd rust
   cargo clippy --all-targets -- -D warnings
   cargo test
   ```
2. **Build `barwise-core` and regenerate UniFFI bindings:**
   ```bash
   ./scripts/build-rust.sh
   ```
   Verify that `scripts/build-rust.sh`:
   - Compiles `libbarwise_core.a` for `aarch64-apple-darwin`.
   - Generates matching Swift bindings into `macos/Sources/BarwiseCoreBindings/` and C header + `module.modulemap` into `macos/Sources/CBarwiseCoreFFI/`.
3. **Build and test the Swift package on the host (non-UI tests only):**
   ```bash
   cd macos
   swift build --arch arm64
   swift test --arch arm64
   ```
4. **Verify zero FFI drift:**
   - Confirm generated Swift files compile cleanly with Swift 6 strict concurrency (`Sendable` / error bridging).
   - If any UniFFI symbol mismatch or linker error occurs, log the root cause and prevention rule in `docs/mistakes.md`.
5. **Update Graphify index after structural changes:**
   ```bash
   graphify update .
   ```
