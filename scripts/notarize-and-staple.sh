#!/usr/bin/env bash
set -euo pipefail

# Submits a macOS artifact (.zip or .dmg) to Apple's notarization service,
# dumps the full Apple notarytool log automatically on rejection, and staples
# the notarization ticket with bounded retries to absorb CloudKit CDN lag.

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: $0 <submit-artifact-path> [staple-target-path]" >&2
  exit 2
fi

SUBMIT_PATH="$1"
STAPLE_TARGET="${2:-$1}"

for var in APPLE_ID APPLE_PASSWORD APPLE_TEAM_ID; do
  if [[ -z "${!var:-}" ]]; then
    echo "Error: environment variable '$var' is required for notarization." >&2
    exit 1
  fi
done

if [[ ! -e "$SUBMIT_PATH" ]]; then
  echo "Error: artifact to notarize not found at $SUBMIT_PATH" >&2
  exit 1
fi
if [[ ! -e "$STAPLE_TARGET" ]]; then
  echo "Error: staple target not found at $STAPLE_TARGET" >&2
  exit 1
fi

TMP_JSON="$(mktemp "${RUNNER_TEMP:-/tmp}/notary-result.XXXXXX.json")"
trap 'rm -f "$TMP_JSON"' EXIT

echo "[notarize] Submitting $(basename "$SUBMIT_PATH") to Apple notarytool..."
set +e
xcrun notarytool submit "$SUBMIT_PATH" \
  --apple-id "$APPLE_ID" \
  --password "$APPLE_PASSWORD" \
  --team-id "$APPLE_TEAM_ID" \
  --wait \
  --output-format json > "$TMP_JSON"
SUBMIT_EXIT=$?
set -e

cat "$TMP_JSON"

PARSED="$(python3 - "$TMP_JSON" <<'PY'
import json, sys
from pathlib import Path
raw = Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace").strip()
try:
    data = json.loads(raw)
    print(data.get("id", ""))
    print(data.get("status", ""))
except Exception:
    print("")
    print("")
PY
)"
SUBMISSION_ID="$(printf '%s\n' "$PARSED" | sed -n '1p')"
STATUS="$(printf '%s\n' "$PARSED" | sed -n '2p')"

if [[ "$SUBMIT_EXIT" -ne 0 || "$STATUS" != "Accepted" ]]; then
  echo "Error: Notarization failed (exit=$SUBMIT_EXIT, status=${STATUS:-unknown}, id=${SUBMISSION_ID:-none})." >&2
  if [[ -n "$SUBMISSION_ID" ]]; then
    echo "[notarize] Fetching detailed Apple notarization log for $SUBMISSION_ID..." >&2
    xcrun notarytool log "$SUBMISSION_ID" \
      --apple-id "$APPLE_ID" \
      --password "$APPLE_PASSWORD" \
      --team-id "$APPLE_TEAM_ID" >&2 || true
  fi
  exit 1
fi

echo "[notarize] Accepted ($SUBMISSION_ID). Stapling $(basename "$STAPLE_TARGET")..."
MAX_STAPLE_ATTEMPTS=5
for attempt in $(seq 1 "$MAX_STAPLE_ATTEMPTS"); do
  if xcrun stapler staple "$STAPLE_TARGET"; then
    xcrun stapler validate "$STAPLE_TARGET"
    echo "[notarize] Stapled and validated: $STAPLE_TARGET"
    exit 0
  fi
  if [[ "$attempt" -lt "$MAX_STAPLE_ATTEMPTS" ]]; then
    echo "[notarize] Stapler attempt $attempt/$MAX_STAPLE_ATTEMPTS failed (Apple ticket CDN lag); retrying in 10s..." >&2
    sleep 10
  fi
done

echo "Error: Failed to staple $STAPLE_TARGET after $MAX_STAPLE_ATTEMPTS attempts." >&2
exit 1
