#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUST_DIR="$ROOT_DIR/rust"
MACOS_DIR="$ROOT_DIR/macos"

PROFILE="debug"
CARGO_PROFILE_FLAG=""
FORCE=0

for arg in "$@"; do
  case "$arg" in
    --release)
      PROFILE="release"
      CARGO_PROFILE_FLAG="--release"
      ;;
    --debug)
      PROFILE="debug"
      CARGO_PROFILE_FLAG=""
      ;;
    --force)
      FORCE=1
      ;;
    -h|--help)
      echo "Usage: $0 [--debug|--release] [--force]"
      exit 0
      ;;
    *)
      echo "Error: unknown argument '$arg'. Use --debug, --release, or --force." >&2
      exit 2
      ;;
  esac
done

TARGET_TRIPLE="aarch64-apple-darwin"
LIB_DIR="$MACOS_DIR/Artifacts/lib"
SWIFT_OUT_DIR="$MACOS_DIR/Sources/BarwiseCoreBindings"
C_OUT_DIR="$MACOS_DIR/Sources/CBarwiseCoreFFI"
STAMP_FILE="$MACOS_DIR/Artifacts/.rust-build-$PROFILE.stamp"

mkdir -p "$LIB_DIR" "$SWIFT_OUT_DIR" "$C_OUT_DIR"

needs_rebuild() {
  if [[ "$FORCE" -eq 1 ]]; then
    return 0
  fi
  if [[ ! -f "$LIB_DIR/libbarwise_core.a" ]] || \
     [[ ! -f "$STAMP_FILE" ]] || \
     [[ ! -f "$SWIFT_OUT_DIR/barwise_core.swift" ]] || \
     [[ ! -f "$C_OUT_DIR/barwise_coreFFI.h" ]] || \
     [[ ! -f "$C_OUT_DIR/module.modulemap" ]]; then
    return 0
  fi
  if find "$RUST_DIR/Cargo.toml" "$RUST_DIR/Cargo.lock" "$RUST_DIR/barwise-core" "$RUST_DIR/uniffi-bindgen" \
       -type f -newer "$STAMP_FILE" 2>/dev/null | grep -q .; then
    return 0
  fi
  return 1
}

if ! needs_rebuild; then
  echo "[build-rust] Up-to-date ($PROFILE, $TARGET_TRIPLE); skipping Rust rebuild."
  exit 0
fi

echo "[build-rust] Building barwise-core ($PROFILE, $TARGET_TRIPLE)..."
cargo build \
  --manifest-path "$RUST_DIR/Cargo.toml" \
  -p barwise-core \
  --target "$TARGET_TRIPLE" \
  $CARGO_PROFILE_FLAG

TARGET_OUT="$RUST_DIR/target/$TARGET_TRIPLE/$PROFILE"
STATIC_LIB="$TARGET_OUT/libbarwise_core.a"
DYLIB="$TARGET_OUT/libbarwise_core.dylib"

if [[ ! -f "$STATIC_LIB" ]] || [[ ! -f "$DYLIB" ]]; then
  echo "Error: expected Rust build outputs missing under $TARGET_OUT" >&2
  exit 1
fi

TMP_GEN_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_GEN_DIR"' EXIT

echo "[build-rust] Generating UniFFI Swift & C bindings..."
(
  cd "$RUST_DIR"
  cargo run \
    --manifest-path "$RUST_DIR/Cargo.toml" \
    --bin uniffi-bindgen \
    -- generate \
    --language swift \
    --out-dir "$TMP_GEN_DIR" \
    "$DYLIB"
)

rm -f "$SWIFT_OUT_DIR"/*.swift
rm -f "$C_OUT_DIR"/*.h "$C_OUT_DIR"/*.modulemap

cp "$TMP_GEN_DIR"/*.swift "$SWIFT_OUT_DIR/"
cp "$TMP_GEN_DIR"/*.h "$C_OUT_DIR/"

# SwiftPM expects module.modulemap inside the C module target directory.
MODULEMAP_SRC="$(find "$TMP_GEN_DIR" -maxdepth 1 -name '*.modulemap' | head -n 1)"
if [[ -z "$MODULEMAP_SRC" ]]; then
  echo "Error: uniffi-bindgen did not emit a .modulemap file in $TMP_GEN_DIR" >&2
  exit 1
fi
cp "$MODULEMAP_SRC" "$C_OUT_DIR/module.modulemap"

cp "$STATIC_LIB" "$LIB_DIR/libbarwise_core.a"
rm -f "$MACOS_DIR/Artifacts/.rust-build-"*.stamp
touch "$STAMP_FILE"

echo "[build-rust] Synced staticlib and UniFFI bindings ($PROFILE, $TARGET_TRIPLE)."
