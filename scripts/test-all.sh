#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
START_TS="$(python3 -c 'import time; print(time.monotonic())')"

echo "=== [1/4] Rust clippy (-D warnings) ==="
cargo clippy --manifest-path "$ROOT_DIR/rust/Cargo.toml" --all-targets -- -D warnings

echo "=== [2/4] Rust tests (unit + proptest) ==="
cargo test --manifest-path "$ROOT_DIR/rust/Cargo.toml"

echo "=== [3/4] Sync Rust staticlib & UniFFI bindings (incremental) ==="
"$ROOT_DIR/scripts/build-rust.sh" --debug

echo "=== [4/4] Swift build & Swift Testing suite (arm64, host-safe) ==="
swift build --package-path "$ROOT_DIR/macos" --arch arm64
swift test --package-path "$ROOT_DIR/macos" --arch arm64

ELAPSED="$(python3 -c "import time; print(f'{time.monotonic() - float(\"$START_TS\"):.2f}')")"
echo "=== Barwise test gate PASSED in ${ELAPSED}s ==="
