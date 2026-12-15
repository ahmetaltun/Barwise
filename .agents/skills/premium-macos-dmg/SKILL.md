---
name: premium-macos-dmg
description: Create premium, brand-adaptive drag-to-Applications macOS DMGs from existing compiled .app bundles. Use for building or fixing Finder DMG installers, especially mis-scaled backgrounds, extra .background icons, overlapping icons/text, and scrollbars.
compatibility: macOS required to build and mount DMG; Python 3 with Pillow; native default packaging uses dmgbuild. Portable static preview can run on Linux. Electron projects use their existing electron-builder pipeline.
---

# Premium macOS DMG — layout-first release skill

Create a **real macOS installation disk image**. A background PNG alone is not a DMG. Treat Finder icon positions, content dimensions, `.DS_Store`, hidden files, code signing and on-device verification as part of the product.

## Critical constraints (never skip)

1. **Use the actual compiled release `.app`** as the identity/compatibility source. Discover `CFBundleDisplayName` / `CFBundleName`, executable architecture, version, minimum OS, icon and existing signature. Do not infer Apple Silicon or macOS minimum from the build machine.
2. **One shared layout contract** (`layout.json`) governs background art and Finder icons. The 720×460 background is **1x pixels**, the 1440×920 image is **2x pixels**, both correspond to a **720×460-point Finder content design**. Never pass `background@2x.png` as a standalone 1x background.
3. **Never paint app icons, Applications icons, or their labels into the shipping background.** Finder renders real items. The QA overlay may simulate icon positions but must never be shipped as background.
4. **Protect icon and label safe zones.** All text bounding boxes and the arrow must pass `validate_layout.py` before packaging. Do not place a footer in the icon band.
5. **Native default: `dmgbuild`**, not `create-dmg`. `create-dmg` may move hidden items outside window bounds, causing scrolling for users who show hidden files. Use direct Finder `.DS_Store` positions from `dmgbuild`. For existing Electron pipelines, extend existing `electron-builder` settings rather than replacing release tooling.
6. **Do not claim hidden support artifacts can never be shown.** Hide `.background` with DMG builder's `hide` option and mark invisible where possible. Test Finder once with Show Hidden Files toggled on and again off. Do not park hidden icons offscreen (this can create a scrollbar).
7. **Do not modify, force-sign, or repackage the `.app` contents.** DMG building must preserve a previously valid code signature. Never silently notarize, publish, or overwrite an output.
8. **Fail visual acceptance if** an actual mounted Finder window shows a scrollbar, clipped/cropped art, a `.background` icon, other unexpected items, overlaps, or an incorrect window size. Static mockups do not qualify as Finder acceptance.
9. **Be efficient:** use one static layout preflight, one DMG build, one read-only mount verification and one Finder screenshot review. Iterate only for a failure. Full release checks/notarization belong at a release checkpoint.

Read `references/discovery.md`, `references/design.md`, `references/packaging.md` and `references/verification.md` as needed; these are part of the skill, not project-specific docs.

## Execution workflow

Set `SKILL_DIR` to the absolute folder containing this `SKILL.md` before using the commands (for example `SKILL_DIR="$HOME/.agents/skills/premium-macos-dmg"` in Codex). Do not assume an agent runtime exports this variable automatically.

### 1. Inspect the repo and actual `.app`

```bash
python3 "$SKILL_DIR/scripts/inspect_project.py" --root "$PWD" --app "/absolute/path/to/Release/My App.app" --output /tmp/dmg-inspection.json
```

If there are multiple `.app` candidates, require the release bundle path. If no release bundle exists, build it using the project's own release process. On non-macOS hosts generate **draft artwork only**; never advertise a distributable DMG.

### 2. Discover branding and render art

Brand precedence: explicit user values > `dmg.config.json` > project AccentColor/theme asset > actual compiled app icon's colored accent > neutral fallback. App identity, version and platform claims must come from the compiled bundle; overrides affect marketing text, not runtime facts.

```bash
python3 "$SKILL_DIR/scripts/render_background.py" --inspection /tmp/dmg-inspection.json --output-dir ./build/dmg
python3 "$SKILL_DIR/scripts/validate_layout.py" ./build/dmg
```

Produces `background.png` (720×460), `background@2x.png` (1440×920), `layout.json` and `layout-preview-QA-ONLY.png`. The QA preview contains **placeholder icons** and is not publishable art. Open the preview to check relative composition, but still inspect the Finder result after packaging. The renderer uses dynamic brand text and icon sampled colors when possible.

### 3. Package using project-appropriate tool

For native apps or projects without an established working DMG pipeline:

```bash
python3 -m pip install Pillow dmgbuild
python3 "$SKILL_DIR/scripts/build_dmg.py" \
  --app "/absolute/path/to/Release/My App.app" \
  --artwork-dir ./build/dmg \
  --output "./dist/My App.dmg"
```

If `--output` is omitted, the default DMG filename comes from the discovered display name and is saved beside the source `.app`. The builder writes `dmgbuild.settings.py` from the same manifest used to render the background, makes a real `/Applications` symlink, requests hidden support resources, and uses direct `.DS_Store` positions without parking hidden items outside the canvas. When `tiffutil` is available it combines the 1x and 2x images into one multirepresentation TIFF. If that fails, it falls back to a 1x PNG rather than accidentally magnifying 2x art. Inspect actual Finder scaling after build.

For Electron with an existing `electron-builder` release pipeline: implement the documented equivalent mapping in `references/packaging.md`, taking coordinates from `layout.json` and background **1x** PNG plus adjacent `@2x` PNG. Do not run the native builder on top of the Electron packaging process. Retain signing/notarization pipeline.

### 4. Verify the artifact

```bash
python3 "$SKILL_DIR/scripts/verify_dmg.py" './dist/My App.dmg' \
  --layout ./build/dmg/layout.json \
  --source-app '/absolute/path/to/Release/My App.app' \
  --capture ./build/dmg/finder-actual.png
```

Mounting verification checks disk integrity, `.app`, a real `/Applications` symlink, `.DS_Store`, icon-position records when parseable, app metadata/signature and clean detachment. An **actual Finder image** still needs visual assessment for scrollbar, crop, icon alignment, unexpected `.background` item, label legibility and footer placement. `--capture` requires a logged-in GUI session and stores a full-screen capture; it does NOT auto-certify appearance.

### 5. Report release state accurately

- `DRAFT`: only inspection/artwork generated.
- `BUILT_NOT_YET_VERIFIED`: DMG generated, no mount validation.
- `STRUCTURALLY_VERIFIED`: image integrity, contents, signature comparison and Finder metadata checked.
- `VISUALLY_ACCEPTED`: mounted Finder screenshot inspected and all checks passed (include evidence path).
- `RELEASE_READY`: above plus required signing/notarization/stapling policy satisfied. If notarization not configured, do not claim release-ready.

State the actual output path, rebuild command, what changed, SHA-256, and any pending gate. Never substitute a screenshot of `layout-preview-QA-ONLY.png` for a Finder screenshot.
