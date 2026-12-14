#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/build/Barwise.app"

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "Error: $APP_BUNDLE does not exist. Run ./scripts/bundle-app.sh first." >&2
  exit 1
fi

if [[ -f "$ROOT_DIR/local.env" ]]; then
  # shellcheck disable=SC1091
  source "$ROOT_DIR/local.env"
fi

if [[ -n "${BARWISE_VM_SHARE_DIR:-}" ]]; then
  if [[ ! -d "$BARWISE_VM_SHARE_DIR" ]]; then
    echo "Error: BARWISE_VM_SHARE_DIR does not exist: $BARWISE_VM_SHARE_DIR" >&2
    exit 1
  fi
  echo "[deploy-vm] Copying Barwise.app to UTM shared directory: $BARWISE_VM_SHARE_DIR"
  rm -rf "$BARWISE_VM_SHARE_DIR/Barwise.app"
  ditto "$APP_BUNDLE" "$BARWISE_VM_SHARE_DIR/Barwise.app"
  echo "[deploy-vm] Copied to $BARWISE_VM_SHARE_DIR/Barwise.app"
elif [[ -n "${BARWISE_VM_SSH_TARGET:-}" ]]; then
  echo "[deploy-vm] Syncing Barwise.app to VM via SSH: $BARWISE_VM_SSH_TARGET"
  rsync -az --delete "$APP_BUNDLE/" "${BARWISE_VM_SSH_TARGET}:/Applications/Barwise.app/"
  echo "[deploy-vm] Synced directly to /Applications/Barwise.app on $BARWISE_VM_SSH_TARGET"
else
  echo "[deploy-vm] Manual VM transfer mode (configure BARWISE_VM_SHARE_DIR or BARWISE_VM_SSH_TARGET in local.env to automate)."
  echo "[deploy-vm] Bundle ready at: $APP_BUNDLE"
fi

cat <<EOF

=== macOS 27 UTM VM Installation & Smoke-Test Steps ===
1. Transfer '$APP_BUNDLE' into your macOS 27 UTM VM.
2. Inside the VM, ALWAYS copy it into /Applications/Barwise.app before launching
   (never run from Desktop, Downloads, or a mounted VirtioFS folder — see M-006):
     rm -rf /Applications/Barwise.app && ditto Barwise.app /Applications/Barwise.app
3. Launch /Applications/Barwise.app inside the VM (NEVER on the host Mac).
4. Use the Barwise menu bar anchor icon ("Phase 0 Diagnostics") to test:
   - UniFFI Core Health & Round-Trip Check
   - Two-File Plist Access (NSOpenPanel + bookmarks) & Export Sanitized Fixtures
   - Overlay Level Probe HUD (find exact CGWindowLevel behind MenuBarAgent text/icons across Spaces)
5. View live unified logs inside the VM:
     log show --last 5m --info --predicate 'subsystem == "com.barwise.app"'
EOF
