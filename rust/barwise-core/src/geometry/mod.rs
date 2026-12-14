#![forbid(unsafe_code)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

//! Pure geometry, popover/menu window classification, empty-space hit testing,
//! Barwise Bar positioning, and drag-out insertion math (`2.1`, `2.2`, `2.3`, `2.4`).
//!
//! # Coordinate Convention
//! All coordinates use **top-left display space** (`y = 0` at the top edge of the primary
//! display, `y` increasing downward), matching `CGEvent`, `AXUIElement`, and
//! `CGWindowListCopyWindowInfo`. Swift AppKit adapters convert Cocoa bottom-left
//! `NSWindow` frames at the OS boundary.

use serde::{Deserialize, Serialize};

use crate::layout::{BarwiseBarPosition, is_protected_position_key};

/// Minimum width or height (in points) below which a window is treated as a tiny
/// utility overlay rather than a real popover or menu (`M-008`).
pub const MIN_POPOVER_DIMENSION_PT: f64 = 4.0;

/// Minimum alpha below which a window is treated as an invisible utility overlay (`M-008`).
pub const MIN_POPOVER_ALPHA: f64 = 0.05;

/// macOS 27 `Window Server` main menu bar layer (`L-006`).
pub const MAIN_MENU_BAR_LAYER: i32 = 24;

/// Maximum asymmetry (in points) allowed when detecting symmetric padded menu wrappers (`M-008`).
const SYMMETRIC_WRAPPER_TOLERANCE_PT: f64 = 2.0;

/// Minimum padding margin (in points) required to classify a window as a padded wrapper.
const MIN_WRAPPER_MARGIN_PT: f64 = 2.0;

/// Safety margin (in points) around the notch rectangle when testing empty menu bar space.
const NOTCH_EXCLUSION_MARGIN_PT: f64 = 2.0;

/// 2D point in top-left display coordinates.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct Point {
    pub x: f64,
    pub y: f64,
}

/// 2D size in points.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct Size {
    pub width: f64,
    pub height: f64,
}

/// Axis-aligned rectangle in top-left display coordinates.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl Rect {
    pub fn is_valid(&self) -> bool {
        self.x.is_finite()
            && self.y.is_finite()
            && self.width.is_finite()
            && self.height.is_finite()
            && self.width >= 0.0
            && self.height >= 0.0
    }

    pub fn max_x(&self) -> f64 {
        self.x + self.width
    }

    pub fn max_y(&self) -> f64 {
        self.y + self.height
    }

    pub fn mid_x(&self) -> f64 {
        self.x + self.width * 0.5
    }

    pub fn contains_point(&self, point: Point) -> bool {
        if !self.is_valid() || !point.x.is_finite() || !point.y.is_finite() {
            return false;
        }
        point.x >= self.x
            && point.x <= self.max_x()
            && point.y >= self.y
            && point.y <= self.max_y()
    }

    pub fn inset_by(&self, dx: f64, dy: f64) -> Self {
        Self {
            x: self.x + dx,
            y: self.y + dy,
            width: (self.width - 2.0 * dx).max(0.0),
            height: (self.height - 2.0 * dy).max(0.0),
        }
    }

    pub fn intersects(&self, other: &Self) -> bool {
        if !self.is_valid() || !other.is_valid() {
            return false;
        }
        self.x < other.max_x()
            && self.max_x() > other.x
            && self.y < other.max_y()
            && self.max_y() > other.y
    }
}

/// Lightweight window metadata extracted from `CGWindowListCopyWindowInfo`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct WindowSnapshot {
    pub window_id: u32,
    pub owner_pid: i32,
    pub layer: i32,
    pub alpha: f64,
    pub bounds: Rect,
    pub is_onscreen: bool,
}

/// A real popover or menu window detected for an invoked app after filtering & unwrapping.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct ClassifiedPopoverWindow {
    pub window_id: u32,
    pub owner_pid: i32,
    pub layer: i32,
    pub effective_bounds: Rect,
    pub unwrapped_margin: f64,
}

/// Menu bar geometry for a single display (`B6`, `2.1`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct DisplayMenuBarGeometry {
    pub display_id: String,
    pub screen_bounds: Rect,
    pub menu_bar_height: f64,
    pub notch_rect: Option<Rect>,
    pub is_fullscreen_hidden: bool,
}

/// Visible menu bar status-item frame mapped to its `TrailingItemPreferredPositions` key.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct MenuBarSlotFrame {
    pub key: String,
    pub app_id: String,
    pub bounds: Rect,
}

/// Classification of a cursor point for empty menu bar space triggers (`B6` / `L-008`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum EmptySpaceHitResult {
    EmptySpace,
    OutsideMenuBar,
    FullScreenHidden,
    OverAppMenu,
    OverStatusItem,
    OverNotch,
}

/// Target insertion slot computed during custom drag-out onto the top menu bar (`2.4`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct DragInsertionSlot {
    /// Neighbor immediately to the LEFT of the insertion line (larger distance from right edge).
    pub left_neighbor_key: Option<String>,
    /// Neighbor immediately to the RIGHT of the insertion line (smaller distance from right edge).
    pub right_neighbor_key: Option<String>,
    /// X coordinate (in top-left display coordinates) where the visual insertion bar should draw.
    pub indicator_x: f64,
}

/// Returns `true` if `window` should be ignored as a tiny or transparent utility overlay (`M-008`).
#[uniffi::export]
pub fn is_utility_overlay_window(window: WindowSnapshot) -> bool {
    is_utility_overlay_window_ref(&window)
}

pub fn is_utility_overlay_window_ref(window: &WindowSnapshot) -> bool {
    if !window.bounds.is_valid() || !window.alpha.is_finite() {
        return true;
    }
    window.alpha < MIN_POPOVER_ALPHA
        || window.bounds.width < MIN_POPOVER_DIMENSION_PT
        || window.bounds.height < MIN_POPOVER_DIMENSION_PT
}

/// Detects active popover/menu windows owned by `owner_pid`, filtering out tiny/invisible
/// utility overlays (`< 4x4 pt` or `< 0.05` alpha) and unwrapping symmetric padded menu
/// wrapper frames (`M-008`).
#[uniffi::export]
pub fn detect_open_popover_windows(
    owner_pid: i32,
    windows: Vec<WindowSnapshot>,
    menu_bar_bottom_y: f64,
    screen_bounds: Rect,
) -> Vec<ClassifiedPopoverWindow> {
    if owner_pid <= 0 || !screen_bounds.is_valid() || !menu_bar_bottom_y.is_finite() {
        return Vec::new();
    }

    let owner_windows: Vec<&WindowSnapshot> = windows
        .iter()
        .filter(|w| w.owner_pid == owner_pid && !is_utility_overlay_window_ref(w))
        .collect();

    let mut results = Vec::new();

    for candidate in &owner_windows {
        if !candidate.is_onscreen {
            continue;
        }
        // Ignore the menu bar band itself and standard desktop windows at layer <= 0 that
        // sit far below the menu bar (popovers and menus float at layer >= 3 or touch near menu bar).
        if candidate.layer == MAIN_MENU_BAR_LAYER
            && candidate.bounds.max_y() <= menu_bar_bottom_y + 2.0
        {
            continue;
        }

        let (effective_bounds, unwrapped_margin) =
            unwrap_symmetric_wrapper(candidate, &owner_windows);

        // Must be positioned on this display and below (or anchored right at) the menu bar.
        if !effective_bounds.intersects(&screen_bounds) {
            continue;
        }
        if effective_bounds.max_y() <= menu_bar_bottom_y + 2.0 {
            continue;
        }
        // Popovers/menus appear anchored near the menu bar (or above normal window layer).
        let is_elevated_layer = candidate.layer >= 3;
        let touches_menu_bar_zone = effective_bounds.y <= menu_bar_bottom_y + 48.0;
        if !is_elevated_layer && !touches_menu_bar_zone {
            continue;
        }

        results.push(ClassifiedPopoverWindow {
            window_id: candidate.window_id,
            owner_pid: candidate.owner_pid,
            layer: candidate.layer,
            effective_bounds,
            unwrapped_margin,
        });
    }

    results
}

/// Checks if an on-screen window `candidate` symmetrically wraps an off-screen child window
/// of the same app and layer (macOS 27 shadow/padding wrapper quirk, `M-008`).
fn unwrap_symmetric_wrapper(
    candidate: &WindowSnapshot,
    same_owner_windows: &[&WindowSnapshot],
) -> (Rect, f64) {
    let mut best_match: Option<(Rect, f64)> = None;

    for other in same_owner_windows {
        if other.window_id == candidate.window_id
            || other.is_onscreen
            || other.layer != candidate.layer
        {
            continue;
        }
        let left = other.bounds.x - candidate.bounds.x;
        let right = candidate.bounds.max_x() - other.bounds.max_x();
        let top = other.bounds.y - candidate.bounds.y;
        let bottom = candidate.bounds.max_y() - other.bounds.max_y();

        if left >= MIN_WRAPPER_MARGIN_PT
            && right >= MIN_WRAPPER_MARGIN_PT
            && top >= MIN_WRAPPER_MARGIN_PT
            && bottom >= MIN_WRAPPER_MARGIN_PT
            && (left - right).abs() <= SYMMETRIC_WRAPPER_TOLERANCE_PT
            && (top - bottom).abs() <= SYMMETRIC_WRAPPER_TOLERANCE_PT
            && (left - top).abs() <= SYMMETRIC_WRAPPER_TOLERANCE_PT
        {
            let avg_margin = (left + right + top + bottom) * 0.25;
            match best_match {
                Some((_, best_margin)) if avg_margin >= best_margin => {}
                _ => best_match = Some((other.bounds, avg_margin)),
            }
        }
    }

    best_match.unwrap_or((candidate.bounds, 0.0))
}

/// Classifies whether `point` lies on empty menu bar space on `display` (`B6` / `L-008`).
#[uniffi::export]
pub fn classify_menu_bar_point(
    point: Point,
    display: DisplayMenuBarGeometry,
    app_menu_frames: Vec<Rect>,
    status_item_frames: Vec<Rect>,
) -> EmptySpaceHitResult {
    if !point.x.is_finite()
        || !point.y.is_finite()
        || !display.screen_bounds.is_valid()
        || !display.menu_bar_height.is_finite()
        || display.menu_bar_height <= 0.0
    {
        return EmptySpaceHitResult::OutsideMenuBar;
    }

    if display.is_fullscreen_hidden {
        return EmptySpaceHitResult::FullScreenHidden;
    }

    let menu_bar_band = Rect {
        x: display.screen_bounds.x,
        y: display.screen_bounds.y,
        width: display.screen_bounds.width,
        height: display.menu_bar_height,
    };
    if !menu_bar_band.contains_point(point) {
        return EmptySpaceHitResult::OutsideMenuBar;
    }

    if let Some(notch) = display.notch_rect {
        let padded_notch = notch.inset_by(-NOTCH_EXCLUSION_MARGIN_PT, 0.0);
        if padded_notch.contains_point(point) {
            return EmptySpaceHitResult::OverNotch;
        }
    }

    if app_menu_frames.iter().any(|rect| rect.contains_point(point)) {
        return EmptySpaceHitResult::OverAppMenu;
    }

    if status_item_frames
        .iter()
        .any(|rect| rect.contains_point(point))
    {
        return EmptySpaceHitResult::OverStatusItem;
    }

    EmptySpaceHitResult::EmptySpace
}

/// Computes the clamped top-left screen frame for the floating Barwise Bar (`2.1`).
#[uniffi::export]
pub fn compute_barwise_bar_frame(
    position: BarwiseBarPosition,
    panel_size: Size,
    anchor_frame: Option<Rect>,
    cursor_point: Option<Point>,
    display: DisplayMenuBarGeometry,
    top_gap: f64,
    horizontal_margin: f64,
) -> Rect {
    let margin = if horizontal_margin.is_finite() && horizontal_margin >= 0.0 {
        horizontal_margin
    } else {
        8.0
    };
    let gap = if top_gap.is_finite() && top_gap >= 0.0 {
        top_gap
    } else {
        6.0
    };

    let screen = display.screen_bounds;
    let max_width = (screen.width - 2.0 * margin).max(1.0);
    let width = if panel_size.width.is_finite() && panel_size.width > 0.0 {
        panel_size.width.min(max_width)
    } else {
        200.0_f64.min(max_width)
    };
    let height = if panel_size.height.is_finite() && panel_size.height > 0.0 {
        panel_size.height
    } else {
        44.0
    };

    let desired_center_x = match position {
        BarwiseBarPosition::UnderIcon => anchor_frame
            .filter(|r| r.is_valid())
            .map(|r| r.mid_x())
            .unwrap_or_else(|| screen.max_x() - margin - width * 0.5),
        BarwiseBarPosition::UnderNotch => display
            .notch_rect
            .filter(|r| r.is_valid())
            .map(|r| r.mid_x())
            .unwrap_or_else(|| screen.mid_x()),
        BarwiseBarPosition::RightEdge => screen.max_x() - margin - width * 0.5,
        BarwiseBarPosition::AtCursor => cursor_point
            .filter(|p| p.x.is_finite())
            .map(|p| p.x)
            .unwrap_or_else(|| screen.mid_x()),
    };

    let min_x = screen.x + margin;
    let max_x = (screen.max_x() - margin - width).max(min_x);
    let clamped_x = (desired_center_x - width * 0.5).clamp(min_x, max_x);

    let y = screen.y + display.menu_bar_height.max(0.0) + gap;

    Rect {
        x: clamped_x,
        y,
        width,
        height,
    }
}

/// Determines whether `display_bounds` is currently in a native macOS Full-Screen Space
/// or has its menu bar auto-hidden, using on-screen `CGWindowList` snapshots (`C8`).
///
/// - `barwise_pid`: Barwise's own process ID (excluded when checking for macOS `layer = 24`
///   menu bar windows and full-screen windows so our own overlay never fools detection).
/// - `system_desktop_pids`: PIDs like `Dock` or `Finder` whose desktop background windows
///   should not be mistaken for a full-screen foreground app (note: Finder full-screen
///   windows sit at `layer = 0` and are caught if needed; Wallpaper sits far below `layer = 0`).
#[uniffi::export]
pub fn is_display_fullscreen_or_menu_hidden(
    display_bounds: Rect,
    onscreen_windows: Vec<WindowSnapshot>,
    barwise_pid: i32,
    dock_pid: i32,
) -> bool {
    if !display_bounds.is_valid()
        || display_bounds.width < 120.0
        || display_bounds.height < 120.0
    {
        return false;
    }

    let mut has_any_non_barwise_window = false;
    let mut has_system_menu_bar_on_display = false;

    let top_band = Rect {
        x: display_bounds.x,
        y: display_bounds.y,
        width: display_bounds.width,
        height: 48.0,
    };

    for win in &onscreen_windows {
        if !win.is_onscreen || !win.bounds.is_valid() {
            continue;
        }
        if win.owner_pid == barwise_pid {
            continue;
        }
        has_any_non_barwise_window = true;

        // Signal 1: Native full-screen application window covering this entire display at layer 0.
        if win.layer == 0 && win.owner_pid != dock_pid && win.alpha >= 0.5 {
            let covers_width = win.bounds.width >= display_bounds.width * 0.98;
            let covers_height = win.bounds.height >= display_bounds.height * 0.98;
            let aligned_x = (win.bounds.x - display_bounds.x).abs() <= 4.0;
            let aligned_y = (win.bounds.y - display_bounds.y).abs() <= 4.0;
            if covers_width && covers_height && aligned_x && aligned_y {
                return true;
            }
        }

        // Signal 2: Presence of macOS Window Server's main menu bar window (layer 24) at the top
        // of this display. When menu bar is auto-hidden (in full-screen or desktop auto-hide),
        // Window Server removes or shifts this layer-24 band off-screen.
        if win.layer == MAIN_MENU_BAR_LAYER
            && win.alpha > 0.01
            && win.bounds.height >= 16.0
            && win.bounds.height <= 64.0
            && win.bounds.width >= display_bounds.width * 0.5
            && win.bounds.y >= display_bounds.y - 2.0
            && win.bounds.y <= display_bounds.y + 4.0
            && win.bounds.intersects(&top_band)
        {
            has_system_menu_bar_on_display = true;
        }
    }

    // If we received a populated on-screen window list and macOS's layer-24 menu bar is absent
    // from this display's top band, treat the menu bar as hidden.
    has_any_non_barwise_window && !has_system_menu_bar_on_display
}

/// Computes the nearest valid menu bar insertion slot for custom drag-out (`2.4`).
///
/// `visible_slots` may be passed in any order; this function filters valid frames,
/// sorts left-to-right (ascending `x`), and never allows dropping to the right of
/// protected anchor `module:Clock`.
#[uniffi::export]
pub fn compute_drag_insertion_slot(
    cursor_x: f64,
    visible_slots: Vec<MenuBarSlotFrame>,
) -> Option<DragInsertionSlot> {
    if !cursor_x.is_finite() {
        return None;
    }

    let mut slots: Vec<MenuBarSlotFrame> = visible_slots
        .into_iter()
        .filter(|s| s.bounds.is_valid() && !s.key.trim().is_empty())
        .collect();

    if slots.is_empty() {
        return None;
    }

    slots.sort_by(|a, b| {
        a.bounds
            .x
            .total_cmp(&b.bounds.x)
            .then_with(|| a.key.cmp(&b.key))
    });

    // Build candidate gap indices 0..=slots.len(), excluding any gap to the right of module:Clock.
    let mut best_gap: Option<(f64, DragInsertionSlot)> = None;

    for gap_index in 0..=slots.len() {
        let left_slot = if gap_index > 0 {
            Some(&slots[gap_index - 1])
        } else {
            None
        };
        let right_slot = if gap_index < slots.len() {
            Some(&slots[gap_index])
        } else {
            None
        };

        // Never drop to the right of protected anchors (Clock sits at rightmost position 0.0).
        if let Some(left) = left_slot {
            if is_protected_position_key(&left.key) {
                continue;
            }
        }

        let indicator_x = match (left_slot, right_slot) {
            (Some(l), Some(r)) => (l.bounds.max_x() + r.bounds.x) * 0.5,
            (None, Some(r)) => r.bounds.x - 4.0,
            (Some(l), None) => l.bounds.max_x() + 4.0,
            (None, None) => continue,
        };

        let dist = (cursor_x - indicator_x).abs();
        let candidate = DragInsertionSlot {
            left_neighbor_key: left_slot.map(|s| s.key.clone()),
            right_neighbor_key: right_slot.map(|s| s.key.clone()),
            indicator_x,
        };

        match &best_gap {
            Some((best_dist, _)) if dist >= *best_dist => {}
            _ => best_gap = Some((dist, candidate)),
        }
    }

    best_gap.map(|(_, slot)| slot)
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;

    use super::*;

    fn sample_display() -> DisplayMenuBarGeometry {
        DisplayMenuBarGeometry {
            display_id: "main".to_string(),
            screen_bounds: Rect {
                x: 0.0,
                y: 0.0,
                width: 1512.0,
                height: 982.0,
            },
            menu_bar_height: 30.0,
            notch_rect: Some(Rect {
                x: 656.0,
                y: 0.0,
                width: 200.0,
                height: 30.0,
            }),
            is_fullscreen_hidden: false,
        }
    }

    #[test]
    fn filters_tiny_and_transparent_utility_overlays_m008() {
        let tiny = WindowSnapshot {
            window_id: 1,
            owner_pid: 500,
            layer: 101,
            alpha: 1.0,
            bounds: Rect {
                x: 400.0,
                y: 40.0,
                width: 1.0,
                height: 1.0,
            },
            is_onscreen: true,
        };
        let ghost = WindowSnapshot {
            window_id: 2,
            owner_pid: 500,
            layer: 101,
            alpha: 0.02,
            bounds: Rect {
                x: 400.0,
                y: 40.0,
                width: 240.0,
                height: 180.0,
            },
            is_onscreen: true,
        };
        let real_popover = WindowSnapshot {
            window_id: 3,
            owner_pid: 500,
            layer: 25,
            alpha: 1.0,
            bounds: Rect {
                x: 1100.0,
                y: 34.0,
                width: 240.0,
                height: 160.0,
            },
            is_onscreen: true,
        };

        assert!(is_utility_overlay_window(tiny.clone()));
        assert!(is_utility_overlay_window(ghost.clone()));
        assert!(!is_utility_overlay_window(real_popover.clone()));

        let detected = detect_open_popover_windows(
            500,
            vec![tiny, ghost, real_popover],
            30.0,
            sample_display().screen_bounds,
        );
        assert_eq!(detected.len(), 1);
        assert_eq!(detected[0].window_id, 3);
        assert_eq!(detected[0].unwrapped_margin, 0.0);
    }

    #[test]
    fn unwraps_symmetric_padded_menu_wrapper_frames_m008() {
        // Real menu at (1000, 30, 220, 180) wrapped by a 20pt shadow frame extending to y = 10.
        let inner_offscreen = WindowSnapshot {
            window_id: 10,
            owner_pid: 777,
            layer: 101,
            alpha: 1.0,
            bounds: Rect {
                x: 1000.0,
                y: 30.0,
                width: 220.0,
                height: 180.0,
            },
            is_onscreen: false,
        };
        let outer_wrapper = WindowSnapshot {
            window_id: 11,
            owner_pid: 777,
            layer: 101,
            alpha: 1.0,
            bounds: Rect {
                x: 980.0,
                y: 10.0,
                width: 260.0,
                height: 220.0,
            },
            is_onscreen: true,
        };

        let detected = detect_open_popover_windows(
            777,
            vec![inner_offscreen, outer_wrapper],
            30.0,
            sample_display().screen_bounds,
        );
        assert_eq!(detected.len(), 1);
        assert_eq!(detected[0].window_id, 11);
        assert_eq!(detected[0].effective_bounds.y, 30.0);
        assert_eq!(detected[0].effective_bounds.width, 220.0);
        assert!((detected[0].unwrapped_margin - 20.0).abs() < 0.01);
    }

    #[test]
    fn classifies_empty_menu_bar_space_and_all_exclusions() {
        let display = sample_display();
        let app_menus = vec![Rect {
            x: 0.0,
            y: 0.0,
            width: 420.0,
            height: 30.0,
        }];
        let status_items = vec![Rect {
            x: 1200.0,
            y: 0.0,
            width: 312.0,
            height: 30.0,
        }];

        assert_eq!(
            classify_menu_bar_point(
                Point { x: 500.0, y: 15.0 },
                display.clone(),
                app_menus.clone(),
                status_items.clone(),
            ),
            EmptySpaceHitResult::EmptySpace
        );
        assert_eq!(
            classify_menu_bar_point(
                Point { x: 200.0, y: 15.0 },
                display.clone(),
                app_menus.clone(),
                status_items.clone(),
            ),
            EmptySpaceHitResult::OverAppMenu
        );
        assert_eq!(
            classify_menu_bar_point(
                Point { x: 750.0, y: 15.0 },
                display.clone(),
                app_menus.clone(),
                status_items.clone(),
            ),
            EmptySpaceHitResult::OverNotch
        );
        assert_eq!(
            classify_menu_bar_point(
                Point { x: 1300.0, y: 15.0 },
                display.clone(),
                app_menus.clone(),
                status_items.clone(),
            ),
            EmptySpaceHitResult::OverStatusItem
        );
        assert_eq!(
            classify_menu_bar_point(
                Point { x: 500.0, y: 45.0 },
                display.clone(),
                app_menus.clone(),
                status_items.clone(),
            ),
            EmptySpaceHitResult::OutsideMenuBar
        );

        let mut fullscreen = display;
        fullscreen.is_fullscreen_hidden = true;
        assert_eq!(
            classify_menu_bar_point(
                Point { x: 500.0, y: 15.0 },
                fullscreen,
                app_menus,
                status_items,
            ),
            EmptySpaceHitResult::FullScreenHidden
        );
    }

    #[test]
    fn detects_fullscreen_app_and_missing_menu_bar_while_ignoring_barwise_own_overlay() {
        let display_bounds = sample_display().screen_bounds;
        let barwise_pid = 2300;
        let dock_pid = 400;

        // Normal desktop: Window Server menu bar at layer 24 + normal app window below menu bar.
        let desktop_windows = vec![
            WindowSnapshot {
                window_id: 1,
                owner_pid: 150, // Window Server
                layer: MAIN_MENU_BAR_LAYER,
                alpha: 1.0,
                bounds: Rect {
                    x: 0.0,
                    y: 0.0,
                    width: 1512.0,
                    height: 30.0,
                },
                is_onscreen: true,
            },
            WindowSnapshot {
                window_id: 2,
                owner_pid: 900, // Safari normal window
                layer: 0,
                alpha: 1.0,
                bounds: Rect {
                    x: 100.0,
                    y: 40.0,
                    width: 1200.0,
                    height: 800.0,
                },
                is_onscreen: true,
            },
        ];
        assert!(!is_display_fullscreen_or_menu_hidden(
            display_bounds,
            desktop_windows,
            barwise_pid,
            dock_pid
        ));

        // Safari Full-Screen: Barwise's own layer 24 overlay is on-screen, Window Server menu bar
        // is gone, and Safari covers 1512x982 at layer 0 -> MUST detect full-screen hidden!
        let fullscreen_windows = vec![
            WindowSnapshot {
                window_id: 10,
                owner_pid: barwise_pid,
                layer: MAIN_MENU_BAR_LAYER,
                alpha: 1.0,
                bounds: Rect {
                    x: 0.0,
                    y: 0.0,
                    width: 1512.0,
                    height: 36.0,
                },
                is_onscreen: true,
            },
            WindowSnapshot {
                window_id: 11,
                owner_pid: 900, // Safari full-screen
                layer: 0,
                alpha: 1.0,
                bounds: display_bounds,
                is_onscreen: true,
            },
        ];
        assert!(is_display_fullscreen_or_menu_hidden(
            display_bounds,
            fullscreen_windows,
            barwise_pid,
            dock_pid
        ));

        // Even if Window Server peeks the menu bar in full-screen, full-screen Safari window at
        // layer 0 covering the full display still hides Barwise overlay (C8).
        let fullscreen_peeking = vec![
            WindowSnapshot {
                window_id: 20,
                owner_pid: 150,
                layer: MAIN_MENU_BAR_LAYER,
                alpha: 1.0,
                bounds: Rect {
                    x: 0.0,
                    y: 0.0,
                    width: 1512.0,
                    height: 30.0,
                },
                is_onscreen: true,
            },
            WindowSnapshot {
                window_id: 21,
                owner_pid: 900,
                layer: 0,
                alpha: 1.0,
                bounds: display_bounds,
                is_onscreen: true,
            },
        ];
        assert!(is_display_fullscreen_or_menu_hidden(
            display_bounds,
            fullscreen_peeking,
            barwise_pid,
            dock_pid
        ));
    }

    #[test]
    fn drag_insertion_slot_never_drops_right_of_clock() {
        let slots = vec![
            MenuBarSlotFrame {
                key: "status:com.example.a::Item-0".to_string(),
                app_id: "com.example.a".to_string(),
                bounds: Rect {
                    x: 1300.0,
                    y: 0.0,
                    width: 24.0,
                    height: 30.0,
                },
            },
            MenuBarSlotFrame {
                key: "module:Clock".to_string(),
                app_id: "module:Clock".to_string(),
                bounds: Rect {
                    x: 1420.0,
                    y: 0.0,
                    width: 80.0,
                    height: 30.0,
                },
            },
        ];

        // Even if cursor is far to the right of Clock (1510), slot stops between `a` and `Clock`.
        let slot = compute_drag_insertion_slot(1510.0, slots).expect("slot");
        assert_eq!(
            slot.left_neighbor_key.as_deref(),
            Some("status:com.example.a::Item-0")
        );
        assert_eq!(slot.right_neighbor_key.as_deref(), Some("module:Clock"));
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]

        #[test]
        fn prop_barwise_bar_frame_always_clamps_within_display_bounds(
            panel_w in 40.0f64..1600.0,
            panel_h in 24.0f64..400.0,
            anchor_x in -200.0f64..2000.0,
            cursor_x in -200.0f64..2000.0,
            pos_idx in 0u8..4,
        ) {
            let display = sample_display();
            let pos = match pos_idx {
                0 => BarwiseBarPosition::UnderIcon,
                1 => BarwiseBarPosition::UnderNotch,
                2 => BarwiseBarPosition::RightEdge,
                _ => BarwiseBarPosition::AtCursor,
            };
            let frame = compute_barwise_bar_frame(
                pos,
                Size { width: panel_w, height: panel_h },
                Some(Rect { x: anchor_x, y: 0.0, width: 28.0, height: 30.0 }),
                Some(Point { x: cursor_x, y: 15.0 }),
                display.clone(),
                6.0,
                8.0,
            );
            prop_assert!(frame.is_valid());
            prop_assert!(frame.x >= display.screen_bounds.x + 7.99);
            prop_assert!(frame.max_x() <= display.screen_bounds.max_x() - 7.99);
            prop_assert!(frame.y >= display.menu_bar_height + 5.99);
        }
    }
}
