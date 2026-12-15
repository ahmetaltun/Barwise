# Releasing Barwise

This runbook documents how Barwise builds, signs, notarizes, packages its drag-to-Applications DMG, and publishes EdDSA-verified Sparkle updates via GitHub Releases.

---

## 1. One-Time Maintainer Setup

### Required GitHub Repository Secrets

Configure these 7 repository secrets under **Settings → Secrets and variables → Actions**:

| Secret | Description |
| :--- | :--- |
| `APPLE_CERTIFICATE` | Base64-encoded `.p12` export of your **Developer ID Application** certificate (including private key) |
| `APPLE_CERTIFICATE_PASSWORD` | Export password for the `.p12` file |
| `APPLE_SIGNING_IDENTITY` | Exact signing identity string, e.g. `Developer ID Application: Your Name (TEAMID)` |
| `APPLE_ID` | Apple Developer account email for `xcrun notarytool` |
| `APPLE_PASSWORD` | App-Specific Password from `account.apple.com` (never your main Apple ID password) |
| `APPLE_TEAM_ID` | 10-character Apple Developer Team ID |
| `SPARKLE_PRIVATE_KEY` | Raw Sparkle EdDSA (Ed25519) private key exported via `generate_keys -x` |

### Generating the Sparkle EdDSA Keypair (One-Time)

After resolving SwiftPM packages (`swift package --package-path macos resolve`):

```bash
# 1. Generate Ed25519 keypair in login Keychain and print the public key
./macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys

# 2. Paste the printed public key into macos/Resources/Info.plist under <key>SUPublicEDKey</key>

# 3. Export private key, copy to GitHub Secret SPARKLE_PRIVATE_KEY, and securely delete temp file
./macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys -x /tmp/sparkle_ed_private.key
cat /tmp/sparkle_ed_private.key | pbcopy
rm -P /tmp/sparkle_ed_private.key
```

Store a secure offline backup of `SPARKLE_PRIVATE_KEY` in a password manager. Never commit private keys or `.p12` files to git.

---

## 2. Cutting a Release

1. **Bump version atomically** (updates `rust/Cargo.toml` and `macos/Resources/Info.plist`, including monotonic `CFBundleVersion = MAJOR*10000 + MINOR*100 + PATCH`):
   ```bash
   ./scripts/bump-version.sh 1.0.0
   ```
2. **Finalize `CHANGELOG.md`:** Ensure a `## [1.0.0] - YYYY-MM-DD` section exists with clear user-facing release notes. `.github/workflows/release.yml` automatically uses this section for both the GitHub Release body and the Sparkle `appcast.xml` release notes.
3. **Run local verification gate:**
   ```bash
   ./scripts/test-all.sh
   ./scripts/bundle-app.sh --release
   ```
4. **(Recommended for visual DMG changes) Inspect mounted DMG locally:**
   ```bash
   ./scripts/package-dmg.sh --app build/Barwise.app --overwrite --capture
   ```
   Confirm `build/dmg/finder-actual.png` shows clean 720×460 layout, no scrollbars, readable labels, and no stray `.background` icon (both with Show Hidden Files off and on).
5. **Commit, tag, and push:**
   ```bash
   git add -A
   git commit -m "chore(release): prepare v1.0.0"
   git tag v1.0.0
   git push origin master
   git push origin v1.0.0
   ```

---

## 3. What `.github/workflows/release.yml` Automates

Pushing a `vX.Y.Z` tag triggers a single fast `macos-26` (`arm64`) workflow job that:

1. Verifies tag `vX.Y.Z` matches `rust/Cargo.toml`, `macos/Resources/Info.plist`, non-empty `SUPublicEDKey`, and all 7 required secrets.
2. Runs `./scripts/test-all.sh` (Rust clippy + tests, UniFFI sync, SwiftPM `arm64` tests).
3. Imports `APPLE_CERTIFICATE` and Apple's `DeveloperIDG2CA.cer` intermediate into an ephemeral Keychain (configured with `codesign:` partition access and deleted in `if: always()`).
4. Builds `build/Barwise.app` with `--distribution`, embeds `Sparkle.framework`, strips unused sandbox XPC services, and signs inside-out with Hardened Runtime + Apple timestamp.
5. Notarizes and staples `build/Barwise.app` via `scripts/notarize-and-staple.sh` (with automatic `notarytool log` diagnostics on failure and 5× `stapler` retry for CDN propagation) and verifies with `spctl`.
6. Packages `dist/Barwise-X.Y.Z-arm64.dmg` via `scripts/package-dmg.sh` (with 3× retry for transient macOS runner `hdiutil` busy contention and structural verification via `verify_dmg.py`).
7. Signs, notarizes, staples, and `spctl`-assesses `dist/Barwise-X.Y.Z-arm64.dmg`.
8. Computes final `dist/SHA256SUMS.txt` and generates `dist/appcast.xml` via `scripts/generate-appcast.py --ed-key-env SPARKLE_PRIVATE_KEY` (piped over stdin to `sign_update`, never written to disk), preserving recent prior release items from `releases/latest/download/appcast.xml`.
9. Publishes GitHub Release `vX.Y.Z` with `Barwise-X.Y.Z-arm64.dmg`, `appcast.xml`, and `SHA256SUMS.txt`.

Sparkle clients automatically check `https://github.com/ahmetaltun/Barwise/releases/latest/download/appcast.xml`, verify the EdDSA signature and Developer ID signature, invoke `performCleanShutdown()` before relaunch, and swap `/Applications/Barwise.app` cleanly.

---

## 4. Verifying Updates in the macOS 27 UTM VM

Never launch `Barwise.app` on the development host. After publishing a release:
1. Download `Barwise-X.Y.Z-arm64.dmg` inside your macOS 27 UTM VM, drag `Barwise.app` into `/Applications`, and launch it.
2. Open **Barwise Settings → General → Software Updates** (or click **Check for Updates…** in the menu bar menu) and confirm Sparkle checks `appcast.xml` cleanly with zero certificate or dyld errors.
3. For upgrade testing (e.g. `v1.0.0` → `v1.0.1`), trigger **Check for Updates…** from the older build and verify hidden menu bar items restore cleanly via `performCleanShutdown()` during relaunch.
