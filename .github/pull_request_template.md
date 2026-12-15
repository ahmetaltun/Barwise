## Summary
<!-- Briefly describe what changed and why. -->

## Verification Checklist
- [ ] `./scripts/test-all.sh` passes locally with zero warnings (`clippy -D warnings`, Rust tests, SwiftPM `arm64` build & tests).
- [ ] `Barwise.app` was **not** launched on the development host Mac (runtime behavior tested inside a macOS 27 UTM VM when applicable).
- [ ] Changes adhere to [`docs/guard-rails.md`](../docs/guard-rails.md) (no `unsafe` in Rust domain code, no Swift force-unwraps, least-privilege permissions, naming hygiene).
- [ ] [`CHANGELOG.md`](../CHANGELOG.md) (`[Unreleased]`) and relevant docs were updated for user-facing changes.

## VM Verification Notes (if applicable)
<!-- macOS 27 build number and observed behavior in UTM VM, or "N/A — host-only / docs change". -->
