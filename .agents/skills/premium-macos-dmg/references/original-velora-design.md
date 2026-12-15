# Create a Premium macOS DMG Installer for Velora

I want to create a beautiful, professional, custom macOS DMG installer window for my application called **Velora**.

Use the attached SeedHop DMG installer screenshot as the main design reference. Recreate its clean, modern, minimal, Apple-inspired layout, but customize the branding for Velora.

## Brand Identity
- **Application name:** Velora
- **Primary brand color:** `#35314A` (deep muted purple)
- **Background:** Very light lavender/off-white, subtly tinted with the brand color.
- **Text:** Dark purple based on the primary brand color.
- **Secondary text:** Muted purple-gray.
- **Visual style:** Premium macOS aesthetic, elegant, minimal, soft, polished.

## DMG Window Design

**1. Header (Top Left)**
- Small uppercase text: `VELORA`
- Use letter spacing for a sophisticated appearance.
- Color: `#35314A`.

**2. Main Heading**
- Large bold title: `Welcome to Velora`
- Use a modern system font such as SF Pro.
- Dark purple text (`#35314A`).

**3. Subtitle**
- Text: `Drag Velora into Applications to install.`
- Medium-sized, muted purple-gray text.

**4. Main Installation Area**
Create a large, rounded rectangular container in the center.

- White or extremely light lavender background.
- Thin, subtle lavender border.
- Generously rounded corners.
- Spacious padding and perfect alignment.

Inside the container, arrange three elements horizontally:

**Left: Velora Application**
- Display the actual Velora `.app` icon.
- Keep the icon sharp, large, and centered.
- Label underneath: `Velora`.

**Center: Installation Arrow**
- Minimal, thin horizontal arrow pointing right.
- Color: `#35314A`.
- Perfectly centered between the application icon and Applications folder.

**Right: Applications Folder**
- Display the native macOS Applications folder icon.
- Label underneath: `Applications`.
- Make the Applications folder a real Finder alias linking to `/Applications`.

**5. Footer**
Below the main installation area, aligned to the left:

`Then open Velora from Applications.`

Underneath, in smaller text:

`macOS 15+ · Apple Silicon`

The minimum macOS version and architecture text must reflect the app's actual supported platforms.

## Layout and Dimensions
- Target DMG background size: **1440 × 920 px** for the artwork, matching the screenshot's proportions.
- Ensure the actual Finder DMG window is sized and configured appropriately for the artwork and macOS display scaling.
- Use consistent spacing, clean typography, and balanced visual hierarchy.
- No unnecessary gradients, heavy shadows, or decorative elements.
- The final result should closely resemble the reference screenshot, but feel uniquely branded for Velora.

## Functional Requirements

This must be a **real, functional macOS drag-and-drop DMG installer**, not just a mockup.

1. Package the compiled `Velora.app` into a distributable `.dmg` file.
2. Add a working Applications folder symlink.
3. Generate a custom DMG background matching the design.
4. Configure Finder icon positions so Velora appears on the left and Applications on the right, precisely aligned with the artwork.
5. Hide unnecessary Finder UI elements such as the toolbar, sidebar, and status bar where possible.
6. Configure the DMG window dimensions, background image, and icon sizes.
7. Make sure the app icon and Applications folder icon do not overlap the text or background artwork.
8. Use Retina-quality background assets while accounting for Finder's coordinate system.
9. Set the volume name to `Velora`.
10. Set the final output filename to `Velora.dmg`.
11. Preserve the application's existing code-signing signature.
12. If signing credentials are available, provide signing and notarization steps for distribution outside the Mac App Store.

## Implementation

Use the best approach for the existing project:

- If this is an Electron application, integrate the design with `electron-builder` and its DMG configuration, using a custom background and icon coordinates.
- If this is a native macOS application, use `create-dmg`, `dmgbuild`, or a custom `hdiutil` + Finder configuration workflow.
- Detect the existing build system before making changes.
- Create reusable scripts so the DMG can be generated automatically during release builds.
- Generate the actual background assets, rather than just describing them.

## Expected Deliverables

- A polished custom DMG background image.
- A complete, working DMG build configuration.
- Any scripts and supporting assets required to build it.
- A final installable `Velora.dmg`.
- Clear instructions for rebuilding the DMG in future releases.

**Important:** The reference screenshot is the visual target, but the finished DMG must use actual Finder icons and a real Applications symlink. Do not bake fake app icons, fake Applications icons, or the arrow's endpoint icons into the background in a way that would create duplicated visual elements.

Make the final result feel like a premium, first-party macOS application installer, with consistent Velora branding and pixel-perfect alignment.
