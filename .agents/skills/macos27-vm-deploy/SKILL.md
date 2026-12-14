---
name: macos27-vm-deploy
description: >-
  Build and stably sign Barwise.app on the host machine, then deploy and run
  automated runtime verification directly inside the macOS 27 UTM Virtual Machine
  over SSH + read-only VirtioFS share without ever executing the app on the host.
  Use this skill whenever preparing a build for VM verification or debugging VM signing/TCC/runtime issues.
---

# macOS 27 UTM VM Packaging, Direct Deploy & Verification Skill

Use this runbook whenever producing a `Barwise.app` bundle and testing it inside the macOS 27 UTM VM.

## Critical Safety Rule

**NEVER run `open build/Barwise.app` or execute the compiled app binary on the host machine.**
On the host machine, ONLY run builds, unit tests, and packaging scripts. All runtime actions execute strictly inside the macOS 27 UTM VM via `scripts/vm-run.sh` / `scripts/vm-verify.sh`.

## Steps

1. **Verify Rust core & Swift host builds and unit tests are green (host only):**
   ```bash
   ./scripts/test-all.sh
   ```
2. **Assemble and stably sign `build/Barwise.app` and `build/FakeItems.app` (host only):**
   ```bash
   ./scripts/bundle-app.sh
   ./scripts/bundle-fake-items.sh
   ```
   Confirm the bundle contains:
   - `build/Barwise.app/Contents/MacOS/Barwise` (`arm64` Mach-O binary)
   - `build/Barwise.app/Contents/Info.plist` (`CFBundleIdentifier = com.barwise.app`, `LSUIElement = true`, `LSMinimumSystemVersion = 27.0`)
   - Stable designated requirement (`identifier "com.barwise.app"` or configured Apple Development identity)
3. **Deploy and run the automated VM verification suite (executes strictly inside the macOS 27 VM):**
   ```bash
   ./scripts/vm-verify.sh
   ```
   This uses `local.env` (`BARWISE_VM_SSH_USER`, `BARWISE_VM_SSH_KEY`, `BARWISE_VM_BRIDGE_IF`, `BARWISE_VM_SHARE_MOUNT`) to:
   - Auto-discover the VM over `bridge100` IPv6 link-local (`ndp -an`)
   - Copy `Barwise.app` and `FakeItems.app` from `/Volumes/My Shared Files/Barwise/build/` onto `~/Desktop/` inside the VM (matching user preference `L-014`)
   - Verify `codesign --verify --deep --strict` and `Info.plist` inside the VM
   - Launch both apps in the active VM GUI session and assert startup Unified Logs (`AXLayoutChanged`, 4 hotkeys, `CGEventTap`, zero errors)
   - Verify `layout-state.json` and `recovery-journal.json` integrity
   - Test live `MenuBarAgent` restart recovery, `SIGTERM` clean-quit restoration, and `SIGKILL` (`kill -9`) WAL crash recovery
   - Leave both apps cleanly running in the VM for visual inspection

   For targeted follow-up debugging inside the VM:
   ```bash
   ./scripts/vm-run.sh deploy       # Fast redeploy + launch + startup logs
   ./scripts/vm-run.sh logs 2m      # Fetch com.barwise.app Unified Logs (uses /usr/bin/log)
   ./scripts/vm-run.sh status       # VM OS, PIDs, ~/Desktop bundle info
   ./scripts/vm-run.sh exec "<cmd>" # Run a diagnostic command inside the VM
   ```
   *(Note: Over SSH login `zsh`, bare `log` invokes zsh's builtin — always use `/usr/bin/log`.)*

4. **Provide a concise step-by-step visual/interactive checklist to the user:**
   - Only ask the user to perform checks that genuinely require eyes, mouse, or keyboard in the UTM window (e.g., Liquid Glass visual appearance, clicking Barwise Bar, AX Menu Mirroring popups, ⌘-dragging items, Quick Keyboard Search `⌃⌥⌘K`, first-time TCC dialogs).
   - After the user completes interactive checks, inspect fresh VM logs via `./scripts/vm-run.sh logs 2m` directly instead of asking them to copy-paste logs.
5. **Capture results after VM testing:**
   - Activate the `continuous-learning` skill to record verified behaviors in `docs/learnings.md` (`[Verified in VM — macOS 27.2.1 (26B131)]`), any bugs in `docs/mistakes.md`, and update `docs/roadmap.md`.
