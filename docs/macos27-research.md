# macOS 27 ("Golden Gate") Menu Bar Technical Reference

Distilled engineering reference from December 2026 research into macOS 27 Golden Gate menu bar behavior. Items marked `[To Verify in VM]` must be empirically confirmed in our macOS 27 UTM VM during Phase 0 / Phase 1 and promoted to `docs/learnings.md`.

---

## 1. Single-Window `MenuBarAgent` Model

- macOS 27 runs on **Apple Silicon only** and moves all menu bar item rendering into a single system process (`MenuBarAgent`) with **one window per display**.
- Individual `NSStatusItem`s no longer have separate `CGWindowList` windows.
- Any `NSStatusItem` whose width reaches half the display width (`>= screenWidth / 2`) is silently discarded by `MenuBarAgent`.
- macOS 27 adds a native overflow button (`«` / `•••`) when items collide with the notch or run out of space, but provides no per-app hiding rules, secondary bar, or visual styling.

---

## 2. Protected Plists (Option A Backend)

### A. Per-App Visibility Switch List
- **Path:** `~/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist`
- **Key:** `trackedApplications` (Data: nested binary property list)
- **Structure:** Alternating `[key, entry, key, entry, ...]` array:
  ```text
  Key:   { bundle: { _0: "com.example.app" } }
         (or { adhocBinary: { _0: { relative: "file:///.../MacOS/App" } } })
  Entry: {
           isAllowed: true | false,
           location: { ... },
           menuItemLocations: [ { bundle: { _0: "com.example.helper" } }, ... ]
         }
  ```
- **Critical Rules:**
  1. Access via explicit file path through `CFPreferences` (not `UserDefaults(suiteName:)`).
  2. Call `CFPreferencesAppSynchronize` before every read to avoid dropping new entries added by `MenuBarAgent`.
  3. **Never synthesize entries from scratch**—`MenuBarAgent` ignores/replaces them. Only flip `isAllowed` on existing entries and preserve every other field untouched.
  4. **LoginItem / Helper resolution:** An app's status item may be owned by a helper process (`Contents/Library/LoginItems`). Match by outer key first; if absent, scan `menuItemLocations` for the helper's bundle ID.
  5. **Stall recovery:** Occasionally `MenuBarAgent` stops observing switch edits after many changes; if switched-off items remain drawn after ~1.5 s, offering/triggering a bounded `MenuBarAgent` restart (rate-limited, e.g., max once per 30 s) re-syncs it.

### B. Menu Bar Item Ordering
- **Path:** `~/Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar.plist` *(Verified container name `com.apple.MenuBar` without `group.` prefix on macOS 27.2.1 Build 26B131)*
- **Key:** `TrailingItemPreferredPositions` (Dictionary: `String -> Number`)
- **Keys:**
  - App status items: `"status:<bundleID>::<autosaveName>"`
  - System controls: `"module:<Key>"` (e.g., `"module:Clock" => 0`)
- **Coordinate System:** Distance in points from the **right edge** of the menu bar (larger value = further left).
- **Reordering Strategy:** Place an item between two neighbors by writing the midpoint of their preferred positions while the item is switched off, then switching it back on—zero mouse movement required.

### C. System Menu Bar Controls (`com.apple.controlcenter`, current host)
- Values: `8` = hide, `2` = show when active, `18` = always show, missing = system default.
- Known keys (`com.apple.menuextra.<id>` ↔ preference key):
  - `wifi` ↔ `WiFi`
  - `bluetooth` ↔ `Bluetooth`
  - `airdrop` ↔ `AirDrop`
  - `focusmode` ↔ `FocusModes`
  - `screen-mirroring` ↔ `ScreenMirroring`
  - `display` ↔ `Display`
  - `sound` ↔ `Sound`
  - `now-playing` ↔ `NowPlaying`
  - `user` ↔ `UserSwitcher`
  - `timer` ↔ `Timer`
  - `TimeMachine` ↔ `TimeMachine`
  - `vpn` ↔ `VPN`
- Separate process controls:
  - Spotlight (`com.apple.campo`): `MenuItemHidden` (bool, `true` hides) in `com.apple.Spotlight` (current host).
  - Text Input (`com.apple.TextInputMenuAgent`): `visible` (bool, `false` hides) in `com.apple.TextInputMenu` (any host).
- Clock and Control Center have no user hide switch and remain visible.

---

## 3. Accessibility (`AXUIElement`) & Menu Invocation

- **Observing changes:** Subscribe to `AXLayoutChanged` on `MenuBarAgent`'s application `AXUIElement` (not individual menu bar windows). Watch `MenuBarAgent`'s PID with `DispatchSourceProcess` to reattach after restarts.
- **Reading items:** Each running app exposes `AXExtrasMenuBar` containing `AXMenuBarItem` children (subrole `AXMenuExtra`)—even while switched off in `trackedApplications`.
- **AX Menu Mirroring (Zero-Flicker Path):**
  - Reading children of a hidden item's `AXMenu` triggers the app's `menuNeedsUpdate`.
  - Barwise renders a native `NSMenu` right underneath the clicked icon in the Barwise Bar; choosing an entry invokes `AXPress` on the corresponding `AXMenuItem` (including submenus).
- **Popover & SwiftUI `MenuBarExtra(.window)` Fallback:**
  - Custom popovers (if never drawn since launch) and window-style SwiftUI `MenuBarExtra`s ignore `AXPress` while switched off.
  - Fallback: temporarily enable the item adjacent to Barwise's anchor icon, dispatch a real HID-sourced click (`CGEvent` with click state), watch for the opened menu/popover window to close, and re-hide it.
  - **Window Filtering:** Ignore persistent tiny/invisible utility overlays (`opacity < 0.05` or `width/height < 4 pt`) and unwrap symmetric padded menu wrapper frames when detecting open popovers/menus.

---

## 4. `NSStatusItem` Click & Visual Quirks on macOS 27

- `MenuBarAgent` intercepts mouse-down and synthesizes paired mouse-down/mouse-up at the center of the status item.
  - Keep Barwise's status item a single clean click target.
  - Inspect `NSEvent.modifierFlags` / real `NSEvent.mouseLocation` / passive monitors rather than relying on `event.locationInWindow` or double-click counts.
- `MenuBarAgent` ignores status-item button highlight state → reflect open/closed state by switching the SF Symbol.

---

## 5. Empty Menu Bar Space Hover/Click & Two-Way ⌘-Drag on macOS 27

### A. Empty Menu Bar Space Detection (`B6`)
- There is no system show-on-hover or empty-bar-click API on macOS 27; apps implement it via a passive `CGEventTap` (`mouseMoved` / `leftMouseDown`) + geometry/AX hit-testing.
- **Zero-polling bounds cache:** Walk running apps' `AXExtrasMenuBar` frames and rebuild the lookup cache only on `AXLayoutChanged`—never query WindowServer or AX synchronously on every mouse-move event.
- **Required Exclusions:** Suppress triggers when the cursor is over any status item, over the frontmost app's left `AXMenuBar` titles, inside the MacBook notch band, or when the menu bar is auto-hidden in full-screen mode.
- **Hover / Click Permission Latch:** After an explicit click-reveal, latch `hoverAllowed = false` so hover-reveal does not fight click-reveal; never block conceal-on-leave, and reset `hoverAllowed = true` after concealing.

### B. Two-Way ⌘-Drag Direct-to-Drawer (`A5`)
- **Drag-In (`Menu Bar -> Barwise Bar`):** Because `MenuBarAgent` slides status items aside during a ⌘-drag, Barwise's own anchor icon moves out from under the cursor and cannot act as the drop target. Instead, present a non-activating drop panel directly beneath the anchor icon (`Hidden` and `Always Hidden` pills).
- **Stale Hit-Test Guard:** Immediately after switching an item off (~1s window), `MenuBarAgent` may still report the old slot; if the hit-tested item is already hidden, identify the dragged item from `MenuBarAgent`'s temporary drag window rising above the top of the screen.
- **Drop Timing:** When released below the menu bar onto the drop panel, `MenuBarAgent` snaps the item back into the bar first; wait ~50ms before flipping `isAllowed = false`.
- **Drag-Out (`Barwise Bar -> Menu Bar`):** Never use `NSDraggingSession` when dragging upward toward the top edge of the screen—macOS opens Mission Control. Use custom pointer tracking with an insertion marker, write the midpoint into `TrailingItemPreferredPositions`, then switch the item back on.

---

## 6. Permissions & Signing Notes for macOS 27

- **Accessibility:** Request via `AXIsProcessTrustedWithOptions`; macOS 27 TCC panel lists apps once requested, and grants bind to the code signature's designated requirement.
- **Two-File Grant:** Present `NSOpenPanel` pre-navigated to each plist's directory with only the target plist selectable; store security-scoped bookmarks and renew on launch. Takes effect immediately without relaunching.
- **Stable Signing:** Pin designated requirement (`designated => identifier "com.barwise.app"`) or use a stable local signing cert so rebuilds do not reset Accessibility grants in the UTM VM.
- **`/Applications` Install:** Always install and launch `Barwise.app` from `/Applications/Barwise.app` inside the VM.

---

## 7. Open Hypotheses `[To Verify in VM]`

1. **[Verified in VM — macOS 27.2.1 (26B131)]** `Window Server` composites the menu bar at `layer = 24` (`kCGMainMenuWindowLevel`, `height = 30pt`); `layer = 25` draws over glyphs; `layer = 24` sits behind `Window Server`, and an `NSPanel` subclass overriding `constrainFrameRect(_:to:)` is required to position overlays at `y = 0` for `layer <= 23`.
2. **[Verified in VM — macOS 27.2.1 (26B131)]** Liquid Glass `.glassEffect()` and Split/Rounded/Full overlays at `layer = 24` render cleanly behind crisp glyphs once `Reduce transparency` (`com.apple.universalaccess`) and macOS's opaque menu bar background are OFF (`L-019`), and auto-hide cleanly in native Full-Screen Spaces via on-screen `CGWindowList` inspection + post-Space-animation settle recompute (`M-022`).
3. **[Verified in VM — macOS 27.2.1 (26B131)]** Exact `trackedApplications` and `TrailingItemPreferredPositions` schemas captured in `docs/fixtures/macos27_2_1_26B131_sanitized_plists.json` (confirming container name `com.apple.MenuBar` without `group.` prefix, multi-item apps sharing one bundle switch, tied float positions, and `adhocBinary` inside `menuItemLocations`).
