#![deny(unsafe_code)]

//! Barwise Rust core.
//!
//! Platform-independent domain logic exposed to Swift via UniFFI.
//! Phase 0 exposes only a minimal health/echo API so the Swift FFI
//! pipeline (staticlib + generated bindings) can be verified end to end
//! before any layout, journal, or theme logic is added.

uniffi::setup_scaffolding!();

pub mod error;
pub mod health;
pub mod journal;
pub mod layout;
pub mod plist_store;
pub mod state;

pub use error::BarwiseError;
pub use health::{CoreHealth, core_health, core_version, echo_checked};
pub use journal::{
    CRASH_LOOP_THRESHOLD, CRASH_LOOP_WINDOW_MS, JOURNAL_SCHEMA_VERSION, JournalEntry,
    JournalSnapshot, JournalStatus, LaunchRecoveryInspection, RestorePlan,
    SystemControlBaseline, SystemControlRestoreAction, journal_complete_crash_recovery,
    journal_inspect_on_launch, journal_mark_cleanly_closed, journal_record_before_mutate,
    journal_restore_plan, journal_snapshot,
};
pub use layout::{
    DEFAULT_MOVE_BUDGET, DisplayRevealSetting, LayoutConfig, NewAppDefault, RevealMode, Section,
    SolveOrderResult, SystemControlDescriptor, SystemControlId, TargetRule, VisibilityTarget,
    all_system_controls, default_layout_config, is_protected_app_id, layout_set_display_reveal_mode,
    layout_set_section, layout_set_show_while_frontmost, load_layout_config, save_layout_config,
    solve_midpoint_reorder,
};
pub use plist_store::{
    AppKeyKind, PositionEntry, TrackedAppEntry, TrackedAppPatch, TrackedPatchResult,
    parse_control_center_plist, parse_preferred_positions_dict_blob,
    parse_preferred_positions_plist, parse_tracked_applications_blob, patch_control_center_plist,
    patch_preferred_positions_dict_blob, patch_preferred_positions_plist,
    patch_tracked_applications_blob,
};
pub use state::{
    EngineEvent, EngineState, FRONTMOST_DWELL_MS, PendingFrontmost, RESYNC_COOLDOWN_MS,
    RevealSource, STALL_CHECK_DELAY_MS, TargetVisibilityDecision, VisibilityReason,
    compute_desired_visibility, default_engine_state, engine_can_resync,
    engine_is_presentation_active, engine_next_deadline_ms, reduce_engine_state,
};
