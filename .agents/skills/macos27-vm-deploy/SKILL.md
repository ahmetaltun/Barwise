---
name: macos27-vm-deploy
description: >-
  Package and stably sign Barwise.app on the host machine and prepare it for testing
  inside the macOS 27 UTM Virtual Machine without ever executing the app on the host.
  Use this skill whenever preparing a build for VM verification or debugging VM signing/TCC issues.
---

# macOS 27 UTM VM Packaging & Deployment Skill

Use this runbook whenever producing a `Barwise.app` bundle for the user to test in their macOS 27 UTM VM.

## Critical Safety Rule

**NEVER run `open build/Barwise.app` or execute the compiled app binary on the host machine.**

## Steps

1. **Verify Rust core & Swift host builds are green:**
   ```bash
   ./scripts/build-rust.sh
   cd macos && swift test --arch arm64 && cd ..
   ```
2. **Assemble and stably sign `build/Barwise.app`:**
   ```bash
   ./scripts/bundle-app.sh
   ```
   Confirm the bundle contains:
   - `build/Barwise.app/Contents/MacOS/Barwise` (`arm64` Mach-O binary, verified with `file`)
   - `build/Barwise.app/Contents/Info.plist` (`CFBundleIdentifier = com.barwise.app`, `LSUIElement = true`, `LSMinimumSystemVersion = 27.0`)
   - Stable designated requirement (`designated => identifier "com.barwise.app"` or configured local signing identity), verified via:
     ```bash
     codesign --verify --deep --strict build/Barwise.app
     codesign -d -r - build/Barwise.app
     ```
3. **Transfer to the macOS 27 UTM VM:**
   - Run `./scripts/deploy-vm.sh` (or manual transfer to `~/Desktop` inside the VM).
   - **User VM testing workflow preference:** The user keeps and runs test builds directly on `~/Desktop` inside the VM (`~/Desktop/Barwise.app` and `~/Desktop/FakeItems.app`), NOT in `/Applications`. Always tailor all VM commands to `~/Desktop/...` (note `L-013`: running from `~/Desktop` records `adhocBinary` in `menuItemLocations` and `status:Barwise::Item-0` in `TrailingItemPreferredPositions`, which Barwise handles cleanly).
4. **Provide a concise VM Verification Checklist to the user:**
   - List exact behaviors to test in the VM (e.g., menu bar anchor icon, `NSOpenPanel` 2-file grant, hiding/revealing, Barwise Bar toggle, overlay layering).
   - Provide the exact macOS unified log command for diagnostics if anything fails:
     ```bash
     log show --last 5m --info --predicate 'subsystem == "com.barwise.app"'
     ```
5. **Capture results after VM testing:**
   - Activate the `continuous-learning` skill to record verified behaviors in `docs/learnings.md` and any bugs in `docs/mistakes.md`.
