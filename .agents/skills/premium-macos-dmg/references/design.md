# DMG design & coordinate contract

**All layout geometry below is in 1x Finder content points.**

| Element | Contract |
|---|---|
| Design canvas | 720 × 460 pt |
| Standard asset | 720 × 460 px (`background.png`) |
| Retina asset | 1440 × 920 px (`background@2x.png`) |
| Installation card | x38..682, y177..379 |
| Real app icon center | (194, 274) |
| Real Applications icon center | (526, 274) |
| Finder icon size | 104 pt; caption size 12 pt |
| App safe area | x108..280, y216..362 |
| Applications safe area | x440..612, y216..362 |
| Arrow (background only) | x325..397, y264..284 |
| Wordmark | x45, y31 |
| Heading | x44, y76 |
| Subtitle | x46, y130 |
| Footer | x45, y394; compatibility y422 |

Do **not** render real or fake Finder icons or labels into `background.png` or `background@2x.png`. Only the separate `layout-preview-QA-ONLY.png` paints icon placeholders with visible bounding boxes to help debug. In real Finder, icon titles can wrap; if a name is too long to fit the standard 172-point safe area, reduce icon size/adjust spacing in both renderer and packaging rather than trusting preview labels.

The `render_background.py` code enforces no collisions between text/arrow rectangles and the two Finder item safe rectangles. `validate_layout.py` independently checks output sizes and layout. The native builder reads the same JSON positions, so static art and Finder icon centers do not drift.

**Artwork-to-Finder scaling:** a bare `background@2x.png` used as a DMG's 1x background is a classic source of cropped content, oversized artwork and scrollbars. For native dmgbuild use a valid multirepresentation TIFF if possible (`tiffutil -cathidpicheck`); otherwise use the 720×460 PNG and report that high-resolution rendering awaits Finder confirmation. `electron-builder` should receive the ordinary PNG path, with `background@2x.png` beside it.

**Finder window geometry is not identical to desktop pixels.** Title bar chrome, macOS version, screen resolution and Finder view settings affect the visual result. Initial 720×460 window contract must be checked on the actual Mac; if a scrollbar appears, diagnose the real view bounds/metadata rather than blindly stretching the 2x canvas.
