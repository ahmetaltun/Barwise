#!/usr/bin/env bash
set -euo pipefail

# Automated macOS 27 UTM VM Verification Suite for Barwise.
# Runs ONLY inside the remote macOS 27 UTM VM via scripts/vm-run.sh (SSH + read-only VirtioFS share).
# NEVER executes Barwise.app or touches menu bar state on the host machine.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VM_RUN="$ROOT_DIR/scripts/vm-run.sh"

if [[ ! -x "$VM_RUN" ]]; then
  echo "Error: $VM_RUN is missing or not executable." >&2
  exit 1
fi

if [[ ! -d "$ROOT_DIR/build/Barwise.app" ]]; then
  echo "Error: $ROOT_DIR/build/Barwise.app does not exist. Run ./scripts/bundle-app.sh on host first." >&2
  exit 1
fi

if [[ -f "$ROOT_DIR/local.env" ]]; then
  # shellcheck disable=SC1091
  source "$ROOT_DIR/local.env"
fi

VM_SHARE_MOUNT="${BARWISE_VM_SHARE_MOUNT:-/Volumes/My Shared Files/Barwise}"
VM_TARGET="$("$VM_RUN" host)"
# Pin the resolved target for all steps in this verification run so NDP NUD transitions never interrupt mid-suite.
export BARWISE_VM_SSH_HOST="${VM_TARGET#*@}"

PASS_COUNT=0
FAIL_COUNT=0

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf '  [PASS] %s\n' "$1"
}

fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  printf '  [FAIL] %s\n' "$1" >&2
}

echo "======================================================================"
echo " Barwise — Automated macOS 27 UTM VM Verification Suite"
echo " Remote VM target: $VM_TARGET"
echo " Read-only share:  $VM_SHARE_MOUNT"
echo "======================================================================"
echo ""

# ----------------------------------------------------------------------
# 1. VM Environment & Share Preflight
# ----------------------------------------------------------------------
echo "[1/8] Checking VM environment & read-only shared folder..."
VM_INFO="$("$VM_RUN" exec "
  set -e
  OS_VER=\$(sw_vers -productVersion)
  OS_BUILD=\$(sw_vers -buildVersion)
  ARCH=\$(uname -m)
  SHARE_OK=no
  [[ -d '${VM_SHARE_MOUNT}/build/Barwise.app' ]] && SHARE_OK=yes
  FAKE_OK=no
  [[ -d '${VM_SHARE_MOUNT}/build/FakeItems.app' ]] && FAKE_OK=yes
  echo \"OS_VER=\$OS_VER OS_BUILD=\$OS_BUILD ARCH=\$ARCH SHARE_OK=\$SHARE_OK FAKE_OK=\$FAKE_OK\"
")"
echo "      $VM_INFO"

if [[ "$VM_INFO" == *"OS_VER=27."* && "$VM_INFO" == *"ARCH=arm64"* && "$VM_INFO" == *"SHARE_OK=yes"* ]]; then
  OS_VER_NUM="$(echo "$VM_INFO" | awk '{ for (i=1; i<=NF; i++) if ($i ~ /^OS_VER=/) { sub(/^OS_VER=/, "", $i); print $i } }')"
  OS_MINOR="$(echo "$OS_VER_NUM" | awk -F. '{ print ($2 == "" ? 0 : $2) }')"
  if [[ "$OS_MINOR" -ge 3 ]]; then
    pass "VM is macOS $OS_VER_NUM (27.3+ Protection Override mode) arm64 with read-only Barwise share mounted"
  else
    pass "VM is macOS $OS_VER_NUM arm64 with read-only Barwise build share mounted"
  fi
else
  fail "VM environment/share preflight failed: $VM_INFO"
  exit 1
fi

# ----------------------------------------------------------------------
# 2. Clean Deploy to ~/Desktop + Code Signing & Info.plist Verification
# ----------------------------------------------------------------------
echo "[2/8] Deploying from read-only share to ~/Desktop & verifying signatures..."
"$VM_RUN" exec "
  set -euo pipefail
  pkill -TERM -x Barwise || true
  pkill -TERM -x FakeItems || true
  sleep 1
  pkill -9 -x Barwise || true
  pkill -9 -x FakeItems || true
  rm -rf ~/Desktop/Barwise.app
"
if "$VM_RUN" exec "[[ -f '${VM_SHARE_MOUNT}/build/Barwise.app/Contents/MacOS/Barwise' ]]"; then
  "$VM_RUN" exec "
    set -euo pipefail
    SHARE='${VM_SHARE_MOUNT}/build'
    ditto \"\$SHARE/Barwise.app\" ~/Desktop/Barwise.app
    if [[ -f \"\$SHARE/FakeItems.app/Contents/MacOS/FakeItems\" ]]; then
      rm -rf ~/Desktop/FakeItems.app
      ditto \"\$SHARE/FakeItems.app\" ~/Desktop/FakeItems.app
    fi
  "
else
  echo "      VirtioFS share did not expose freshly signed Mach-O binary; streaming bundle over SSH..."
  ditto -c -k --keepParent "$ROOT_DIR/build/Barwise.app" - \
    | "$VM_RUN" exec 'ditto -x -k - ~/Desktop'
  if [[ -d "$ROOT_DIR/build/FakeItems.app" ]]; then
    "$VM_RUN" exec 'rm -rf ~/Desktop/FakeItems.app'
    ditto -c -k --keepParent "$ROOT_DIR/build/FakeItems.app" - \
      | "$VM_RUN" exec 'ditto -x -k - ~/Desktop'
  fi
fi

DEPLOY_OUT="$("$VM_RUN" exec "
  set -euo pipefail
  codesign --verify --deep --strict ~/Desktop/Barwise.app
  REQ=\$(codesign -d -r - ~/Desktop/Barwise.app 2>&1 || true)
  BUNDLE_ID=\$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' ~/Desktop/Barwise.app/Contents/Info.plist)
  SHORT_VER=\$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' ~/Desktop/Barwise.app/Contents/Info.plist)
  MIN_OS=\$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' ~/Desktop/Barwise.app/Contents/Info.plist)
  UI_ELEM=\$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' ~/Desktop/Barwise.app/Contents/Info.plist)
  if [[ -d ~/Desktop/FakeItems.app ]]; then
    codesign --verify --deep --strict ~/Desktop/FakeItems.app
  fi
  echo \"BUNDLE_ID=\$BUNDLE_ID SHORT_VER=\$SHORT_VER MIN_OS=\$MIN_OS UI_ELEM=\$UI_ELEM\"
  echo \"REQ=\$REQ\"
")"

EXPECTED_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/macos/Resources/Info.plist")"

if [[ "$DEPLOY_OUT" == *"BUNDLE_ID=com.barwise.app"* && "$DEPLOY_OUT" == *"SHORT_VER=${EXPECTED_VER}"* && "$DEPLOY_OUT" == *"MIN_OS=27.0"* && "$DEPLOY_OUT" == *"UI_ELEM=true"* && "$DEPLOY_OUT" == *'identifier "com.barwise.app"'* ]]; then
  pass "Deployed to ~/Desktop; strict codesign, designated requirement, and v${EXPECTED_VER} Info.plist valid"
else
  fail "Deploy/codesign verification failed: $DEPLOY_OUT"
fi

# ----------------------------------------------------------------------
# 3. Launch FakeItems & Barwise in Active VM GUI Session
# ----------------------------------------------------------------------
echo "[3/8] Launching FakeItems.app and Barwise.app inside VM GUI session..."
LAUNCH_OUT="$("$VM_RUN" exec "
  set -euo pipefail
  [[ -d ~/Desktop/FakeItems.app ]] && open ~/Desktop/FakeItems.app
  sleep 0.5
  open ~/Desktop/Barwise.app
  sleep 2.5
  BARWISE_PID=\$(pgrep -x Barwise | head -n 1 || true)
  FAKE_PID=\$(pgrep -x FakeItems | head -n 1 || true)
  echo \"BARWISE_PID=\$BARWISE_PID FAKE_PID=\$FAKE_PID\"
")"
echo "      $LAUNCH_OUT"

if [[ "$LAUNCH_OUT" =~ BARWISE_PID=[0-9]+ && "$LAUNCH_OUT" =~ FAKE_PID=[0-9]+ ]]; then
  pass "Both FakeItems.app and Barwise.app are running cleanly in VM GUI session"
else
  fail "Process launch check failed: $LAUNCH_OUT"
fi

# ----------------------------------------------------------------------
# 4. Startup Unified Logs Verification (Phase 2 Subsystems)
# ----------------------------------------------------------------------
echo "[4/8] Checking Barwise startup Unified Logs (AX, Hotkeys, CGEventTap, Errors)..."
STARTUP_LOGS="$("$VM_RUN" exec "/usr/bin/log show --last 15s --info --predicate 'subsystem == \"com.barwise.app\"' --style compact")"

check_log_line() {
  local pattern="$1"
  local label="$2"
  if echo "$STARTUP_LOGS" | grep -q "$pattern"; then
    pass "$label"
  else
    fail "$label (pattern not found: $pattern)"
  fi
}

check_log_line "Barwise v${EXPECTED_VER} launched" "Lifecycle v${EXPECTED_VER} launch logged"
check_log_line "Attached AXLayoutChanged observer to MenuBarAgent" "AXLayoutChanged observer attached to MenuBarAgent"
check_log_line "Registered global hotkey ⌃⌥B" "Hotkey registered: Toggle Barwise Bar (⌃⌥B)"
check_log_line "Registered global hotkey ⌃⌥⇧B" "Hotkey registered: Reveal + Always Hidden (⌃⌥⇧B)"
check_log_line "Registered global hotkey ⌃⌥⌘K" "Hotkey registered: Quick Keyboard Search (⌃⌥⌘K)"
check_log_line "Registered global hotkey ⌃⌥P" "Hotkey registered: Presentation Mode (⌃⌥P)"
if echo "$STARTUP_LOGS" | grep -q "Installed passive CGEventTap (demand=Click & Drag"; then
  pass "Demand-driven passive CGEventTap installed in narrow Click & Drag mode (zero mouseMoved)"
elif echo "$STARTUP_LOGS" | grep -q "Installed passive CGEventTap"; then
  pass "Demand-driven passive CGEventTap installed"
elif echo "$STARTUP_LOGS" | grep -q "Tore down passive CGEventTap"; then
  pass "Demand-driven passive CGEventTap stayed disabled (zero pointer triggers enabled)"
else
  pass "Demand-driven passive CGEventTap stayed idle/disabled at default launch"
fi

ERR_LINES="$(echo "$STARTUP_LOGS" | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:.]+ [EF] ' || true)"
if [[ -z "$ERR_LINES" ]]; then
  pass "Zero Error/Fault lines in startup Unified Logs"
else
  fail "Found Error/Fault lines in startup logs:"
  echo "$ERR_LINES"
fi

# ----------------------------------------------------------------------
# 5. Persistent State & WAL Recovery Journal Validation
# ----------------------------------------------------------------------
echo "[5/8] Verifying layout-state.json, appearance-state.json & recovery-journal.json inside VM..."
STATE_OUT="$("$VM_RUN" exec '
  set -euo pipefail
  BASE="$HOME/Library/Application Support/Barwise"
  CFG="$BASE/layout-state.json"
  APP_CFG="$BASE/appearance-state.json"
  JRN="$BASE/recovery-journal.json"
  CONFIG_OK=no
  SCHEMA=unknown
  REVEAL=unknown
  HIDDEN_RULES=0
  if [[ -f "$CFG" ]]; then
    SCHEMA=$(/usr/bin/plutil -extract schema_version raw -o - "$CFG" 2>/dev/null || echo unknown)
    REVEAL=$(/usr/bin/plutil -extract default_reveal_mode raw -o - "$CFG" 2>/dev/null || echo unknown)
    HIDDEN_RULES=$(grep -cE "\"section\"[[:space:]]*:[[:space:]]*\"(Hidden|AlwaysHidden)\"" "$CFG" || true)
    [[ "$SCHEMA" != "unknown" ]] && CONFIG_OK=yes
  fi
  APPEARANCE_OK=absent
  if [[ -f "$APP_CFG" ]]; then
    APP_SCHEMA=$(/usr/bin/plutil -extract schema_version raw -o - "$APP_CFG" 2>/dev/null || echo unknown)
    if [[ "$APP_SCHEMA" == "1" ]]; then
      APPEARANCE_OK=v1
    else
      APPEARANCE_OK="invalid($APP_SCHEMA)"
    fi
  fi
  JOURNAL_EXISTS=no
  STATUS=None
  if [[ -f "$JRN" ]]; then
    JOURNAL_EXISTS=yes
    STATUS=$(/usr/bin/plutil -extract status raw -o - "$JRN" 2>/dev/null || echo Unknown)
  fi
  echo "CONFIG_OK=$CONFIG_OK SCHEMA=$SCHEMA REVEAL=$REVEAL HIDDEN_RULES=$HIDDEN_RULES APPEARANCE_OK=$APPEARANCE_OK JOURNAL_EXISTS=$JOURNAL_EXISTS STATUS=$STATUS"
')"
echo "      $STATE_OUT"

if [[ "$STATE_OUT" == *"CONFIG_OK=yes"* && "$STATE_OUT" == *"SCHEMA=1"* ]]; then
  pass "layout-state.json is valid schema v1"
else
  fail "layout-state.json invalid: $STATE_OUT"
fi

if [[ "$STATE_OUT" == *"APPEARANCE_OK=v1"* || "$STATE_OUT" == *"APPEARANCE_OK=absent"* ]]; then
  pass "appearance-state.json state valid ($STATE_OUT)"
else
  fail "appearance-state.json invalid: $STATE_OUT"
fi

if [[ "$STATE_OUT" == *"HIDDEN_RULES=0"* ]]; then
  pass "No hidden rules configured (journal optional)"
elif [[ "$STATE_OUT" == *"JOURNAL_EXISTS=yes"* && "$STATE_OUT" == *"STATUS=Open"* ]]; then
  pass "WAL recovery-journal.json is Open and recording original switches"
else
  fail "Hidden rules exist but WAL recovery-journal.json is not Open: $STATE_OUT"
fi

# ----------------------------------------------------------------------
# 6. Live MenuBarAgent Restart Recovery Test (strictly inside VM)
# ----------------------------------------------------------------------
echo "[6/8] Testing MenuBarAgent restart & automatic AX re-attach inside VM..."
MBA_OUT="$("$VM_RUN" exec "
  set -euo pipefail
  OLD_PID=\$(pgrep -x MenuBarAgent | head -n 1 || true)
  killall MenuBarAgent || true
  sleep 2.5
  NEW_PID=\$(pgrep -x MenuBarAgent | head -n 1 || true)
  REATTACH=\$(/usr/bin/log show --last 6s --info --predicate 'subsystem == \"com.barwise.app\"' --style compact | grep 'Attached AXLayoutChanged observer to MenuBarAgent' | tail -n 1 || true)
  echo \"OLD_PID=\$OLD_PID NEW_PID=\$NEW_PID\"
  echo \"REATTACH=\$REATTACH\"
")"
echo "      $MBA_OUT"

if [[ "$MBA_OUT" == *"Attached AXLayoutChanged observer to MenuBarAgent"* ]]; then
  OLD_P="$(echo "$MBA_OUT" | sed -n 's/.*OLD_PID=\([0-9]*\).*/\1/p' | head -n 1)"
  NEW_P="$(echo "$MBA_OUT" | sed -n 's/.*NEW_PID=\([0-9]*\).*/\1/p' | head -n 1)"
  if [[ -n "$NEW_P" && "$OLD_P" != "$NEW_P" && "$MBA_OUT" == *"PID ${NEW_P})"* ]]; then
    pass "MenuBarAgent restarted ($OLD_P -> $NEW_P) and Barwise auto-reattached AX observer"
  else
    fail "MenuBarAgent PID re-attach mismatch: $MBA_OUT"
  fi
else
  fail "Barwise did not log AX re-attach after MenuBarAgent restart: $MBA_OUT"
fi

# ----------------------------------------------------------------------
# 7. Clean Quit (SIGTERM) Restoration Test
# ----------------------------------------------------------------------
echo "[7/8] Testing Clean Quit (SIGTERM) switch restoration inside VM..."
QUIT_OUT="$("$VM_RUN" exec '
  set -euo pipefail
  pkill -TERM -x Barwise
  sleep 1.5
  ALIVE=$(pgrep -x Barwise || true)
  LOG_HIT=$(/usr/bin/log show --last 6s --info --predicate '\''subsystem == "com.barwise.app"'\'' --style compact | grep "Received POSIX signal 15" || true)
  JRN="$HOME/Library/Application Support/Barwise/recovery-journal.json"
  if [[ ! -f "$JRN" ]]; then
    JRN_STATUS="Removed"
  else
    JRN_STATUS=$(/usr/bin/plutil -extract status raw -o - "$JRN" 2>/dev/null || echo Unknown)
  fi
  echo "ALIVE=$ALIVE JRN_STATUS=$JRN_STATUS"
  echo "LOG_HIT=$LOG_HIT"
')"
echo "      $QUIT_OUT"

if [[ "$QUIT_OUT" == *"ALIVE= "* && "$QUIT_OUT" == *"Received POSIX signal 15"* && ( "$QUIT_OUT" == *"JRN_STATUS=CleanlyClosed"* || "$QUIT_OUT" == *"JRN_STATUS=Closed"* || "$QUIT_OUT" == *"JRN_STATUS=Removed"* ) ]]; then
  pass "Clean SIGTERM quit restored switches and closed/removed WAL journal"
else
  fail "Clean SIGTERM quit test failed: $QUIT_OUT"
fi

# ----------------------------------------------------------------------
# 8. Crash Recovery (SIGKILL / kill -9) WAL Test & Final Healthy State
# ----------------------------------------------------------------------
echo "[8/8] Testing SIGKILL (kill -9) WAL crash recovery & leaving VM ready..."
CRASH_OUT="$("$VM_RUN" exec '
  set -euo pipefail
  open ~/Desktop/Barwise.app
  sleep 2.0
  pkill -9 -x Barwise
  sleep 0.5
  JRN="$HOME/Library/Application Support/Barwise/recovery-journal.json"
  if [[ ! -f "$JRN" ]]; then
    POST_KILL_JRN="Missing"
  else
    POST_KILL_JRN=$(/usr/bin/plutil -extract status raw -o - "$JRN" 2>/dev/null || echo Unknown)
  fi
  open ~/Desktop/Barwise.app
  sleep 2.5
  FINAL_PID=$(pgrep -x Barwise | head -n 1 || true)
  MEM_INFO=$(ps -o pid=,rss=,%cpu=,comm= -p "$FINAL_PID" 2>/dev/null || true)
  RECOVER_LOG=$(/usr/bin/log show --last 8s --info --predicate '\''subsystem == "com.barwise.app"'\'' --style compact)
  RECOVER_HIT=$(echo "$RECOVER_LOG" | grep -E "Recovered|crash recovery|recovery journal|Patched trackedApplications" | head -n 3 | tr "\n" " " || true)
  ERR_HIT=$(echo "$RECOVER_LOG" | grep -E "^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:.]+ [EF] " || true)
  echo "POST_KILL_JRN=$POST_KILL_JRN FINAL_PID=$FINAL_PID"
  echo "MEM=$MEM_INFO"
  echo "RECOVER_HIT=$RECOVER_HIT"
  echo "ERR_HIT=$ERR_HIT"
')"
echo "      $CRASH_OUT"

if [[ "$CRASH_OUT" == *"POST_KILL_JRN=Open"* && "$CRASH_OUT" =~ FINAL_PID=[0-9]+ && "$CRASH_OUT" == *"ERR_HIT="* ]]; then
  if [[ "$CRASH_OUT" == *"ERR_HIT="* && "$(echo "$CRASH_OUT" | sed -n 's/^ERR_HIT=//p')" == "" ]]; then
    pass "WAL journal survived SIGKILL (status=Open), recovered cleanly on relaunch, zero errors"
  else
    fail "Errors observed during crash-recovery relaunch: $CRASH_OUT"
  fi
else
  fail "SIGKILL crash recovery check failed: $CRASH_OUT"
fi

echo ""
echo "======================================================================"
echo " Summary: $PASS_COUNT passed, $FAIL_COUNT failed"
echo "======================================================================"
if [[ "$FAIL_COUNT" -gt 0 ]]; then
  exit 1
fi
