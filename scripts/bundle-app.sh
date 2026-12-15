#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MACOS_DIR="$ROOT_DIR/macos"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/Barwise.app"

CONFIGURATION="release"
for arg in "$@"; do
  case "$arg" in
    --debug)
      CONFIGURATION="debug"
      ;;
    --release)
      CONFIGURATION="release"
      ;;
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

# Load optional local.env overrides (never committed)
if [[ -f "$ROOT_DIR/local.env" ]]; then
  # shellcheck disable=SC1091
  source "$ROOT_DIR/local.env"
fi

resolve_signing_identity() {
  if [[ -n "${BARWISE_SIGN_IDENTITY:-}" ]]; then
    echo "$BARWISE_SIGN_IDENTITY"
    return 0
  fi

  local all_matches count detected
  all_matches="$(
    security find-identity -v -p codesigning 2>/dev/null \
      | awk -F'"' '/Apple Development:/ { print $2 }'
  )"
  count="$(printf '%s\n' "$all_matches" | sed '/^$/d' | wc -l | tr -d ' ')"
  detected="$(printf '%s\n' "$all_matches" | head -n 1)"

  if [[ -n "$detected" ]]; then
    if [[ "$count" -gt 1 ]]; then
      echo "[bundle-app] WARNING: Multiple ($count) 'Apple Development:' certificates found and BARWISE_SIGN_IDENTITY is unset." >&2
      echo "[bundle-app]          Pin BARWISE_SIGN_IDENTITY in local.env so macOS 27.3+ System & App Protection Override grants never reset." >&2
    fi
    echo "$detected"
    return 0
  fi

  cat >&2 <<'EOF'
Error: No named code-signing certificate was found for Barwise.app.

Why: Plain ad-hoc signing changes CDHash on every build and resets macOS 27
Accessibility / bookmark grants in your UTM VM (see docs/mistakes.md M-005).

How to fix (pick one):
  1. Sign in with an Apple ID in Xcode Settings -> Accounts to create an
     "Apple Development" certificate (auto-detected automatically), OR
  2. Create a local self-signed Code Signing certificate in Keychain Access:
     - Keychain Access -> Certificate Assistant -> Create a Certificate...
     - Name: "Barwise Dev", Identity Type: Self Signed Root,
       Certificate Type: Code Signing
     - Copy local.env.example to local.env and set:
       BARWISE_SIGN_IDENTITY="Barwise Dev"
     - Export the public .cer and trust it inside the macOS 27 UTM VM.
EOF
  exit 1
}

SIGN_IDENTITY="$(resolve_signing_identity)"
echo "[bundle-app] Using signing identity: $SIGN_IDENTITY"

# Verify identity exists in Keychain before spending time compiling
if ! security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$SIGN_IDENTITY\""; then
  echo "Error: Signing identity '$SIGN_IDENTITY' not found in valid codesigning identities." >&2
  echo "Run: security find-identity -v -p codesigning" >&2
  exit 1
fi

echo "[bundle-app] Step 1/4: Building Rust core ($CONFIGURATION, aarch64-apple-darwin)..."
"$ROOT_DIR/scripts/build-rust.sh" "--$CONFIGURATION"

echo "[bundle-app] Step 2/4: Building Swift executable ($CONFIGURATION, arm64)..."
swift build --package-path "$MACOS_DIR" -c "$CONFIGURATION" --arch arm64 --product Barwise

BIN_DIR="$(swift build --package-path "$MACOS_DIR" -c "$CONFIGURATION" --arch arm64 --show-bin-path)"
EXECUTABLE="$BIN_DIR/Barwise"
INFO_PLIST="$MACOS_DIR/Resources/Info.plist"

if [[ ! -x "$EXECUTABLE" ]]; then
  echo "Error: built Barwise executable not found at $EXECUTABLE" >&2
  exit 1
fi
if [[ ! -f "$INFO_PLIST" ]]; then
  echo "Error: Info.plist not found at $INFO_PLIST" >&2
  exit 1
fi

echo "[bundle-app] Step 3/4: Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/Barwise"
cp "$INFO_PLIST" "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

ARCH_INFO="$(file "$APP_BUNDLE/Contents/MacOS/Barwise")"
echo "[bundle-app] Binary architecture: $ARCH_INFO"
if [[ "$ARCH_INFO" != *"arm64"* ]]; then
  echo "Error: Barwise binary is not arm64: $ARCH_INFO" >&2
  exit 1
fi

echo "[bundle-app] Step 4/4: Signing and verifying $APP_BUNDLE..."
codesign \
  --force \
  --deep \
  --timestamp=none \
  --sign "$SIGN_IDENTITY" \
  "$APP_BUNDLE"

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
DESIGNATED_REQ="$(codesign -d -r - "$APP_BUNDLE" 2>&1 || true)"
echo "[bundle-app] Designated requirement:"
echo "$DESIGNATED_REQ"
if [[ "$DESIGNATED_REQ" != *'identifier "com.barwise.app"'* ]]; then
  echo "Error: Designated requirement missing identifier \"com.barwise.app\" — macOS 27.3+ grants will not persist across rebuilds." >&2
  exit 1
fi

echo ""
echo "[bundle-app] SUCCESS: $APP_BUNDLE"
echo "[bundle-app] SAFETY REMINDER: NEVER launch Barwise.app on this host Mac."
echo "[bundle-app] Next step: run ./scripts/deploy-vm.sh for macOS 27 UTM VM instructions."
