# Changelog

All notable user-facing changes to Barwise are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and Barwise adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

## [1.1.0] - 2026-12-17

### Added
- **Opt-In Live Menu Bar Visuals:** Optional `ScreenCaptureKit` capture (strictly preflight-checked with zero automatic prompts and zero disk persistence) renders native menu bar widgets and live status indicators inside Barwise Bar. Enable anytime in **Barwise Settings → Barwise Bar → Live Menu Bar Visuals**.
- **Real-Time Live Visual Refreshes:** Tight transparent-edge cropping, proportional width scaling, notch-aware startup capture, and targeted live refreshes after transient popovers close, after mirrored menu actions, on app launch/focus changes, and while Barwise Bar is open (zero idle work when closed).
- **Expanded macOS Control Center Support:** Added **Battery**, **Accessibility Shortcuts**, **Hearing**, **Keyboard Brightness**, **Voice Control**, and **Weather** system controls to the layout organizer alongside `com.apple.MenuBarAgent` protection.
- **`⌘-Tab` Presence for Settings & Onboarding:** Barwise dynamically switches between `.regular` and `.accessory` activation policies so open Settings and Setup Assistant windows appear in `⌘-Tab` and return cleanly to menu-bar-only mode when closed.

### Improved
- **Complete macOS 27.3 Menu Bar Discovery:** Merged `trackedApplications`, live Accessibility status items, and running `TrailingItemPreferredPositions` entries in the Layout Editor, and hardened plist key decoding so apps and system controls appear reliably.
- **Running-App Hygiene:** Barwise Bar and Quick Keyboard Search now react immediately to `NSWorkspace` app launch and termination notifications so quit apps disappear right away while keeping their saved **Hidden** / **Always Hidden** rules intact.
- **Settings UI Responsiveness & Xcode 27 Build Support:** Memoized Layout Editor projections, downsampled cached app icons, replaced heavy blur passes in static theme preview swatches, and added a `CBarwiseCoreFFI` stub translation unit for Xcode 27 SwiftBuild archiving.

### Fixed
- **First-Click Empty-Space Right-Click & Event Tap Reliability:** Moved the passive `CGEventTap` onto a dedicated high-priority runloop thread, switched context-menu triggers to mouse-up with live Accessibility hit-testing, and anchored empty-space menus cleanly so macOS 27 keeps the menu open on the first click.
- **Non-Deadlocking Transient Reveals & Stable Cursor Placement:** Baseline-diffed pre-existing windows and scoped popover detection near the clicked icon so background windows can no longer stall transient reveals, allowed clicks/hotkeys to cancel lingering reveals, and locked **At Cursor** Barwise Bar coordinates on open so the bar no longer chases the pointer.

## [1.0.0] - 2026-12-16

### Added
- **3-Section Menu Bar Organization:** Organize third-party apps and supported macOS system controls across **Visible**, **Hidden**, and **Always Hidden** (`⌥`-click) sections with cursor-free reordering (`TrailingItemPreferredPositions`), **Show While Frontmost** (500ms Rust dwell debounce), **New App Default** rule, per-display reveal modes (**Barwise Bar** vs. **Inline Expand**), and passive visual separators.
- **Toggleable Secondary Menu Bar ("Barwise Bar"):** Borderless, non-activating Liquid Glass floating `NSPanel` with multi-row wrap, customizable positioning, icon size/spacing/labels, click/hover/empty-space/hotkey triggers, zero-flicker `AXMenu` mirroring, and transient-reveal fallback for custom popovers and `MenuBarExtra(.window)`.
- **Two-Way ⌘-Drag Direct-to-Drawer:** `⌘`-drag items from the top menu bar into `Hidden` / `Always Hidden` drop pills, or drag items out of Barwise Bar onto a chosen top menu bar slot via custom pointer tracking.
- **Quick Keyboard Search (`⌃⌥⌘K`):** Compact Liquid Glass search palette powered by Rust `nucleo-matcher` fuzzy matching across all sections.
- **Menu Bar Visual Customization & Spacing:** Per-display click-through overlays (`Full Width`, `Rounded`, `Split Pills`), `Liquid Glass` / `Solid` / `Linear Gradient` fills, separate Light & Dark Mode themes, 6 built-in curated presets + custom themes, independent Barwise Bar styling, and top menu bar + floating bar horizontal item spacing controls.
- **Presentation Mode & Crash-Safe Recovery:** Manual and optional Auto-Presentation mode for display mirroring / Screen Sharing, atomic Rust write-ahead recovery journal (`fsync` + rename), clean restore on quit/`SIGTERM`/`SIGINT`, and Emergency Restore All.
- **Guided Onboarding, Settings & Backup:** Step-by-step first-launch Setup Assistant with macOS 27.3+ *System & App Protection Override* guidance, native 6-pane `NavigationSplitView` Settings with cross-pane search, schema-versioned `.barwise.json` Export / Import, `SMAppService` Launch at Login, and redacted Diagnostic Report export.
- **Sparkle Auto-Updates & Signed DMG Distribution:** Integrated Sparkle 2 (`2.11.0`) for EdDSA-verified HTTPS updates from GitHub Releases with clean-shutdown relaunch hooks, plus signed and notarized drag-to-Applications DMG installers.
