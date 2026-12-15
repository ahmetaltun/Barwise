# Changelog

All notable user-facing changes to Barwise are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and Barwise adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

---

## [1.0.0] - Unreleased

### Added
- **3-Section Menu Bar Organization:** Organize third-party apps and supported macOS system controls across **Visible**, **Hidden**, and **Always Hidden** (`⌥`-click) sections with cursor-free reordering (`TrailingItemPreferredPositions`), **Show While Frontmost** (500ms Rust dwell debounce), **New App Default** rule, per-display reveal modes (**Barwise Bar** vs. **Inline Expand**), and passive visual separators.
- **Toggleable Secondary Menu Bar ("Barwise Bar"):** Borderless, non-activating Liquid Glass floating `NSPanel` with multi-row wrap, customizable positioning, icon size/spacing/labels, click/hover/empty-space/hotkey triggers, zero-flicker `AXMenu` mirroring, and transient-reveal fallback for custom popovers and `MenuBarExtra(.window)`.
- **Two-Way ⌘-Drag Direct-to-Drawer:** `⌘`-drag items from the top menu bar into `Hidden` / `Always Hidden` drop pills, or drag items out of Barwise Bar onto a chosen top menu bar slot via custom pointer tracking.
- **Quick Keyboard Search (`⌃⌥⌘K`):** Compact Liquid Glass search palette powered by Rust `nucleo-matcher` fuzzy matching across all sections.
- **Menu Bar Visual Customization & Spacing:** Per-display click-through overlays (`Full Width`, `Rounded`, `Split Pills`), `Liquid Glass` / `Solid` / `Linear Gradient` fills, separate Light & Dark Mode themes, 6 built-in curated presets + custom themes, independent Barwise Bar styling, and top menu bar + floating bar horizontal item spacing controls.
- **Presentation Mode & Crash-Safe Recovery:** Manual and optional Auto-Presentation mode for display mirroring / Screen Sharing, atomic Rust write-ahead recovery journal (`fsync` + rename), clean restore on quit/`SIGTERM`/`SIGINT`, and Emergency Restore All.
- **Guided Onboarding, Settings & Backup:** Step-by-step first-launch Setup Assistant with macOS 27.3+ *System & App Protection Override* guidance, native 6-pane `NavigationSplitView` Settings with cross-pane search, schema-versioned `.barwise.json` Export / Import, `SMAppService` Launch at Login, and redacted Diagnostic Report export.
- **Sparkle Auto-Updates & Signed DMG Distribution:** Integrated Sparkle 2 (`2.11.0`) for EdDSA-verified HTTPS updates from GitHub Releases with clean-shutdown relaunch hooks, plus signed and notarized drag-to-Applications DMG installers.
