#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MACOS_DIR="$ROOT_DIR/macos"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/Barwise.app"

CONFIGURATION="release"
DISTRIBUTION=0
VERSION_OVERRIDE=""
BUILD_NUMBER_OVERRIDE=""
PUBLIC_ED_KEY_OVERRIDE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug)
      CONFIGURATION="debug"
      shift
      ;;
    --release)
      CONFIGURATION="release"
      shift
      ;;
    --distribution)
      DISTRIBUTION=1
      CONFIGURATION="release"
      shift
      ;;
    --version)
      VERSION_OVERRIDE="${2:-}"
      shift 2
      ;;
    --build-number)
      BUILD_NUMBER_OVERRIDE="${2:-}"
      shift 2
      ;;
    --public-ed-key)
      PUBLIC_ED_KEY_OVERRIDE="${2:-}"
      shift 2
      ;;
    -h|--help)
      cat <<'EOF'
Usage: bundle-app.sh [--release|--debug] [--distribution]
                     [--version X.Y.Z] [--build-number N] [--public-ed-key KEY]

Options:
  --release         Build release configuration (default)
  --debug           Build debug configuration
  --distribution    Sign with Hardened Runtime + Apple secure timestamp (Developer ID)
  --version         Override CFBundleShortVersionString in bundled Info.plist
  --build-number    Override CFBundleVersion in bundled Info.plist
  --public-ed-key   Override SUPublicEDKey in bundled Info.plist
EOF
      exit 0
      ;;
    *)
      echo "Error: unknown argument '$1'. Run with --help for usage." >&2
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
  if [[ -n "${APPLE_SIGNING_IDENTITY:-}" ]]; then
    echo "$APPLE_SIGNING_IDENTITY"
    return 0
  fi

  if [[ "$DISTRIBUTION" -eq 1 ]]; then
    echo "Error: --distribution requires BARWISE_SIGN_IDENTITY or APPLE_SIGNING_IDENTITY (Developer ID Application)." >&2
    exit 1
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
echo "[bundle-app] Signing mode: $([[ "$DISTRIBUTION" -eq 1 ]] && echo 'distribution (Hardened Runtime + timestamp)' || echo 'local dev/VM')"
echo "[bundle-app] Using signing identity: $SIGN_IDENTITY"

# Verify identity exists in Keychain before spending time compiling
if ! security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$SIGN_IDENTITY\""; then
  echo "Error: Signing identity '$SIGN_IDENTITY' not found in valid codesigning identities." >&2
  echo "Run: security find-identity -v -p codesigning" >&2
  exit 1
fi

echo "[bundle-app] Step 1/5: Building Rust core ($CONFIGURATION, aarch64-apple-darwin)..."
"$ROOT_DIR/scripts/build-rust.sh" "--$CONFIGURATION"

echo "[bundle-app] Step 2/5: Building Swift executable ($CONFIGURATION, arm64)..."
swift build --package-path "$MACOS_DIR" -c "$CONFIGURATION" --arch arm64 --product Barwise

BIN_DIR="$(swift build --package-path "$MACOS_DIR" -c "$CONFIGURATION" --arch arm64 --show-bin-path)"
EXECUTABLE="$BIN_DIR/Barwise"
SPARKLE_FRAMEWORK_SRC="$BIN_DIR/Sparkle.framework"
INFO_PLIST="$MACOS_DIR/Resources/Info.plist"
APP_ICON_BUNDLE="$MACOS_DIR/Resources/AppIcon.icon"

if [[ ! -x "$EXECUTABLE" ]]; then
  echo "Error: built Barwise executable not found at $EXECUTABLE" >&2
  exit 1
fi
if [[ ! -d "$SPARKLE_FRAMEWORK_SRC" ]]; then
  echo "Error: Sparkle.framework not found at $SPARKLE_FRAMEWORK_SRC" >&2
  exit 1
fi
if [[ ! -f "$INFO_PLIST" ]]; then
  echo "Error: Info.plist not found at $INFO_PLIST" >&2
  exit 1
fi
if [[ ! -d "$APP_ICON_BUNDLE" ]]; then
  echo "Error: AppIcon.icon bundle not found at $APP_ICON_BUNDLE" >&2
  exit 1
fi

echo "[bundle-app] Step 3/5: Assembling $APP_BUNDLE (Liquid Glass AppIcon + Sparkle.framework)..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/Frameworks"
cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/Barwise"
cp "$INFO_PLIST" "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

# Optional Info.plist overrides for release automation
BUNDLED_PLIST="$APP_BUNDLE/Contents/Info.plist"
if [[ -n "$VERSION_OVERRIDE" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION_OVERRIDE" "$BUNDLED_PLIST"
fi
if [[ -n "$BUILD_NUMBER_OVERRIDE" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER_OVERRIDE" "$BUNDLED_PLIST"
fi
if [[ -n "$PUBLIC_ED_KEY_OVERRIDE" ]]; then
  /usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $PUBLIC_ED_KEY_OVERRIDE" "$BUNDLED_PLIST"
fi

# Embed Sparkle.framework preserving macOS framework symlinks
SPARKLE_FRAMEWORK_DST="$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
ditto "$SPARKLE_FRAMEWORK_SRC" "$SPARKLE_FRAMEWORK_DST"

# Barwise is non-sandboxed; remove unused Sparkle sandbox XPC services per Sparkle official docs
rm -rf "$SPARKLE_FRAMEWORK_DST/Versions/B/XPCServices" "$SPARKLE_FRAMEWORK_DST/XPCServices"

# Ensure the executable searches Contents/Frameworks at runtime
if ! otool -l "$APP_BUNDLE/Contents/MacOS/Barwise" | grep -Fq "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BUNDLE/Contents/MacOS/Barwise"
fi

PARTIAL_ICON_PLIST="$BUILD_DIR/AppIcon-partial-info.plist"
ACTOOL_LOG="$BUILD_DIR/actool.log"
if ! xcrun actool \
  "$APP_ICON_BUNDLE" \
  --compile "$APP_BUNDLE/Contents/Resources" \
  --output-format human-readable-text \
  --notices --warnings --errors \
  --output-partial-info-plist "$PARTIAL_ICON_PLIST" \
  --app-icon AppIcon \
  --include-all-app-icons \
  --enable-on-demand-resources NO \
  --development-region en \
  --target-device mac \
  --minimum-deployment-target 26.0 \
  --platform macosx >"$ACTOOL_LOG" 2>&1; then
  echo "Error: Failed to compile $APP_ICON_BUNDLE with actool:" >&2
  cat "$ACTOOL_LOG" >&2
  exit 1
fi
rm -f "$PARTIAL_ICON_PLIST" "$ACTOOL_LOG"

if [[ ! -f "$APP_BUNDLE/Contents/Resources/Assets.car" || ! -f "$APP_BUNDLE/Contents/Resources/AppIcon.icns" ]]; then
  echo "Error: actool did not emit expected Assets.car and AppIcon.icns into $APP_BUNDLE/Contents/Resources" >&2
  exit 1
fi

ARCH_INFO="$(file "$APP_BUNDLE/Contents/MacOS/Barwise")"
echo "[bundle-app] Binary architecture: $ARCH_INFO"
if [[ "$ARCH_INFO" != *"arm64"* ]]; then
  echo "Error: Barwise binary is not arm64: $ARCH_INFO" >&2
  exit 1
fi

echo "[bundle-app] Step 4/5: Signing Sparkle.framework and Barwise.app inside-out (no --deep)..."
SIGN_FLAGS=(--force --sign "$SIGN_IDENTITY")
if [[ "$DISTRIBUTION" -eq 1 ]]; then
  SIGN_FLAGS+=(--options runtime --timestamp)
else
  SIGN_FLAGS+=(--timestamp=none)
fi

# Sign nested Sparkle helpers inside-out per Sparkle documentation
if [[ -e "$SPARKLE_FRAMEWORK_DST/Versions/B/Autoupdate" ]]; then
  codesign "${SIGN_FLAGS[@]}" "$SPARKLE_FRAMEWORK_DST/Versions/B/Autoupdate"
fi
if [[ -d "$SPARKLE_FRAMEWORK_DST/Versions/B/Updater.app" ]]; then
  codesign "${SIGN_FLAGS[@]}" "$SPARKLE_FRAMEWORK_DST/Versions/B/Updater.app"
fi
codesign "${SIGN_FLAGS[@]}" "$SPARKLE_FRAMEWORK_DST"
codesign "${SIGN_FLAGS[@]}" "$APP_BUNDLE"

echo "[bundle-app] Step 5/5: Verifying code signature and designated requirement..."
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
if [[ "$DISTRIBUTION" -eq 0 ]]; then
  echo "[bundle-app] Next step: run ./scripts/deploy-vm.sh for macOS 27 UTM VM instructions."
fi
