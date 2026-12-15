#![forbid(unsafe_code)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

//! Schema-versioned `.barwise.json` Export / Import (`D5` / `ADR-011`).
//!
//! Combines `LayoutConfig` (Phase 1/2) and `AppearanceConfig` (Phase 3) into one
//! validated, human-readable JSON bundle supporting both `FullConfig` and `ThemesOnly`
//! import while safely preserving rules for currently uninstalled bundle IDs.

use serde::{Deserialize, Serialize};

use crate::error::BarwiseError;
use crate::health::core_version;
use crate::layout::LayoutConfig;
use crate::theme::{AppearanceConfig, PRESET_CLEAR_GLASS_ID, builtin_menu_bar_presets};

/// Current schema version for `.barwise.json` export/import bundles.
pub const CONFIG_BUNDLE_SCHEMA_VERSION: u32 = 1;

/// User-selected import granularity for `.barwise.json` (`D5`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
pub enum ImportMode {
    /// Imports both menu bar layout/triggers/hotkeys and appearance/themes.
    FullConfig,
    /// Imports only appearance settings and custom themes, leaving layout rules untouched.
    ThemesOnly,
}

/// Top-level schema-versioned `.barwise.json` interchange document (`D5`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct BarwiseExportBundle {
    pub schema_version: u32,
    pub exported_at_unix_ms: u64,
    pub app_version: String,
    pub layout: LayoutConfig,
    pub appearance: AppearanceConfig,
}

/// Validated preview metadata returned by [`preview_barwise_bundle_json`] before importing.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct BundleImportPreview {
    pub schema_version: u32,
    pub app_version: String,
    pub exported_at_unix_ms: u64,
    pub rule_count: u32,
    pub separator_count: u32,
    pub custom_theme_count: u32,
    pub styling_enabled: bool,
    pub active_theme_name: String,
    pub spacing_summary: String,
    pub will_change_system_spacing: bool,
}

/// Validated result returned by [`import_barwise_bundle_json`].
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct ImportResult {
    pub layout: LayoutConfig,
    pub appearance: AppearanceConfig,
    pub imported_mode: ImportMode,
    pub imported_custom_theme_count: u32,
    pub preserved_rule_count: u32,
    pub summary: String,
}

/// Serializes `layout` and `appearance` into a schema-versioned `.barwise.json` string.
#[uniffi::export]
pub fn export_barwise_bundle_json(
    layout: LayoutConfig,
    mut appearance: AppearanceConfig,
    exported_at_unix_ms: u64,
) -> Result<String, BarwiseError> {
    layout.validate()?;
    appearance.validate()?;
    appearance.sort_canonical();

    let bundle = BarwiseExportBundle {
        schema_version: CONFIG_BUNDLE_SCHEMA_VERSION,
        exported_at_unix_ms,
        app_version: core_version(),
        layout,
        appearance,
    };

    serde_json::to_string_pretty(&bundle).map_err(|err| BarwiseError::StatePersistence {
        message: format!("failed to serialize .barwise.json bundle: {err}"),
    })
}

fn parse_and_validate_bundle(json_payload: &str) -> Result<BarwiseExportBundle, BarwiseError> {
    if json_payload.trim().is_empty() {
        return Err(BarwiseError::ConfigImport {
            message: "configuration file is empty; select a valid .barwise.json export".to_string(),
        });
    }

    // First inspect top-level schema_version so future/unknown versions produce an exact error
    // even if new fields were added or renamed in a newer schema.
    let raw_value: serde_json::Value =
        serde_json::from_str(json_payload).map_err(|err| BarwiseError::ConfigImport {
            message: format!("invalid JSON syntax in .barwise.json file: {err}"),
        })?;

    let schema_ver = raw_value
        .get("schema_version")
        .and_then(|v| v.as_u64())
        .ok_or_else(|| BarwiseError::ConfigImport {
            message: "missing or non-integer 'schema_version' field in .barwise.json file"
                .to_string(),
        })?;

    if schema_ver == 0 || schema_ver != u64::from(CONFIG_BUNDLE_SCHEMA_VERSION) {
        let found = u32::try_from(schema_ver).unwrap_or(u32::MAX);
        return Err(BarwiseError::SchemaVersionUnsupported {
            found,
            supported: CONFIG_BUNDLE_SCHEMA_VERSION,
            message: format!(
                "this .barwise.json file uses schema v{found}, but this Barwise build supports schema v{CONFIG_BUNDLE_SCHEMA_VERSION}"
            ),
        });
    }

    let mut bundle: BarwiseExportBundle =
        serde_json::from_value(raw_value).map_err(|err| BarwiseError::ConfigImport {
            message: format!("failed to decode .barwise.json bundle fields: {err}"),
        })?;

    bundle.layout.normalize_separators();
    bundle.layout.normalize_protected_system_rules();
    bundle.layout.validate()?;
    bundle.appearance.validate()?;
    Ok(bundle)
}

fn spacing_preview_summary(cfg: &crate::spacing::MenuBarSpacingConfig) -> String {
    match cfg.preset {
        crate::spacing::MenuBarSpacingPreset::Tiny => "Tiny (4 pt)".to_string(),
        crate::spacing::MenuBarSpacingPreset::Small => "Small (8 pt)".to_string(),
        crate::spacing::MenuBarSpacingPreset::Normal => "Normal (macOS Default)".to_string(),
        crate::spacing::MenuBarSpacingPreset::Wide => "Wide (24 pt)".to_string(),
        crate::spacing::MenuBarSpacingPreset::Custom => {
            if cfg.link_selection_padding || cfg.custom_spacing_pt == cfg.custom_selection_padding_pt
            {
                format!("Custom ({} pt)", cfg.custom_spacing_pt)
            } else {
                format!(
                    "Custom ({} pt / {} pt)",
                    cfg.custom_spacing_pt, cfg.custom_selection_padding_pt
                )
            }
        }
    }
}

/// Parses and validates a `.barwise.json` file without mutating state so the UI can show
/// an exact confirmation preview before importing.
#[uniffi::export]
pub fn preview_barwise_bundle_json(
    json_payload: String,
    current_layout: LayoutConfig,
) -> Result<BundleImportPreview, BarwiseError> {
    let bundle = parse_and_validate_bundle(&json_payload)?;
    let active_theme_name = if !bundle.appearance.menu_bar_styling_enabled {
        "Off (Native macOS)".to_string()
    } else {
        let resolved = bundle.appearance.resolve_active_theme();
        if bundle.appearance.active_style_override.is_some() {
            format!("{} (Modified)", resolved.name)
        } else {
            resolved.name
        }
    };

    let will_change_system_spacing = bundle.layout.menu_bar_spacing != current_layout.menu_bar_spacing;

    Ok(BundleImportPreview {
        schema_version: bundle.schema_version,
        app_version: bundle.app_version,
        exported_at_unix_ms: bundle.exported_at_unix_ms,
        rule_count: u32::try_from(bundle.layout.rules.len()).unwrap_or(u32::MAX),
        separator_count: u32::try_from(bundle.layout.separators.len()).unwrap_or(u32::MAX),
        custom_theme_count: u32::try_from(bundle.appearance.custom_themes.len()).unwrap_or(u32::MAX),
        styling_enabled: bundle.appearance.menu_bar_styling_enabled,
        active_theme_name,
        spacing_summary: spacing_preview_summary(&bundle.layout.menu_bar_spacing),
        will_change_system_spacing,
    })
}

/// Validates and imports a `.barwise.json` string into the active layout & appearance configs.
///
/// - Rejects corrupt JSON, missing fields, invalid theme/layout bounds, and unsupported schema versions.
/// - `ImportMode::FullConfig` replaces `layout` (gracefully preserving uninstalled app rules) and
///   adopts imported `appearance` while merging local custom themes whose IDs do not collide.
/// - `ImportMode::ThemesOnly` leaves `current_layout` 100% untouched and imports appearance/custom themes.
#[uniffi::export]
pub fn import_barwise_bundle_json(
    json_payload: String,
    current_layout: LayoutConfig,
    current_appearance: AppearanceConfig,
    mode: ImportMode,
) -> Result<ImportResult, BarwiseError> {
    let bundle = parse_and_validate_bundle(&json_payload)?;

    // Merge custom themes: preserve existing local custom themes whose IDs aren't overwritten,
    // and adopt/overwrite imported custom themes by ID.
    let mut merged_custom_themes = current_appearance.custom_themes.clone();
    let imported_custom_count = bundle.appearance.custom_themes.len();
    for imported_theme in &bundle.appearance.custom_themes {
        if let Some(existing) = merged_custom_themes
            .iter_mut()
            .find(|t| t.id == imported_theme.id)
        {
            *existing = imported_theme.clone();
        } else {
            merged_custom_themes.push(imported_theme.clone());
        }
    }

    let mut next_appearance = bundle.appearance;
    next_appearance.custom_themes = merged_custom_themes;
    next_appearance.sort_canonical();

    // Ensure active_theme_id resolves cleanly (fallback to Clear Glass if referencing an absent ID).
    let active_valid = builtin_menu_bar_presets()
        .iter()
        .any(|p| p.id == next_appearance.active_theme_id)
        || next_appearance
            .custom_themes
            .iter()
            .any(|t| t.id == next_appearance.active_theme_id);
    if !active_valid {
        next_appearance.active_theme_id = PRESET_CLEAR_GLASS_ID.to_string();
        next_appearance.active_style_override = None;
    }
    next_appearance.validate()?;

    let (next_layout, preserved_rule_count, summary) = match mode {
        ImportMode::FullConfig => {
            let rule_count = u32::try_from(bundle.layout.rules.len()).unwrap_or(u32::MAX);
            (
                bundle.layout,
                rule_count,
                format!(
                    "Imported Full Config ({rule_count} layout rule(s), {imported_custom_count} custom theme(s))."
                ),
            )
        }
        ImportMode::ThemesOnly => {
            let rule_count = u32::try_from(current_layout.rules.len()).unwrap_or(u32::MAX);
            (
                current_layout,
                rule_count,
                format!(
                    "Imported Themes Only ({imported_custom_count} custom theme(s)); preserved all {rule_count} existing layout rule(s)."
                ),
            )
        }
    };

    Ok(ImportResult {
        layout: next_layout,
        appearance: next_appearance,
        imported_mode: mode,
        imported_custom_theme_count: u32::try_from(imported_custom_count).unwrap_or(u32::MAX),
        preserved_rule_count,
        summary,
    })
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;

    use super::*;
    use crate::layout::{Section, VisibilityTarget, default_layout_config, layout_set_section};
    use crate::theme::{
        BarwiseBarThemeMode, MenuBarFill, PRESET_FROSTED_ID, PRESET_SOFT_GRADIENT_ID, RgbaColor,
        appearance_save_custom_theme, appearance_select_theme, appearance_update_active_style,
        default_appearance_config, resolve_active_menu_bar_style,
    };

    #[test]
    fn full_config_and_themes_only_round_trip_preserve_uninstalled_bundle_ids() {
        let mut layout = default_layout_config();
        layout = layout_set_section(
            layout,
            VisibilityTarget::App {
                id: "com.uninstalled.legacyapp".to_string(),
            },
            Section::AlwaysHidden,
        )
        .expect("set section");

        let mut appearance = default_appearance_config();
        appearance = appearance_select_theme(appearance, PRESET_FROSTED_ID.to_string(), true)
            .expect("select frosted");
        let mut tweaked = resolve_active_menu_bar_style(appearance.clone(), true);
        tweaked.fill = MenuBarFill::SolidColor {
            color: RgbaColor::new(0.1, 0.2, 0.3, 0.95),
        };
        appearance =
            appearance_update_active_style(appearance, true, tweaked).expect("update style");
        appearance = appearance_save_custom_theme(
            appearance,
            "custom-ocean".to_string(),
            "Deep Ocean".to_string(),
        )
        .expect("save custom");

        let json = export_barwise_bundle_json(layout.clone(), appearance.clone(), 1_765_000_000_000)
            .expect("export");

        // 1. Full Config import into empty state preserves uninstalled bundle ID rule + custom theme.
        let full = import_barwise_bundle_json(
            json.clone(),
            default_layout_config(),
            default_appearance_config(),
            ImportMode::FullConfig,
        )
        .expect("full import");
        assert_eq!(full.layout, layout);
        assert_eq!(full.appearance, appearance);
        assert_eq!(full.preserved_rule_count, 1);
        assert_eq!(full.imported_custom_theme_count, 1);

        // 2. Themes Only import preserves caller's existing layout & merges local custom themes.
        let local_layout = layout_set_section(
            default_layout_config(),
            VisibilityTarget::App {
                id: "com.local.only".to_string(),
            },
            Section::Hidden,
        )
        .expect("local layout");
        let mut local_appearance = appearance_select_theme(
            default_appearance_config(),
            PRESET_SOFT_GRADIENT_ID.to_string(),
            true,
        )
        .expect("local preset");
        local_appearance = appearance_save_custom_theme(
            local_appearance,
            "custom-local".to_string(),
            "Local Custom".to_string(),
        )
        .expect("local custom");

        let themes_only = import_barwise_bundle_json(
            json,
            local_layout.clone(),
            local_appearance,
            ImportMode::ThemesOnly,
        )
        .expect("themes only import");
        assert_eq!(themes_only.layout, local_layout);
        assert_eq!(themes_only.appearance.active_theme_id, "custom-ocean");
        assert_eq!(themes_only.appearance.custom_themes.len(), 2);
        assert_eq!(
            themes_only.appearance.barwise_bar_theme_mode,
            BarwiseBarThemeMode::MatchMenuBar
        );
    }

    #[test]
    fn full_config_and_themes_only_handle_menu_bar_spacing_correctly() {
        let mut layout = default_layout_config();
        layout.menu_bar_spacing =
            crate::spacing::spacing_config_with_custom_values(6, false, 10).expect("custom");
        layout.barwise_bar.spacing_mode = crate::spacing::BarwiseBarSpacingMode::Independent;
        layout.barwise_bar.independent_spacing =
            crate::spacing::spacing_config_with_custom_values(4, false, 12).expect("bar custom");
        let appearance = default_appearance_config();

        let json =
            export_barwise_bundle_json(layout.clone(), appearance.clone(), 1_765_000_000_123)
                .expect("export");

        let full = import_barwise_bundle_json(
            json.clone(),
            default_layout_config(),
            default_appearance_config(),
            ImportMode::FullConfig,
        )
        .expect("full import");
        assert_eq!(full.layout.menu_bar_spacing, layout.menu_bar_spacing);
        assert_eq!(
            full.layout.barwise_bar.spacing_mode,
            crate::spacing::BarwiseBarSpacingMode::Independent
        );
        assert_eq!(
            full.layout.barwise_bar.independent_spacing,
            layout.barwise_bar.independent_spacing
        );

        let local_layout = default_layout_config();
        let themes_only = import_barwise_bundle_json(
            json,
            local_layout.clone(),
            default_appearance_config(),
            ImportMode::ThemesOnly,
        )
        .expect("themes only import");
        assert_eq!(
            themes_only.layout.menu_bar_spacing,
            local_layout.menu_bar_spacing
        );
    }

    #[test]
    fn rejects_corrupt_json_and_future_schema_versions() {
        let layout = default_layout_config();
        let appearance = default_appearance_config();

        let empty_err = import_barwise_bundle_json(
            "   ".to_string(),
            layout.clone(),
            appearance.clone(),
            ImportMode::FullConfig,
        );
        assert!(matches!(empty_err, Err(BarwiseError::ConfigImport { .. })));

        let corrupt_err = import_barwise_bundle_json(
            "{not valid json".to_string(),
            layout.clone(),
            appearance.clone(),
            ImportMode::FullConfig,
        );
        assert!(matches!(corrupt_err, Err(BarwiseError::ConfigImport { .. })));

        let future_json = r#"{"schema_version": 99, "future_only_field": true}"#;
        let future_err = import_barwise_bundle_json(
            future_json.to_string(),
            layout,
            appearance,
            ImportMode::FullConfig,
        );
        assert!(matches!(
            future_err,
            Err(BarwiseError::SchemaVersionUnsupported {
                found: 99,
                supported: 1,
                ..
            })
        ));
    }

    #[test]
    fn preview_bundle_reports_counts_theme_and_spacing_diff_without_mutating() {
        let mut layout = default_layout_config();
        layout = layout_set_section(
            layout,
            VisibilityTarget::App {
                id: "com.example.demo".to_string(),
            },
            Section::Hidden,
        )
        .expect("set section");
        layout.menu_bar_spacing = crate::spacing::spacing_config_for_preset(
            crate::spacing::MenuBarSpacingPreset::Small,
            layout.menu_bar_spacing,
        )
        .expect("small spacing");

        let appearance = appearance_select_theme(
            default_appearance_config(),
            PRESET_FROSTED_ID.to_string(),
            true,
        )
        .expect("select frosted");

        let json = export_barwise_bundle_json(layout, appearance, 1_765_000_000_555).expect("export");
        let preview =
            preview_barwise_bundle_json(json, default_layout_config()).expect("preview ok");

        assert_eq!(preview.schema_version, CONFIG_BUNDLE_SCHEMA_VERSION);
        assert_eq!(preview.rule_count, 1);
        assert_eq!(preview.separator_count, 0);
        assert_eq!(preview.custom_theme_count, 0);
        assert!(preview.styling_enabled);
        assert_eq!(preview.active_theme_name, "Frosted");
        assert_eq!(preview.spacing_summary, "Small (8 pt)");
        assert!(preview.will_change_system_spacing);
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]

        #[test]
        fn prop_bundle_export_import_round_trips_losslessly(
            styling_enabled in any::<bool>(),
            preset_idx in 0usize..6,
            custom_mode in any::<bool>(),
            hide_menu_bar_icon in any::<bool>(),
            exported_ms in 0u64..10_000_000_000_000u64,
        ) {
            let presets = builtin_menu_bar_presets();
            let mut appearance = default_appearance_config();
            appearance.menu_bar_styling_enabled = styling_enabled;
            appearance.active_theme_id = presets[preset_idx].id.clone();
            appearance.barwise_bar_theme_mode = if custom_mode {
                BarwiseBarThemeMode::Custom
            } else {
                BarwiseBarThemeMode::MatchMenuBar
            };

            let mut layout = default_layout_config();
            layout.hide_menu_bar_icon = hide_menu_bar_icon;
            let json = export_barwise_bundle_json(layout.clone(), appearance.clone(), exported_ms)
                .expect("export");
            let imported = import_barwise_bundle_json(
                json,
                default_layout_config(),
                default_appearance_config(),
                ImportMode::FullConfig,
            )
            .expect("import");

            prop_assert_eq!(imported.layout, layout);
            prop_assert_eq!(imported.appearance, appearance);
        }
    }
}
