#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL_SCRIPTS="$ROOT_DIR/.agents/skills/premium-macos-dmg/scripts"
ARTWORK_DIR="$ROOT_DIR/build/dmg"
DIST_DIR="$ROOT_DIR/dist"

APP_PATH="$ROOT_DIR/build/Barwise.app"
OUTPUT_DMG=""
CAPTURE_VISUAL=0
OVERWRITE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      APP_PATH="${2:-}"
      shift 2
      ;;
    --output)
      OUTPUT_DMG="${2:-}"
      shift 2
      ;;
    --capture)
      CAPTURE_VISUAL=1
      shift
      ;;
    --overwrite)
      OVERWRITE=1
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage: package-dmg.sh [--app PATH] [--output PATH] [--capture] [--overwrite]

Builds and structurally verifies a premium drag-to-Applications DMG for Barwise
using the layout-first dmgbuild contract (.agents/skills/premium-macos-dmg).

Options:
  --app PATH      Path to compiled & signed Barwise.app (default: build/Barwise.app)
  --output PATH   Output DMG path (default: dist/Barwise-<version>-arm64.dmg)
  --capture       Open mounted Finder window and capture build/dmg/finder-actual.png
                  for local visual acceptance (requires logged-in macOS GUI session)
  --overwrite     Replace existing output DMG if present
EOF
      exit 0
      ;;
    *)
      echo "Error: unknown argument '$1'. Run with --help for usage." >&2
      exit 2
      ;;
  esac
done

if [[ ! -d "$APP_PATH" || ! -f "$APP_PATH/Contents/Info.plist" ]]; then
  echo "Error: valid Barwise.app not found at $APP_PATH. Run ./scripts/bundle-app.sh first." >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
if [[ -z "$OUTPUT_DMG" ]]; then
  OUTPUT_DMG="$DIST_DIR/Barwise-${VERSION}-arm64.dmg"
fi

mkdir -p "$ARTWORK_DIR" "$(dirname "$OUTPUT_DMG")"

if [[ -e "$OUTPUT_DMG" ]]; then
  if [[ "$OVERWRITE" -eq 1 ]]; then
    rm -f "$OUTPUT_DMG"
  else
    echo "Error: output DMG already exists at $OUTPUT_DMG (pass --overwrite to replace)." >&2
    exit 1
  fi
fi

echo "[package-dmg] Step 1/5: Inspecting compiled bundle ($APP_PATH)..."
python3 "$SKILL_SCRIPTS/inspect_project.py" \
  --root "$ROOT_DIR" \
  --app "$APP_PATH" \
  --output "$ARTWORK_DIR/inspection.json"

echo "[package-dmg] Step 2/5: Rendering 1x/2x background artwork & layout manifest..."
python3 "$SKILL_SCRIPTS/render_background.py" \
  --inspection "$ARTWORK_DIR/inspection.json" \
  --output-dir "$ARTWORK_DIR"

echo "[package-dmg] Step 3/5: Validating layout contract and icon safe zones..."
python3 "$SKILL_SCRIPTS/validate_layout.py" "$ARTWORK_DIR"

echo "[package-dmg] Step 4/5: Building native DMG with dmgbuild..."
MAX_DMG_ATTEMPTS=3
DMG_BUILT=0
for attempt in $(seq 1 "$MAX_DMG_ATTEMPTS"); do
  if python3 "$SKILL_SCRIPTS/build_dmg.py" \
    --app "$APP_PATH" \
    --artwork-dir "$ARTWORK_DIR" \
    --output "$OUTPUT_DMG"; then
    DMG_BUILT=1
    break
  fi
  rm -f "$OUTPUT_DMG"
  if [[ "$attempt" -lt "$MAX_DMG_ATTEMPTS" ]]; then
    echo "[package-dmg] dmgbuild attempt $attempt/$MAX_DMG_ATTEMPTS failed (transient hdiutil busy); retrying in 3s..." >&2
    sleep 3
  fi
done
if [[ "$DMG_BUILT" -ne 1 ]]; then
  echo "Error: dmgbuild failed after $MAX_DMG_ATTEMPTS attempts." >&2
  exit 1
fi

echo "[package-dmg] Step 5/5: Running structural DMG verification..."
VERIFY_ARGS=(
  "$OUTPUT_DMG"
  --layout "$ARTWORK_DIR/layout.json"
  --source-app "$APP_PATH"
)
if [[ "$CAPTURE_VISUAL" -eq 1 ]]; then
  VERIFY_ARGS+=(--capture "$ARTWORK_DIR/finder-actual.png")
fi
python3 "$SKILL_SCRIPTS/verify_dmg.py" "${VERIFY_ARGS[@]}"

OUTPUT_DIR="$(cd "$(dirname "$OUTPUT_DMG")" && pwd)"
SHA_FILE="$OUTPUT_DIR/SHA256SUMS.txt"
(
  cd "$OUTPUT_DIR"
  shasum -a 256 "$(basename "$OUTPUT_DMG")" > "$SHA_FILE"
)

echo ""
echo "[package-dmg] SUCCESS: $OUTPUT_DMG"
echo "[package-dmg] SHA-256: $(cat "$SHA_FILE")"
if [[ "$CAPTURE_VISUAL" -eq 1 ]]; then
  echo "[package-dmg] Visual capture saved to: $ARTWORK_DIR/finder-actual.png"
fi
