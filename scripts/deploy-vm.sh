#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/build/Barwise.app"
FAKE_ITEMS_BUNDLE="$ROOT_DIR/build/FakeItems.app"

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "Error: $APP_BUNDLE does not exist. Run ./scripts/bundle-app.sh first." >&2
  exit 1
fi

if [[ -f "$ROOT_DIR/local.env" ]]; then
  # shellcheck disable=SC1091
  source "$ROOT_DIR/local.env"
fi

if [[ -n "${BARWISE_VM_SSH_USER:-}" && -n "${BARWISE_VM_SHARE_MOUNT:-}" ]]; then
  echo "[deploy-vm] Direct UTM VM deployment via SSH + read-only shared folder (scripts/vm-run.sh deploy)"
  exec "$ROOT_DIR/scripts/vm-run.sh" deploy
elif [[ -n "${BARWISE_VM_SHARE_DIR:-}" ]]; then
  if [[ ! -d "$BARWISE_VM_SHARE_DIR" ]]; then
    echo "Error: BARWISE_VM_SHARE_DIR does not exist: $BARWISE_VM_SHARE_DIR" >&2
    exit 1
  fi
  echo "[deploy-vm] Copying Barwise.app to UTM shared directory: $BARWISE_VM_SHARE_DIR"
  rm -rf "$BARWISE_VM_SHARE_DIR/Barwise.app"
  ditto "$APP_BUNDLE" "$BARWISE_VM_SHARE_DIR/Barwise.app"
  if [[ -d "$FAKE_ITEMS_BUNDLE" ]]; then
    rm -rf "$BARWISE_VM_SHARE_DIR/FakeItems.app"
    ditto "$FAKE_ITEMS_BUNDLE" "$BARWISE_VM_SHARE_DIR/FakeItems.app"
    echo "[deploy-vm] Copied FakeItems.app to $BARWISE_VM_SHARE_DIR/FakeItems.app"
  fi
  echo "[deploy-vm] Copied to $BARWISE_VM_SHARE_DIR/Barwise.app"
elif [[ -n "${BARWISE_VM_SSH_TARGET:-}" ]]; then
  echo "[deploy-vm] Syncing Barwise.app to VM ~/Desktop via SSH: $BARWISE_VM_SSH_TARGET"
  rsync -az --delete "$APP_BUNDLE/" "${BARWISE_VM_SSH_TARGET}:Desktop/Barwise.app/"
  if [[ -d "$FAKE_ITEMS_BUNDLE" ]]; then
    rsync -az --delete "$FAKE_ITEMS_BUNDLE/" "${BARWISE_VM_SSH_TARGET}:Desktop/FakeItems.app/"
    echo "[deploy-vm] Synced FakeItems.app directly to ~/Desktop/FakeItems.app"
  fi
  echo "[deploy-vm] Synced directly to ~/Desktop/Barwise.app on $BARWISE_VM_SSH_TARGET"
else
  TRANSFER_ZIP="$ROOT_DIR/build/Barwise-VM-Transfer.zip"
  rm -f "$TRANSFER_ZIP"
  if [[ -d "$FAKE_ITEMS_BUNDLE" ]]; then
    (cd "$ROOT_DIR/build" && zip -qry "$(basename "$TRANSFER_ZIP")" Barwise.app FakeItems.app)
  else
    (cd "$ROOT_DIR/build" && zip -qry "$(basename "$TRANSFER_ZIP")" Barwise.app)
  fi
  echo "[deploy-vm] Manual VM transfer mode (configure BARWISE_VM_SHARE_DIR or BARWISE_VM_SSH_TARGET in local.env to automate)."
  echo "[deploy-vm] Verified single-file VM archive ready at: $TRANSFER_ZIP"
  echo "[deploy-vm] Barwise bundle ready at:   $APP_BUNDLE"
  if [[ -d "$FAKE_ITEMS_BUNDLE" ]]; then
    echo "[deploy-vm] FakeItems bundle ready at: $FAKE_ITEMS_BUNDLE"
  fi
fi

cat <<EOF

=== macOS 27 UTM VM Installation & Verification Steps (~/Desktop Workflow) ===
1. Transfer '$ROOT_DIR/build/Barwise-VM-Transfer.zip' onto '~/Desktop' inside your macOS 27 UTM VM
   (zipping prevents UTM folder drag/drop from dropping Contents/MacOS/Barwise — see M-015).
2. Inside the VM Terminal, extract cleanly onto '~/Desktop' and launch (NEVER on the host Mac):
     pkill -x Barwise || true
     pkill -x FakeItems || true
     rm -rf ~/Desktop/Barwise.app ~/Desktop/FakeItems.app
     unzip -qo ~/Desktop/Barwise-VM-Transfer.zip -d ~/Desktop
     codesign --verify --deep --strict ~/Desktop/Barwise.app ~/Desktop/FakeItems.app
     open ~/Desktop/FakeItems.app
     open ~/Desktop/Barwise.app
4. Open "Phase 1 Engine Inspector..." from the Barwise menu bar anchor icon to verify:
   - Accessibility + Two-File Plist Access grants
   - Hide / Reveal (Inline Expand & Option-click Always Hidden) on FakeItems + system controls
   - Cursor-free midpoint reordering in Positions tab (zero mouse movement)
   - Show While Frontmost (500ms dwell debounce) & Presentation Mode
   - Clean Quit restoration and kill -9 crash recovery
5. View live unified logs inside the VM:
     log show --last 5m --info --predicate 'subsystem == "com.barwise.app"'
EOF
