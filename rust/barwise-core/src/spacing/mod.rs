#![forbid(unsafe_code)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

//! Horizontal (left/right) top menu bar item spacing configuration, validation,
//! write-plan computation, status evaluation, and atomic first-write-wins baseline
//! persistence.
//!
//! Controls macOS's per-host `NSGlobalDomain` (`kCFPreferencesAnyApplication`,
//! `kCFPreferencesCurrentUser`, `kCFPreferencesCurrentHost`) integer keys:
//! - `NSStatusItemSpacing`
//! - `NSStatusItemSelectionPadding`
//!
//! # Safety & Ownership Invariants
//! - **First-write-wins baseline:** Before Barwise's first mutation, the user's exact
//!   pre-Barwise `currentHost` values (including `None`/unset) are atomically persisted
//!   to `spacing-baseline.json` so Barwise can always restore the original state.
//! - **Not reverted on clean quit:** macOS reads these keys when apps launch (or after
//!   Log Out & Log Back In), so normal quit / Pause intentionally preserves the user's
//!   chosen spacing.

use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::error::BarwiseError;
use crate::layout::atomic_write_file;

/// Schema version for persisted `spacing-baseline.json`.
pub const SPACING_BASELINE_SCHEMA_VERSION: u32 = 1;
/// Reference native macOS spacing value (in points) when keys are unset.
pub const DEFAULT_SYSTEM_SPACING_PT: u32 = 16;
/// Minimum allowed custom horizontal spacing / selection padding (in points).
pub const MIN_MENU_BAR_SPACING_PT: u32 = 0;
/// Maximum allowed custom horizontal spacing / selection padding (in points).
pub const MAX_MENU_BAR_SPACING_PT: u32 = 32;
/// Preset value (in points) for [`MenuBarSpacingPreset::Tiny`].
pub const TINY_SPACING_PT: u32 = 4;
/// Preset value (in points) for [`MenuBarSpacingPreset::Small`].
pub const SMALL_SPACING_PT: u32 = 8;
/// Preset value (in points) for [`MenuBarSpacingPreset::Wide`].
pub const WIDE_SPACING_PT: u32 = 24;
/// Threshold below which menu bar icons may feel tight to click.
pub const TIGHT_CLICK_TARGET_WARNING_THRESHOLD_PT: u32 = 4;

/// Top menu bar horizontal item spacing mode (4 presets + fully customizable `Custom`).
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize, uniffi::Enum,
)]
pub enum MenuBarSpacingPreset {
    /// Ultra-compact left/right item spacing (`4 pt`).
    Tiny,
    /// Compact left/right item spacing (`8 pt`).
    Small,
    /// Native macOS default spacing (deletes both `currentHost` keys; ~`16 pt`).
    Normal,
    /// Relaxed left/right item spacing (`24 pt`).
    Wide,
    /// Fully user-customizable left/right spacing & optional independent selection padding.
    Custom,
}

fn default_custom_spacing_pt() -> u32 {
    DEFAULT_SYSTEM_SPACING_PT
}

fn default_link_selection_padding() -> bool {
    true
}

/// Persisted horizontal menu bar item spacing configuration stored inside `LayoutConfig`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct MenuBarSpacingConfig {
    pub preset: MenuBarSpacingPreset,
    #[serde(default = "default_custom_spacing_pt")]
    pub custom_spacing_pt: u32,
    #[serde(default = "default_link_selection_padding")]
    pub link_selection_padding: bool,
    #[serde(default = "default_custom_spacing_pt")]
    pub custom_selection_padding_pt: u32,
}

impl Default for MenuBarSpacingConfig {
    fn default() -> Self {
        Self {
            preset: MenuBarSpacingPreset::Normal,
            custom_spacing_pt: DEFAULT_SYSTEM_SPACING_PT,
            link_selection_padding: true,
            custom_selection_padding_pt: DEFAULT_SYSTEM_SPACING_PT,
        }
    }
}

impl MenuBarSpacingConfig {
    /// Validates custom horizontal spacing and selection padding bounds (`0..=32 pt`).
    pub fn validate(&self) -> Result<(), BarwiseError> {
        validate_spacing_value("custom_spacing_pt", self.custom_spacing_pt)?;
        validate_spacing_value(
            "custom_selection_padding_pt",
            self.custom_selection_padding_pt,
        )?;
        Ok(())
    }

    /// Computes concrete `CFPreferences` write targets and live preview point values.
    pub fn write_plan(&self) -> Result<SpacingWritePlan, BarwiseError> {
        self.validate()?;
        let (spacing_pt, selection_padding_pt, preview_spacing, preview_padding) = match self.preset {
            MenuBarSpacingPreset::Tiny => (
                Some(i64::from(TINY_SPACING_PT)),
                Some(i64::from(TINY_SPACING_PT)),
                TINY_SPACING_PT,
                TINY_SPACING_PT,
            ),
            MenuBarSpacingPreset::Small => (
                Some(i64::from(SMALL_SPACING_PT)),
                Some(i64::from(SMALL_SPACING_PT)),
                SMALL_SPACING_PT,
                SMALL_SPACING_PT,
            ),
            MenuBarSpacingPreset::Normal => (
                None,
                None,
                DEFAULT_SYSTEM_SPACING_PT,
                DEFAULT_SYSTEM_SPACING_PT,
            ),
            MenuBarSpacingPreset::Wide => (
                Some(i64::from(WIDE_SPACING_PT)),
                Some(i64::from(WIDE_SPACING_PT)),
                WIDE_SPACING_PT,
                WIDE_SPACING_PT,
            ),
            MenuBarSpacingPreset::Custom => {
                let effective_padding = if self.link_selection_padding {
                    self.custom_spacing_pt
                } else {
                    self.custom_selection_padding_pt
                };
                (
                    Some(i64::from(self.custom_spacing_pt)),
                    Some(i64::from(effective_padding)),
                    self.custom_spacing_pt,
                    effective_padding,
                )
            }
        };

        Ok(SpacingWritePlan {
            spacing_pt,
            selection_padding_pt,
            effective_preview_spacing_pt: preview_spacing,
            effective_preview_selection_padding_pt: preview_padding,
        })
    }
}

/// Concrete values to apply to `ByHost/.GlobalPreferences` (`None` deletes the key).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SpacingWritePlan {
    pub spacing_pt: Option<i64>,
    pub selection_padding_pt: Option<i64>,
    pub effective_preview_spacing_pt: u32,
    pub effective_preview_selection_padding_pt: u32,
}

/// Live snapshot of macOS `NSStatusItemSpacing` & `NSStatusItemSelectionPadding` preferences.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct SystemSpacingSnapshot {
    pub current_host_spacing: Option<i64>,
    pub current_host_selection_padding: Option<i64>,
    pub any_host_spacing: Option<i64>,
    pub any_host_selection_padding: Option<i64>,
}

/// Atomic first-write-wins pre-Barwise baseline (`spacing-baseline.json`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct SpacingBaseline {
    pub schema_version: u32,
    pub captured_at_unix_ms: u64,
    pub original_spacing: Option<i64>,
    pub original_selection_padding: Option<i64>,
}

impl SpacingBaseline {
    fn validate(&self) -> Result<(), BarwiseError> {
        if self.schema_version != SPACING_BASELINE_SCHEMA_VERSION {
            return Err(BarwiseError::SchemaVersionUnsupported {
                found: self.schema_version,
                supported: SPACING_BASELINE_SCHEMA_VERSION,
                message: format!(
                    "unsupported spacing baseline schema version {} (expected {})",
                    self.schema_version, SPACING_BASELINE_SCHEMA_VERSION
                ),
            });
        }
        Ok(())
    }
}

/// High-level synchronization state between Barwise's configured spacing and live macOS defaults.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SpacingStatusKind {
    /// Native macOS default (`Normal`) is active and both `currentHost` keys are unset.
    SystemDefault,
    /// Live `currentHost` preferences match Barwise's selected spacing.
    Applied,
    /// Live `currentHost` preferences differ from Barwise's saved config (e.g., edited externally).
    OutOfSync,
    /// An external non-`currentHost` (`-globalDomain`) preference was detected alongside Barwise.
    GlobalShadowWarning,
}

/// Human-readable status evaluation produced purely in Rust for Settings UI & Diagnostics.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SpacingStatusSummary {
    pub kind: SpacingStatusKind,
    pub matches_desired: bool,
    pub has_any_host_shadow: bool,
    pub has_saved_baseline: bool,
    pub is_tight_click_target_warning: bool,
    pub headline: String,
    pub detail: String,
}

fn validate_spacing_value(field: &str, value: u32) -> Result<(), BarwiseError> {
    if !(MIN_MENU_BAR_SPACING_PT..=MAX_MENU_BAR_SPACING_PT).contains(&value) {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "Menu bar {field} ({value} pt) must be between {MIN_MENU_BAR_SPACING_PT} and {MAX_MENU_BAR_SPACING_PT} pt"
            ),
        });
    }
    Ok(())
}

fn format_opt_pt(value: Option<i64>) -> String {
    match value {
        Some(v) => format!("{v} pt"),
        None => "macOS Default".to_string(),
    }
}

// MARK: - UniFFI Exported API

/// Returns the default [`MenuBarSpacingConfig`] (`Normal` / native macOS spacing).
#[uniffi::export]
pub fn default_menu_bar_spacing_config() -> MenuBarSpacingConfig {
    MenuBarSpacingConfig::default()
}

/// Switches `current` to `preset`.
///
/// When entering [`MenuBarSpacingPreset::Custom`] from a built-in preset, seeds
/// `custom_spacing_pt` and `custom_selection_padding_pt` from the previous preset's
/// effective preview value so the custom sliders start seamlessly without jumping.
#[uniffi::export]
pub fn spacing_config_for_preset(
    preset: MenuBarSpacingPreset,
    current: MenuBarSpacingConfig,
) -> Result<MenuBarSpacingConfig, BarwiseError> {
    current.validate()?;
    let prev_plan = current.write_plan()?;
    let next = match preset {
        MenuBarSpacingPreset::Custom => {
            if current.preset == MenuBarSpacingPreset::Custom {
                current
            } else {
                MenuBarSpacingConfig {
                    preset: MenuBarSpacingPreset::Custom,
                    custom_spacing_pt: prev_plan.effective_preview_spacing_pt,
                    link_selection_padding: true,
                    custom_selection_padding_pt: prev_plan.effective_preview_selection_padding_pt,
                }
            }
        }
        other => MenuBarSpacingConfig {
            preset: other,
            ..current
        },
    };
    next.validate()?;
    Ok(next)
}

/// Builds a validated [`MenuBarSpacingConfig`] in [`MenuBarSpacingPreset::Custom`] mode.
#[uniffi::export]
pub fn spacing_config_with_custom_values(
    spacing_pt: u32,
    link_selection_padding: bool,
    selection_padding_pt: u32,
) -> Result<MenuBarSpacingConfig, BarwiseError> {
    let resolved_padding = if link_selection_padding {
        spacing_pt
    } else {
        selection_padding_pt
    };
    let cfg = MenuBarSpacingConfig {
        preset: MenuBarSpacingPreset::Custom,
        custom_spacing_pt: spacing_pt,
        link_selection_padding,
        custom_selection_padding_pt: resolved_padding,
    };
    cfg.validate()?;
    Ok(cfg)
}

/// Computes the exact [`SpacingWritePlan`] for `config`.
#[uniffi::export]
pub fn compute_spacing_write_plan(
    config: MenuBarSpacingConfig,
) -> Result<SpacingWritePlan, BarwiseError> {
    config.write_plan()
}

/// Evaluates live macOS spacing state against Barwise's configured spacing and baseline.
#[uniffi::export]
pub fn evaluate_spacing_status(
    config: MenuBarSpacingConfig,
    system: SystemSpacingSnapshot,
    baseline: Option<SpacingBaseline>,
) -> Result<SpacingStatusSummary, BarwiseError> {
    let plan = config.write_plan()?;
    let matches_desired = system.current_host_spacing == plan.spacing_pt
        && system.current_host_selection_padding == plan.selection_padding_pt;
    let has_any_host_shadow =
        system.any_host_spacing.is_some() || system.any_host_selection_padding.is_some();
    let has_saved_baseline = baseline.is_some();
    let is_tight_click_target_warning =
        plan.effective_preview_spacing_pt < TIGHT_CLICK_TARGET_WARNING_THRESHOLD_PT;

    let (kind, headline, detail) = if has_any_host_shadow {
        (
            SpacingStatusKind::GlobalShadowWarning,
            "Global (all-host) spacing override detected".to_string(),
            format!(
                "An external non-currentHost NSGlobalDomain setting exists (spacing: {}, padding: {}). Barwise only writes per-Mac currentHost defaults and leaves global entries untouched.",
                format_opt_pt(system.any_host_spacing),
                format_opt_pt(system.any_host_selection_padding),
            ),
        )
    } else if !matches_desired {
        (
            SpacingStatusKind::OutOfSync,
            "System spacing differs from Barwise setting".to_string(),
            format!(
                "macOS currently holds spacing={} / padding={} while Barwise is set to spacing={} / padding={}. Select a preset or click Apply to sync.",
                format_opt_pt(system.current_host_spacing),
                format_opt_pt(system.current_host_selection_padding),
                format_opt_pt(plan.spacing_pt),
                format_opt_pt(plan.selection_padding_pt),
            ),
        )
    } else if plan.spacing_pt.is_none() && plan.selection_padding_pt.is_none() {
        (
            SpacingStatusKind::SystemDefault,
            "macOS Default (~16 pt)".to_string(),
            "Both currentHost spacing keys are unset so native macOS menu bar spacing applies."
                .to_string(),
        )
    } else {
        let applied_label = if plan.spacing_pt == plan.selection_padding_pt {
            format!("{} pt", plan.effective_preview_spacing_pt)
        } else {
            format!(
                "{} pt spacing / {} pt highlight padding",
                plan.effective_preview_spacing_pt, plan.effective_preview_selection_padding_pt
            )
        };
        (
            SpacingStatusKind::Applied,
            format!("Saved ({applied_label}) — applies on app relaunch or Log Out"),
            "Third-party menu bar apps adopt updated spacing when they next launch, or all at once after you log out and back in. Apple's built-in icons keep native spacing.".to_string(),
        )
    };

    Ok(SpacingStatusSummary {
        kind,
        matches_desired,
        has_any_host_shadow,
        has_saved_baseline,
        is_tight_click_target_warning,
        headline,
        detail,
    })
}

/// Formats the saved pre-Barwise baseline for clear restore button labels (e.g., `"12 pt"` or `"macOS Default"`).
#[uniffi::export]
pub fn format_spacing_baseline_label(baseline: Option<SpacingBaseline>) -> Option<String> {
    let b = baseline?;
    match (b.original_spacing, b.original_selection_padding) {
        (None, None) => Some("macOS Default".to_string()),
        (Some(s), Some(p)) if s == p => Some(format!("{s} pt")),
        (Some(s), None) => Some(format!("{s} pt")),
        (s, p) => Some(format!("{} / {}", format_opt_pt(s), format_opt_pt(p))),
    }
}

/// Loads the persisted first-write-wins pre-Barwise spacing baseline if present.
#[uniffi::export]
pub fn load_spacing_baseline(path: String) -> Result<Option<SpacingBaseline>, BarwiseError> {
    let file_path = Path::new(&path);
    if !file_path.exists() {
        return Ok(None);
    }
    let bytes = fs::read(file_path).map_err(|err| BarwiseError::StatePersistence {
        message: format!(
            "failed to read spacing baseline at '{}': {err}",
            file_path.display()
        ),
    })?;
    if bytes.is_empty() {
        return Err(BarwiseError::StatePersistence {
            message: format!("spacing baseline at '{}' is empty", file_path.display()),
        });
    }
    let baseline: SpacingBaseline =
        serde_json::from_slice(&bytes).map_err(|err| BarwiseError::StatePersistence {
            message: format!(
                "failed to decode spacing baseline JSON at '{}': {err}",
                file_path.display()
            ),
        })?;
    baseline.validate()?;
    Ok(Some(baseline))
}

/// Records the pre-Barwise `currentHost` spacing values BEFORE Barwise's first mutation.
///
/// Enforces **first-write-wins**: if a baseline already exists on disk, returns it verbatim
/// without overwriting so repeated preset changes never clobber the user's true original state.
#[uniffi::export]
pub fn capture_spacing_baseline_if_absent(
    path: String,
    snapshot: SystemSpacingSnapshot,
    now_unix_ms: u64,
) -> Result<SpacingBaseline, BarwiseError> {
    if let Some(existing) = load_spacing_baseline(path.clone())? {
        return Ok(existing);
    }

    let baseline = SpacingBaseline {
        schema_version: SPACING_BASELINE_SCHEMA_VERSION,
        captured_at_unix_ms: now_unix_ms,
        original_spacing: snapshot.current_host_spacing,
        original_selection_padding: snapshot.current_host_selection_padding,
    };
    let payload =
        serde_json::to_vec_pretty(&baseline).map_err(|err| BarwiseError::StatePersistence {
            message: format!("failed to serialize spacing baseline JSON: {err}"),
        })?;
    atomic_write_file(Path::new(&path), &payload)
        .map_err(|msg| BarwiseError::StatePersistence { message: msg })?;
    Ok(baseline)
}

/// Whether the floating Barwise Bar inherits top Menu Bar Item Spacing or uses its own.
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize, uniffi::Enum,
)]
pub enum BarwiseBarSpacingMode {
    /// Mirrors `LayoutConfig.menu_bar_spacing` (`Tiny` / `Small` / `Normal` / `Wide` / `Custom`).
    MatchMenuBar,
    /// Uses `BarwiseBarConfig.independent_spacing` independently of the top menu bar.
    Independent,
}

/// Resolved effective horizontal spacing and hover highlight padding for the floating Barwise Bar.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ResolvedBarwiseBarSpacing {
    pub effective_spacing_pt: u32,
    pub effective_hover_padding_pt: u32,
    pub matches_menu_bar: bool,
    pub active_preset: MenuBarSpacingPreset,
}

/// Resolves the effective floating Barwise Bar horizontal spacing & hover highlight padding.
#[uniffi::export]
pub fn resolve_barwise_bar_spacing(
    menu_bar_spacing: MenuBarSpacingConfig,
    spacing_mode: BarwiseBarSpacingMode,
    independent_spacing: MenuBarSpacingConfig,
) -> ResolvedBarwiseBarSpacing {
    let (source, matches_menu_bar) = match spacing_mode {
        BarwiseBarSpacingMode::MatchMenuBar => (menu_bar_spacing, true),
        BarwiseBarSpacingMode::Independent => (independent_spacing, false),
    };
    let plan = source.write_plan().unwrap_or(SpacingWritePlan {
        spacing_pt: None,
        selection_padding_pt: None,
        effective_preview_spacing_pt: DEFAULT_SYSTEM_SPACING_PT,
        effective_preview_selection_padding_pt: DEFAULT_SYSTEM_SPACING_PT,
    });
    ResolvedBarwiseBarSpacing {
        effective_spacing_pt: plan.effective_preview_spacing_pt,
        effective_hover_padding_pt: plan.effective_preview_selection_padding_pt,
        matches_menu_bar,
        active_preset: source.preset,
    }
}

/// Removes the persisted spacing baseline after the user restores original pre-Barwise spacing.
#[uniffi::export]
pub fn clear_spacing_baseline(path: String) -> Result<(), BarwiseError> {
    let file_path = Path::new(&path);
    if !file_path.exists() {
        return Ok(());
    }
    fs::remove_file(file_path).map_err(|err| BarwiseError::StatePersistence {
        message: format!(
            "failed to remove spacing baseline at '{}': {err}",
            file_path.display()
        ),
    })
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;

    use super::*;

    #[test]
    fn preset_write_plans_match_expected_values() {
        let normal = default_menu_bar_spacing_config();
        let normal_plan = compute_spacing_write_plan(normal.clone()).expect("normal plan");
        assert_eq!(normal_plan.spacing_pt, None);
        assert_eq!(normal_plan.selection_padding_pt, None);
        assert_eq!(normal_plan.effective_preview_spacing_pt, 16);

        let tiny =
            spacing_config_for_preset(MenuBarSpacingPreset::Tiny, normal.clone()).expect("tiny");
        let tiny_plan = compute_spacing_write_plan(tiny).expect("tiny plan");
        assert_eq!(tiny_plan.spacing_pt, Some(4));
        assert_eq!(tiny_plan.selection_padding_pt, Some(4));

        let small =
            spacing_config_for_preset(MenuBarSpacingPreset::Small, normal.clone()).expect("small");
        let small_plan = compute_spacing_write_plan(small.clone()).expect("small plan");
        assert_eq!(small_plan.spacing_pt, Some(8));
        assert_eq!(small_plan.selection_padding_pt, Some(8));

        let wide =
            spacing_config_for_preset(MenuBarSpacingPreset::Wide, normal.clone()).expect("wide");
        let wide_plan = compute_spacing_write_plan(wide).expect("wide plan");
        assert_eq!(wide_plan.spacing_pt, Some(24));
        assert_eq!(wide_plan.selection_padding_pt, Some(24));

        // Entering Custom from Small seeds sliders cleanly to 8 pt.
        let seeded_custom =
            spacing_config_for_preset(MenuBarSpacingPreset::Custom, small).expect("custom");
        assert_eq!(seeded_custom.preset, MenuBarSpacingPreset::Custom);
        assert_eq!(seeded_custom.custom_spacing_pt, 8);
        assert!(seeded_custom.link_selection_padding);
        assert_eq!(seeded_custom.custom_selection_padding_pt, 8);
    }

    #[test]
    fn custom_linked_and_unlinked_values_validate_bounds() {
        let linked = spacing_config_with_custom_values(6, true, 20).expect("linked");
        let linked_plan = compute_spacing_write_plan(linked).expect("linked plan");
        assert_eq!(linked_plan.spacing_pt, Some(6));
        assert_eq!(linked_plan.selection_padding_pt, Some(6));

        let unlinked = spacing_config_with_custom_values(5, false, 11).expect("unlinked");
        let unlinked_plan = compute_spacing_write_plan(unlinked).expect("unlinked plan");
        assert_eq!(unlinked_plan.spacing_pt, Some(5));
        assert_eq!(unlinked_plan.selection_padding_pt, Some(11));

        let out_of_bounds = spacing_config_with_custom_values(33, true, 33);
        assert!(matches!(out_of_bounds, Err(BarwiseError::InvalidInput { .. })));

        let bad_padding = spacing_config_with_custom_values(8, false, 40);
        assert!(matches!(bad_padding, Err(BarwiseError::InvalidInput { .. })));
    }

    #[test]
    fn baseline_first_write_wins_preserves_unset_and_custom_originals() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir
            .path()
            .join("spacing-baseline.json")
            .to_string_lossy()
            .into_owned();

        assert_eq!(load_spacing_baseline(path.clone()).expect("empty"), None);

        // User initially had custom 12 / 10 before Barwise touched anything.
        let initial = SystemSpacingSnapshot {
            current_host_spacing: Some(12),
            current_host_selection_padding: Some(10),
            any_host_spacing: None,
            any_host_selection_padding: None,
        };
        let b1 = capture_spacing_baseline_if_absent(path.clone(), initial, 1_000)
            .expect("capture first");
        assert_eq!(b1.original_spacing, Some(12));
        assert_eq!(b1.original_selection_padding, Some(10));

        // Subsequent mutations MUST NOT overwrite the original baseline.
        let mutated = SystemSpacingSnapshot {
            current_host_spacing: Some(4),
            current_host_selection_padding: Some(4),
            any_host_spacing: None,
            any_host_selection_padding: None,
        };
        let b2 = capture_spacing_baseline_if_absent(path.clone(), mutated, 2_000)
            .expect("capture second");
        assert_eq!(b2, b1);

        clear_spacing_baseline(path.clone()).expect("clear");
        assert_eq!(load_spacing_baseline(path).expect("after clear"), None);

        assert_eq!(format_spacing_baseline_label(None), None);
        assert_eq!(
            format_spacing_baseline_label(Some(b1)),
            Some("12 pt / 10 pt".to_string())
        );
        assert_eq!(
            format_spacing_baseline_label(Some(SpacingBaseline {
                schema_version: SPACING_BASELINE_SCHEMA_VERSION,
                captured_at_unix_ms: 1,
                original_spacing: None,
                original_selection_padding: None,
            })),
            Some("macOS Default".to_string())
        );
    }

    #[test]
    fn status_evaluation_handles_default_applied_out_of_sync_and_shadow_warning() {
        let normal = default_menu_bar_spacing_config();
        let unset_snap = SystemSpacingSnapshot {
            current_host_spacing: None,
            current_host_selection_padding: None,
            any_host_spacing: None,
            any_host_selection_padding: None,
        };
        let s_default =
            evaluate_spacing_status(normal.clone(), unset_snap.clone(), None).expect("default");
        assert_eq!(s_default.kind, SpacingStatusKind::SystemDefault);
        assert!(s_default.matches_desired);
        assert!(!s_default.is_tight_click_target_warning);

        let tight = spacing_config_with_custom_values(2, true, 2).expect("tight");
        let tight_snap = SystemSpacingSnapshot {
            current_host_spacing: Some(2),
            current_host_selection_padding: Some(2),
            any_host_spacing: None,
            any_host_selection_padding: None,
        };
        let s_tight = evaluate_spacing_status(tight, tight_snap, None).expect("tight status");
        assert_eq!(s_tight.kind, SpacingStatusKind::Applied);
        assert!(s_tight.is_tight_click_target_warning);

        let mismatch_snap = SystemSpacingSnapshot {
            current_host_spacing: Some(8),
            current_host_selection_padding: Some(8),
            any_host_spacing: None,
            any_host_selection_padding: None,
        };
        let s_out = evaluate_spacing_status(normal.clone(), mismatch_snap, None).expect("out");
        assert_eq!(s_out.kind, SpacingStatusKind::OutOfSync);
        assert!(!s_out.matches_desired);

        let shadow_snap = SystemSpacingSnapshot {
            current_host_spacing: None,
            current_host_selection_padding: None,
            any_host_spacing: Some(6),
            any_host_selection_padding: Some(6),
        };
        let s_shadow = evaluate_spacing_status(normal, shadow_snap, None).expect("shadow");
        assert_eq!(s_shadow.kind, SpacingStatusKind::GlobalShadowWarning);
        assert!(s_shadow.has_any_host_shadow);
    }

    #[test]
    fn resolve_barwise_bar_spacing_mirrors_menu_bar_or_uses_independent() {
        let menu_small = spacing_config_for_preset(
            MenuBarSpacingPreset::Small,
            default_menu_bar_spacing_config(),
        )
        .expect("small");
        let bar_custom = spacing_config_with_custom_values(5, false, 12).expect("bar custom");

        let matched = resolve_barwise_bar_spacing(
            menu_small.clone(),
            BarwiseBarSpacingMode::MatchMenuBar,
            bar_custom.clone(),
        );
        assert!(matched.matches_menu_bar);
        assert_eq!(matched.effective_spacing_pt, 8);
        assert_eq!(matched.effective_hover_padding_pt, 8);
        assert_eq!(matched.active_preset, MenuBarSpacingPreset::Small);

        let independent = resolve_barwise_bar_spacing(
            menu_small,
            BarwiseBarSpacingMode::Independent,
            bar_custom,
        );
        assert!(!independent.matches_menu_bar);
        assert_eq!(independent.effective_spacing_pt, 5);
        assert_eq!(independent.effective_hover_padding_pt, 12);
        assert_eq!(independent.active_preset, MenuBarSpacingPreset::Custom);
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]

        #[test]
        fn prop_custom_spacing_round_trips_and_respects_link_flag(
            spacing_pt in 0u32..=32u32,
            padding_pt in 0u32..=32u32,
            linked in any::<bool>(),
        ) {
            let cfg = spacing_config_with_custom_values(spacing_pt, linked, padding_pt)
                .expect("valid custom spacing");
            let plan = compute_spacing_write_plan(cfg.clone()).expect("plan");
            prop_assert_eq!(plan.spacing_pt, Some(i64::from(spacing_pt)));
            let expected_pad = if linked { spacing_pt } else { padding_pt };
            prop_assert_eq!(plan.selection_padding_pt, Some(i64::from(expected_pad)));
            prop_assert_eq!(plan.effective_preview_spacing_pt, spacing_pt);
            prop_assert_eq!(plan.effective_preview_selection_padding_pt, expected_pad);
        }
    }
}
