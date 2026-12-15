# Source-of-truth discovery

**Actual release `.app` is authoritative:** `Contents/Info.plist` for `CFBundleDisplayName`, `CFBundleName`, `CFBundleShortVersionString`, `LSMinimumSystemVersion`, `CFBundleIconFile`; `Contents/MacOS/CFBundleExecutable` for architecture. `lipo -archs`, `file`, and `codesign` must inspect the built bundle, not host machine or source assumption. If architecture/OS minimum is absent, omit unsupported platform claims in the art and report the unknown.

Branding precedence is *user request* > `dmg.config.json` > project AccentColor/theme > icon sampling > neutral purple-slate fallback. Marketing text override can change DMG volume name but must never alter actual executable architecture, version or min macOS.

Inspect Xcode asset catalogs, SwiftUI theme files, Electron metadata and Tauri configs, but don't override an already-built bundle based on project settings. For icon extraction, `sips` can convert `.icns` to PNG on macOS. Reject near-white and neutral icon backdrop pixels; select a chromatic accent. Test contrast (body at least 4.5:1 against background). The skill's heuristic is a conservative starting palette, not a brand guideline substitute.

Use `inspect_project.py` against the release `.app`; stop when multiple possible release bundles are found unless explicit `--app` was supplied. Do not sign the app, overwrite existing releases or make claims about hardware you haven't tested.
