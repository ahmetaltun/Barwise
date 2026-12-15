# Premium macOS DMG — agent skill (v2)

This folder is a portable Agent Skill for making a native drag-and-drop macOS DMG. It replaces the earlier background-driven approach with a single Finder-layout contract. It was revised after a Mimra installer displayed a `.background` folder, cropped artwork, icons overlapping text, and a horizontal scrollbar.

## Install for agents

Copy this **folder** (rename it `premium-macos-dmg` if desired) to:

- Codex: `~/.agents/skills/premium-macos-dmg/`
- Claude Code: `~/.claude/skills/premium-macos-dmg/`

Or check it into your repository's `.agents/skills/premium-macos-dmg/` if your agent supports project-scoped skills. Restart or refresh skill discovery.

## Typical invocation

> Use the premium-macos-dmg skill to package the actual release .app as a branded DMG. Discover metadata and branding, render art, validate collision zones, build using the existing packaging system, verify by mounting, and review a real Finder screenshot. Do not claim success if there is scrolling, unexpected `.background`, clipping, or any icon/text overlap.

## Requirements

- macOS with a built `.app` (required for actual DMG build/mount)
- Python 3, Pillow (`python3 -m pip install Pillow`)
- `dmgbuild` (`python3 -m pip install dmgbuild`) for native packaging; `tiffutil` is a standard macOS command
- Existing Electron projects retain `electron-builder` where configured

## Basic commands

```bash
python3 scripts/inspect_project.py --root . --app "/path/to/My App.app" --output /tmp/dmg-inspection.json
python3 scripts/render_background.py --inspection /tmp/dmg-inspection.json --output-dir build/dmg
python3 scripts/validate_layout.py build/dmg
python3 scripts/build_dmg.py --app "/path/to/My App.app" --artwork-dir build/dmg --output dist/MyApp.dmg
python3 scripts/verify_dmg.py dist/MyApp.dmg --layout build/dmg/layout.json --source-app "/path/to/My App.app" --capture build/dmg/finder-actual.png
```

On Linux / non-macOS: you can run render, layout validation and `build_dmg.py --dry-run`; real DMG packaging is unavailable. Inspect `layout-preview-QA-ONLY.png` only as a mockup.

## Current testing scope

Portable renderer, static validator and builder settings generation can be exercised cross-platform using synthetic .app bundles. Actual Finder, DMG, Retina TIFF, signing, and notarization checks must occur on a Mac. See `references/verification.md`.

## Design origin

The original Velora design brief is retained under `references/original-velora-design.md`. The skill keeps its design principles while ensuring native Finder items remain unobstructed.
