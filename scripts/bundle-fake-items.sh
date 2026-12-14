#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MACOS_DIR="$ROOT_DIR/macos"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/FakeItems.app"

CONFIGURATION="release"
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIGURATION="debug" ;;
    --release) CONFIGURATION="release" ;;
    -h|--help)
      echo "Usage: $0 [--release|--debug]"
      exit 0
      ;;
    *)
      echo "Error: unknown argument '$arg'. Use --release or --debug." >&2
      exit 2
      ;;
  esac
done

if [[ -f "$ROOT_DIR/local.env" ]]; then
  # shellcheck disable=SC1091
  source "$ROOT_DIR/local.env"
fi

resolve_signing_identity() {
  if [[ -n "${BARWISE_SIGN_IDENTITY:-}" ]]; then
    echo "$BARWISE_SIGN_IDENTITY"
    return 0
  fi

  local detected
  detected="$(
    security find-identity -v -p codesigning 2>/dev/null \
      | awk -F'"' '/Apple Development:/ { print $2; exit }'
  )"

  if [[ -n "$detected" ]]; then
    echo "$detected"
    return 0
  fi

  echo "Error: No named code-signing certificate found. Configure BARWISE_SIGN_IDENTITY in local.env." >&2
  exit 1
}

SIGN_IDENTITY="$(resolve_signing_identity)"
echo "[bundle-fake-items] Using signing identity: $SIGN_IDENTITY"

echo "[bundle-fake-items] Step 1/3: Building FakeItems ($CONFIGURATION, arm64)..."
swift build --package-path "$MACOS_DIR" -c "$CONFIGURATION" --arch arm64 --product FakeItems

BIN_DIR="$(swift build --package-path "$MACOS_DIR" -c "$CONFIGURATION" --arch arm64 --show-bin-path)"
EXECUTABLE="$BIN_DIR/FakeItems"
INFO_PLIST="$MACOS_DIR/Resources/FakeItems-Info.plist"

if [[ ! -x "$EXECUTABLE" ]]; then
  echo "Error: built FakeItems executable not found at $EXECUTABLE" >&2
  exit 1
fi

echo "[bundle-fake-items] Step 2/3: Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/FakeItems"
cp "$INFO_PLIST" "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

ARCH_INFO="$(file "$APP_BUNDLE/Contents/MacOS/FakeItems")"
if [[ "$ARCH_INFO" != *"arm64"* ]]; then
  echo "Error: FakeItems binary is not arm64: $ARCH_INFO" >&2
  exit 1
fi

echo "[bundle-fake-items] Step 3/3: Signing and verifying $APP_BUNDLE..."
codesign --force --deep --timestamp=none --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

echo ""
echo "[bundle-fake-items] SUCCESS: $APP_BUNDLE"
echo "[bundle-fake-items] SAFETY REMINDER: NEVER launch FakeItems.app on this host Mac."
echo "[bundle-fake-items] Copy onto ~/Desktop/FakeItems.app inside your macOS 27 UTM VM."
