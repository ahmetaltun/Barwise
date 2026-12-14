---
description: Enforces host safety and UTM macOS 27 VM testing boundaries for Barwise.
---

# Host & macOS 27 VM Safety Rule

1. **NEVER launch `Barwise.app` or run the GUI executable on the host machine.**
   - Host is `macOS 15.8.3` (Sequoia) with `Xcode 26.3` and `Rust 1.99.1`.
   - Runtime execution and manual/automated GUI testing happen **strictly inside the macOS 27 UTM Virtual Machine**.
2. **NEVER inspect, synchronize, or modify host macOS menu bar files or daemons.**
   - Do not touch the host's `~/Library/Group Containers/group.com.apple.controlcenter/...` or `com.apple.MenuBar.plist`.
   - Do not restart host `MenuBarAgent` or synthesize host Accessibility/HID events.
   - All host plist tests must use synthetic fixture files inside temporary directories.
3. **Host-allowed commands only:**
   - `cargo build`, `cargo test`, `cargo clippy`, `uniffi-bindgen`
   - `swift build`, `swift test` (pure non-UI test targets only)
   - `scripts/build-rust.sh`, `scripts/test-all.sh`, `scripts/bundle-app.sh`, `scripts/bundle-fake-items.sh`
   - `scripts/deploy-vm.sh`, `scripts/vm-run.sh`, `scripts/vm-verify.sh` — these run **only** SSH commands inside the remote macOS 27 UTM VM (using the VM's read-only VirtioFS share `/Volumes/My Shared Files/Barwise` + `bridge100` IPv6 link-local SSH); they NEVER execute `Barwise.app` or touch menu bar state on the host.
4. **Target hygiene & VM testing discipline:**
   - Build exclusively for Apple Silicon (`aarch64-apple-darwin` / `arm64`) targeting macOS 27 (`LSMinimumSystemVersion = 27.0`).
   - Always bundle with a stable code-signing designated requirement (`identifier "com.barwise.app"` or configured Apple Development identity).
   - Keep and run VM test bundles on `~/Desktop` (`~/Desktop/Barwise.app`, `~/Desktop/FakeItems.app`), NOT in `/Applications`.
   - Run automated non-visual VM checks yourself via `./scripts/vm-verify.sh` and `./scripts/vm-run.sh`, and only ask the user for concise step-by-step checks when visual inspection or interactive GUI input (mouse/keyboard/TCC prompts) in the UTM window is required.
