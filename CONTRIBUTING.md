# Contributing to Barwise

Thank you for your interest in contributing to Barwise. Barwise is a focused, native **macOS 27 (Golden Gate)** menu bar manager for **Apple Silicon (`arm64`)** built with **SwiftUI + AppKit + Rust**.

Before opening a pull request, please review the project's safety and architectural boundaries in [`docs/guard-rails.md`](docs/guard-rails.md) and [`docs/architecture.md`](docs/architecture.md).

---

## Critical Host Safety Rule

> **Never execute `Barwise.app` on your development host Mac.**
>
> Build, unit-test, and package on your host machine, and verify runtime behavior **only inside a macOS 27 (`arm64`) UTM Virtual Machine**. Never mutate your host Mac's menu bar preference plists or kill `MenuBarAgent` on the host.

---

## Development Environment

### Prerequisites
- Apple Silicon Mac (`arm64`)
- Rust toolchain with `aarch64-apple-darwin` target and `clippy`
- Xcode 26.3+ (Swift 6 toolchain and `actool` for `AppIcon.icon`)
- Python 3.12+ with `Pillow` and `dmgbuild` (only needed when packaging DMGs locally)
- A named local code-signing identity (`Apple Development:` in Xcode or a self-signed Code Signing certificate configured via `local.env`, see [`local.env.example`](local.env.example)) so macOS 27 TCC grants persist across rebuilds in your VM

### Local Build & Fast Test Gate

Run the host-safe test gate before every commit and pull request:

```bash
# Tier 1: Rust clippy (-D warnings) + Rust unit & property tests
# Tier 2: UniFFI binding sync + SwiftPM arm64 build + Swift Testing suite
./scripts/test-all.sh
```

Useful development commands:

```bash
# Regenerate Rust staticlib and UniFFI Swift/C bindings after Rust FFI changes
./scripts/build-rust.sh

# Assemble and sign build/Barwise.app (never run it on host)
./scripts/bundle-app.sh

# Build the FakeItems VM verification fixture app
./scripts/bundle-fake-items.sh

# Deploy and run automated verification inside your macOS 27 UTM VM
./scripts/vm-verify.sh
```

---

## Code & Design Standards

1. **Scope discipline:** Keep changes focused on Barwise's two core pillars — **Menu Bar Customization** and the **Toggleable Secondary Bar ("Barwise Bar")**. Do not add Intel (`x86_64`) targets, legacy macOS 13–26 `CGWindowList` workarounds, telemetry, or Screen Recording entitlements in v1.
2. **Rust ↔ Swift boundary:**
   - Pure domain logic, state machines, plist codecs, WAL recovery, fuzzy search, geometry, and theme/config math belong in `rust/barwise-core` (`#![forbid(unsafe_code)]`, zero `.unwrap()` / `.expect()` in production code).
   - Pure Swift coordinators and protocol mocks belong in `macos/Sources/BarwiseKit` (Swift 6 strict concurrency, zero force-unwraps `!`, virtual `MockClock` with zero flaky `Task.sleep` waits in tests).
   - macOS AppKit/SwiftUI views and OS adapters belong in `macos/Sources/Barwise`.
3. **Crash-safe mutations:** Any system menu bar switch change must be journaled in `barwise-core::journal` *before* mutation and cleanly restored on quit or crash recovery.
4. **Naming hygiene:** Use English everywhere and never reference third-party commercial menu bar products by trademarked name in code, comments, UI copy, docs, or commit messages.
5. **Explanatory errors:** Return actionable `BarwiseError` / `LocalizedError` messages that explain what failed and how to resolve it.

---

## Submitting Issues & Pull Requests

- **Bug reports & feature requests:** Use the GitHub issue forms under [Issues](https://github.com/ahmetaltun/Barwise/issues/new/choose). For bugs, attach a redacted **Diagnostic Report** exported from **Barwise Settings → Backup & Troubleshooting** whenever possible.
- **Security issues:** Report privately via [`SECURITY.md`](SECURITY.md) — never open a public issue.
- **Pull requests:**
  - Keep PRs focused and well-scoped.
  - Ensure `./scripts/test-all.sh` passes cleanly with zero warnings.
  - Update [`CHANGELOG.md`](CHANGELOG.md) under `[Unreleased]` for user-facing changes.
  - Note whether runtime changes were verified in a macOS 27 UTM VM (including the macOS 27 build number).

By contributing to Barwise, you agree that your contributions will be licensed under the [MIT License](LICENSE).
