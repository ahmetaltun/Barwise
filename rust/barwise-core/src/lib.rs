#![deny(unsafe_code)]

//! Barwise Rust core.
//!
//! Platform-independent domain logic exposed to Swift via UniFFI.
//! Phase 0 exposes only a minimal health/echo API so the Swift FFI
//! pipeline (staticlib + generated bindings) can be verified end to end
//! before any layout, journal, or theme logic is added.

uniffi::setup_scaffolding!();

pub mod config;
pub mod error;
pub mod geometry;
pub mod health;
pub mod journal;
pub mod layout;
pub mod plist_store;
pub mod search;
pub mod spacing;
pub mod state;
pub mod theme;

pub use config::{
    BarwiseExportBundle, CONFIG_BUNDLE_SCHEMA_VERSION, ImportMode, ImportResult,
    export_barwise_bundle_json, import_barwise_bundle_json,
};
pub use error::BarwiseError;
pub use geometry::{
    ClassifiedPopoverWindow, DisplayMenuBarGeometry, DragInsertionSlot, EmptySpaceHitResult,
    MAIN_MENU_BAR_LAYER, MIN_POPOVER_ALPHA, MIN_POPOVER_DIMENSION_PT, MenuBarSlotFrame, Point,
    Rect, Size, WindowSnapshot, classify_menu_bar_point, compute_barwise_bar_frame,
    compute_drag_insertion_slot, detect_open_popover_windows,
    is_display_fullscreen_or_menu_hidden, is_utility_overlay_window,
};
pub use health::{CoreHealth, core_health, core_version, echo_checked};
pub use journal::{
    CRASH_LOOP_THRESHOLD, CRASH_LOOP_WINDOW_MS, JOURNAL_SCHEMA_VERSION, JournalEntry,
    JournalSnapshot, JournalStatus, LaunchRecoveryInspection, RestorePlan,
    SystemControlBaseline, SystemControlRestoreAction, journal_complete_crash_recovery,
    journal_inspect_on_launch, journal_mark_cleanly_closed, journal_record_before_mutate,
    journal_restore_plan, journal_snapshot,
};
pub use layout::{
    AutoHideStrategy, BarwiseBarConfig, BarwiseBarPosition, DEFAULT_MOVE_BUDGET,
    DEFAULT_SEPARATOR_OPACITY_PERCENT, DEFAULT_SEPARATOR_SIDE_SPACE_PT, DisplayRevealSetting,
    EmptySpaceTriggerConfig, HOTKEY_MOD_COMMAND, HOTKEY_MOD_CONTROL, HOTKEY_MOD_OPTION,
    HOTKEY_MOD_SHIFT, HotkeyAction, HotkeyBinding, LayoutConfig, MAX_SEPARATORS,
    MAX_SEPARATOR_NAME_LEN, MAX_SEPARATOR_OPACITY_PERCENT, MAX_SEPARATOR_SIDE_SPACE_PT,
    MAX_SEPARATOR_WIDTH_PT, MIN_SEPARATOR_OPACITY_PERCENT, MIN_SEPARATOR_SIDE_SPACE_PT,
    MIN_SEPARATOR_WIDTH_PT, MenuBarSeparator, NewAppDefault, RevealMode,
    SEPARATOR_AUTOSAVE_PREFIX, SEPARATOR_BARWISE_BAR_ID_PREFIX, Section, SeparatorLocation,
    SeparatorStyle, SolveOrderResult, SystemControlDescriptor, SystemControlId, TargetRule,
    VisibilityTarget, all_system_controls, default_barwise_bar_config,
    default_empty_space_trigger_config, default_hotkey_bindings, default_layout_config,
    default_separator_side_space_pt, default_separator_width_pt, is_protected_app_id,
    layout_add_separator, layout_clear_display_reveal_mode, layout_remove_separator,
    layout_reset_rules_to_default, layout_set_barwise_bar_order, layout_set_display_reveal_mode,
    layout_set_hotkey, layout_set_section, layout_set_show_while_frontmost,
    layout_update_barwise_bar, layout_update_empty_space_triggers, layout_update_menu_bar_spacing,
    layout_update_separator,
    load_layout_config, min_separator_side_space_pt, save_layout_config, separator_autosave_name,
    separator_barwise_bar_item_id, separator_core_width_pt, separator_display_name,
    separator_short_badge, separator_total_width_pt, solve_midpoint_reorder,
};
pub use plist_store::{
    AppKeyKind, PositionEntry, TrackedAppEntry, TrackedAppPatch, TrackedPatchResult,
    parse_control_center_plist, parse_preferred_positions_dict_blob,
    parse_preferred_positions_plist, parse_tracked_applications_blob, patch_control_center_plist,
    patch_preferred_positions_dict_blob, patch_preferred_positions_plist,
    patch_tracked_applications_blob,
};
pub use search::{SearchMatch, SearchableItem, fuzzy_search_items};
pub use spacing::{
    BarwiseBarSpacingMode, DEFAULT_SYSTEM_SPACING_PT, MAX_MENU_BAR_SPACING_PT,
    MIN_MENU_BAR_SPACING_PT, MenuBarSpacingConfig, MenuBarSpacingPreset,
    ResolvedBarwiseBarSpacing, SMALL_SPACING_PT, SPACING_BASELINE_SCHEMA_VERSION, SpacingBaseline,
    SpacingStatusKind, SpacingStatusSummary, SpacingWritePlan, SystemSpacingSnapshot,
    TIGHT_CLICK_TARGET_WARNING_THRESHOLD_PT, TINY_SPACING_PT, WIDE_SPACING_PT,
    capture_spacing_baseline_if_absent, clear_spacing_baseline, compute_spacing_write_plan,
    default_menu_bar_spacing_config, evaluate_spacing_status, load_spacing_baseline,
    resolve_barwise_bar_spacing, spacing_config_for_preset, spacing_config_with_custom_values,
};
pub use state::{
    EngineEvent, EngineState, FRONTMOST_DWELL_MS, PendingFrontmost, RESYNC_COOLDOWN_MS,
    RevealSource, STALL_CHECK_DELAY_MS, TargetVisibilityDecision, VisibilityReason,
    compute_desired_visibility, default_engine_state, engine_can_resync,
    engine_is_presentation_active, engine_next_deadline_ms, reduce_engine_state,
};
pub use theme::{
    APPEARANCE_CONFIG_SCHEMA_VERSION, AppearanceConfig, BarwiseBarStyle, BarwiseBarThemeMode,
    ContrastEvaluation, ContrastRating, CustomBarwiseBarTheme, MAX_BAR_ICON_OPACITY,
    MAX_FOREGROUND_CONTRAST, MIN_BAR_ICON_OPACITY, MIN_FOREGROUND_CONTRAST, MenuBarFill,
    MenuBarShape, MenuBarStyle, MenuBarTheme, OverlayPillLayout, PRESET_CLEAR_GLASS_ID,
    PRESET_FROSTED_ID, PRESET_MINIMAL_HAIRLINE_ID, PRESET_NOTCH_STEALTH_BLACK_ID,
    PRESET_SOFT_GRADIENT_ID, PRESET_SPLIT_PILLS_ID, ResolvedBarwiseBarStyle, RgbaColor,
    SPLIT_PILL_MIN_CENTER_GAP_PT, SPLIT_PILL_MIN_WIDTH_PT, appearance_delete_custom_theme,
    appearance_reset_to_default, appearance_save_custom_theme, appearance_select_theme,
    appearance_set_styling_enabled, appearance_update_active_style,
    appearance_update_barwise_bar_theme, builtin_menu_bar_presets, compute_menu_bar_overlay_layout,
    contrast_ratio, default_appearance_config, evaluate_barwise_bar_contrast,
    evaluate_menu_bar_contrast, foreground_veil_opacity, load_appearance_config,
    relative_luminance, resolve_active_barwise_bar_style, resolve_active_menu_bar_style,
    save_appearance_config,
};
