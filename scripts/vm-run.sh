#!/usr/bin/env bash
set -euo pipefail

# Host-side controller for deploying and testing Barwise directly inside the
# active macOS 27 UTM VM over SSH + read-only VirtioFS shared folder.
# NEVER executes Barwise.app on the host machine.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CALLER_VM_SSH_HOST="${BARWISE_VM_SSH_HOST:-}"
if [[ -f "$ROOT_DIR/local.env" ]]; then
  # shellcheck disable=SC1091
  source "$ROOT_DIR/local.env"
fi

VM_USER="${BARWISE_VM_SSH_USER:-Test}"
VM_KEY="${BARWISE_VM_SSH_KEY:-$HOME/.ssh/barwise_vm_ed25519}"
VM_BRIDGE_IF="${BARWISE_VM_BRIDGE_IF:-bridge100}"
VM_SHARE_MOUNT="${BARWISE_VM_SHARE_MOUNT:-/Volumes/My Shared Files/Barwise}"
VM_HOST="${CALLER_VM_SSH_HOST:-${BARWISE_VM_SSH_HOST:-}}"

resolve_vm_host() {
  if [[ -n "$VM_HOST" ]]; then
    echo "$VM_HOST"
    return 0
  fi

  local candidates=("$VM_BRIDGE_IF")
  local iface
  for iface in $(ifconfig -l 2>/dev/null | tr ' ' '\n' | grep '^bridge10'); do
    if [[ "$iface" != "$VM_BRIDGE_IF" ]]; then
      candidates+=("$iface")
    fi
  done

  local discovered=""
  for iface in "${candidates[@]}"; do
    discovered="$(discover_bridge_peer "$iface")"
    if [[ -z "$discovered" ]]; then
      ping6 -c 1 "ff02::1%${iface}" >/dev/null 2>&1 || true
      discovered="$(discover_bridge_peer "$iface")"
    fi
    if [[ -n "$discovered" ]]; then
      echo "$discovered"
      return 0
    fi
  done

  echo "Error: Could not discover an active UTM VM IPv6 link-local peer on ${candidates[*]}." >&2
  echo "Ensure the macOS 27 UTM VM is running with a Shared/Host-Only NIC, or set BARWISE_VM_SSH_HOST in local.env." >&2
  exit 1
}

discover_bridge_peer() {
  local iface="${1:-$VM_BRIDGE_IF}"
  ndp -an 2>/dev/null | awk -v iface="$iface" '
    $1 ~ ("^fe80::.*%" iface "$") && $2 ~ /:/ && $4 != "permanent" {
      print $1; exit
    }
  '
}

vm_ssh() {
  local target_host
  target_host="$(resolve_vm_host)"
  ssh \
    -i "$VM_KEY" \
    -o BatchMode=yes \
    -o ConnectTimeout=5 \
    -o StrictHostKeyChecking=accept-new \
    "${VM_USER}@${target_host}" "$@"
}

usage() {
  cat <<EOF
Usage: $(basename "$0") <command> [args...]

Commands:
  deploy             Copy build/Barwise.app (+ FakeItems.app) from the VM read-only share
                     onto ~/Desktop, verify codesign, launch both, and print startup logs.
  restart            Restart ~/Desktop/FakeItems.app and ~/Desktop/Barwise.app inside the VM.
  quit               Cleanly quit Barwise (SIGTERM) and FakeItems inside the VM.
  crash              Force-kill Barwise with SIGKILL (-9) to test WAL crash recovery.
  logs [window]      Show com.barwise.app unified logs from the VM (default window: 2m).
  status             Show VM OS version, active processes, and ~/Desktop bundle status.
  host               Print the resolved VM SSH target.
  exec <command>     Run a shell command directly inside the macOS 27 VM.
EOF
}

cmd="${1:-}"
shift || true

case "$cmd" in
  host)
    echo "${VM_USER}@$(resolve_vm_host)"
    ;;
  status)
    vm_ssh '
      echo "=== VM OS ==="
      sw_vers
      echo "=== PROCESSES ==="
      pgrep -fl "Barwise|FakeItems" || echo "None running"
      echo "=== DESKTOP BUNDLES ==="
      ls -ld ~/Desktop/Barwise.app ~/Desktop/FakeItems.app 2>/dev/null || true
    '
    ;;
  deploy)
    if [[ ! -d "$ROOT_DIR/build/Barwise.app" ]]; then
      echo "Error: $ROOT_DIR/build/Barwise.app does not exist. Run ./scripts/bundle-app.sh first." >&2
      exit 1
    fi
    target_host="$(resolve_vm_host)"
    echo "[vm-run] Deploying Barwise.app (+ FakeItems.app) to ~/Desktop on ${target_host}..."
    vm_ssh "
      set -euo pipefail
      pkill -x Barwise || true
      pkill -x FakeItems || true
      sleep 0.5
      rm -rf ~/Desktop/Barwise.app
    "

    # Prefer fast VirtioFS copy when the freshly signed Mach-O binary is visible;
    # fall back to streaming ditto over bridge100 SSH if VirtioFS dentry cache hides it.
    if vm_ssh "[[ -f \"${VM_SHARE_MOUNT}/build/Barwise.app/Contents/MacOS/Barwise\" ]]"; then
      vm_ssh "
        set -euo pipefail
        SHARE=\"${VM_SHARE_MOUNT}/build\"
        ditto \"\$SHARE/Barwise.app\" ~/Desktop/Barwise.app
        if [[ -f \"\$SHARE/FakeItems.app/Contents/MacOS/FakeItems\" ]]; then
          rm -rf ~/Desktop/FakeItems.app
          ditto \"\$SHARE/FakeItems.app\" ~/Desktop/FakeItems.app
        fi
      "
    else
      echo "[vm-run] VirtioFS share did not expose freshly signed Mach-O binary; streaming bundle over SSH..."
      ditto -c -k --keepParent "$ROOT_DIR/build/Barwise.app" - \
        | vm_ssh 'ditto -x -k - ~/Desktop'
      if [[ -d "$ROOT_DIR/build/FakeItems.app" ]]; then
        vm_ssh 'rm -rf ~/Desktop/FakeItems.app'
        ditto -c -k --keepParent "$ROOT_DIR/build/FakeItems.app" - \
          | vm_ssh 'ditto -x -k - ~/Desktop'
      fi
    fi

    vm_ssh "
      set -euo pipefail
      codesign --verify --deep --strict ~/Desktop/Barwise.app
      if [[ -d ~/Desktop/FakeItems.app ]]; then
        codesign --verify --deep --strict ~/Desktop/FakeItems.app
        open ~/Desktop/FakeItems.app
      fi
      open ~/Desktop/Barwise.app
      sleep 2
      echo '=== PROCESSES ==='
      pgrep -fl 'Barwise|FakeItems' || true
      echo '=== STARTUP LOGS ==='
      /usr/bin/log show --last 20s --info --predicate 'subsystem == \"com.barwise.app\"' --style compact | tail -n 30
    "
    ;;
  restart)
    vm_ssh '
      pkill -x Barwise || true
      pkill -x FakeItems || true
      sleep 0.5
      [[ -d ~/Desktop/FakeItems.app ]] && open ~/Desktop/FakeItems.app
      open ~/Desktop/Barwise.app
      sleep 2
      pgrep -fl "Barwise|FakeItems" || true
      /usr/bin/log show --last 15s --info --predicate '\''subsystem == "com.barwise.app"'\'' --style compact | tail -n 25
    '
    ;;
  quit)
    vm_ssh '
      pkill -TERM -x Barwise || true
      pkill -TERM -x FakeItems || true
      sleep 1
      pgrep -fl "Barwise|FakeItems" || echo "All stopped cleanly"
    '
    ;;
  crash)
    vm_ssh '
      pkill -9 -x Barwise || true
      echo "Sent SIGKILL to Barwise"
    '
    ;;
  logs)
    window="${1:-2m}"
    vm_ssh "/usr/bin/log show --last '${window}' --info --predicate 'subsystem == \"com.barwise.app\"' --style compact"
    ;;
  exec)
    if [[ $# -eq 0 ]]; then
      echo "Error: exec requires a command string." >&2
      exit 1
    fi
    vm_ssh "$*"
    ;;
  *)
    usage
    exit 1
    ;;
esac
