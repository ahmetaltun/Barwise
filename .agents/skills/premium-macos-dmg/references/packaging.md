# Packaging engine selection and safety

## Native / custom: `dmgbuild` (default)

`dmgbuild` directly writes Finder window/view metadata and icon positions. The script generates `dmgbuild.settings.py` from `layout.json` and the actual `.app` path. `files = [actual_app]`, `symlinks = {'Applications': '/Applications'}`, icon position entries only for the app and Applications. It requests `.background` hidden and does **not** park it outside the visible window. Other generated metadata should be reviewed on the mounted volume, not specified in the `hide` list unless it exists. Default icon view, no toolbar/sidebar/status bar/path bar, fixed text/icon size and content coordinates. It never overwrites an existing DMG.

Why not default to `create-dmg`? Its AppleScript workflow sets every item's position offscreen before placing app and Applications; this can leave a scrollable document area when hidden items are shown. It can be used on a project with already-validated Finder results, but avoid it as the first choice when fixing the exact Mimra failure.

Source docs: https://dmgbuild.readthedocs.io/en/latest/settings.html ; https://github.com/create-dmg/create-dmg/blob/master/create-dmg

## Existing Electron `electron-builder`: preserve project pipeline

Use **its current configuration version/schema**. Merge equivalent settings without replacing signing/release settings. Example mapping, assuming layout contract remains 720×460:

```yaml
dmg:
  title: "${productName}"
  background: "build/dmg/background.png" # @2x sibling in same directory
  window:
    width: 720
    height: 460
  iconSize: 104
  iconTextSize: 12
  contents:
    - x: 194
      y: 274
      type: file
    - x: 526
      y: 274
      type: link
      path: /Applications
```

The `dmg.window` shape can vary by `electron-builder` version; use the schema actually installed and validate a DMG after building. The two positions come from `layout.json`. The exact shipping `.app` path should be inspected after electron-builder packages it. Check existing `artifactName` / `dmg.title` conventions before modifying them.

Official docs: https://www.electron.build/docs/dmg/

## Retina and hidden items

The builder may create support `.background` or `.VolumeIcon.icns`. When hidden-file display is enabled in Finder, dot-prefixed files can still appear depending on Finder settings and metadata. `hide` helps prevent accidental display; test against actual macOS environment. Extra support files must not have offscreen Finder icon coordinates causing scrollbars. A true `/Applications` symlink is required, not a picture or application folder copy.

## Signing

Preserve the app byte contents; do not `codesign --force` as a side effect of DMG packaging. After packaging, compare existing signature to mounted app. Notarization, stapling and publication are explicit release steps requiring credentials/authorization and platform-specific commands. Do not make success claims unless checked.
