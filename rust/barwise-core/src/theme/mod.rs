#![forbid(unsafe_code)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

//! Menu bar visual customization, 6 curated built-in presets (`C1`–`C6`),
//! Light & Dark styling, WCAG contrast helpers, Split / Paired Pills geometry,
//! independent Barwise Bar theming (`C5`), and atomic `appearance-state.json` persistence.

use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::error::BarwiseError;
use crate::geometry::{DisplayMenuBarGeometry, Rect};
use crate::layout::atomic_write_file;

/// Current schema version for persisted `AppearanceConfig` (`appearance-state.json`).
pub const APPEARANCE_CONFIG_SCHEMA_VERSION: u32 = 1;

/// Built-in preset identifiers (immutable, cannot be overwritten or deleted).
pub const PRESET_CLEAR_GLASS_ID: &str = "builtin-clear-glass";
pub const PRESET_FROSTED_ID: &str = "builtin-frosted";
pub const PRESET_NOTCH_STEALTH_BLACK_ID: &str = "builtin-notch-stealth-black";
pub const PRESET_SPLIT_PILLS_ID: &str = "builtin-split-pills";
pub const PRESET_SOFT_GRADIENT_ID: &str = "builtin-soft-gradient";
pub const PRESET_MINIMAL_HAIRLINE_ID: &str = "builtin-minimal-hairline";

/// Minimum center gap (in points) between left and right Split Pills so they never touch.
pub const SPLIT_PILL_MIN_CENTER_GAP_PT: f64 = 16.0;
/// Minimum width (in points) for each Split Pill.
pub const SPLIT_PILL_MIN_WIDTH_PT: f64 = 72.0;
/// Minimum allowed foreground contrast/brightness (`45%`) so menu bar text can never be blacked out.
pub const MIN_FOREGROUND_CONTRAST: f64 = 0.45;
/// Maximum allowed foreground contrast/brightness (`100%`, native full brightness).
pub const MAX_FOREGROUND_CONTRAST: f64 = 1.0;
/// Minimum allowed icon opacity (`45%`) inside the floating Barwise Bar.
pub const MIN_BAR_ICON_OPACITY: f64 = 0.45;
/// Maximum allowed icon opacity (`100%`, full brightness) inside the floating Barwise Bar.
pub const MAX_BAR_ICON_OPACITY: f64 = 1.0;
/// Horizontal breathing padding (in points) around AX menu/status content in Split Pills.
const SPLIT_PILL_CONTENT_PADDING_PT: f64 = 10.0;
/// Margin (in points) maintained between a Split Pill and a hardware notch.
const SPLIT_PILL_NOTCH_CLEARANCE_PT: f64 = 6.0;

fn default_foreground_contrast() -> f64 {
    MAX_FOREGROUND_CONTRAST
}

fn default_bar_icon_opacity() -> f64 {
    MAX_BAR_ICON_OPACITY
}

/// sRGB color with alpha channel in `[0.0, 1.0]`.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct RgbaColor {
    pub r: f64,
    pub g: f64,
    pub b: f64,
    pub a: f64,
}

impl RgbaColor {
    pub const fn new(r: f64, g: f64, b: f64, a: f64) -> Self {
        Self { r, g, b, a }
    }

    pub fn validate(&self, field: &str) -> Result<(), BarwiseError> {
        for (channel, value) in [
            ("r", self.r),
            ("g", self.g),
            ("b", self.b),
            ("a", self.a),
        ] {
            if !value.is_finite() || !(0.0..=1.0).contains(&value) {
                return Err(BarwiseError::InvalidInput {
                    message: format!(
                        "{field}.{channel} ({value}) must be a finite value between 0.0 and 1.0"
                    ),
                });
            }
        }
        Ok(())
    }

    /// Alpha-composites `self` over an opaque `backdrop`.
    pub fn composite_over(&self, backdrop: RgbaColor) -> RgbaColor {
        let alpha = self.a.clamp(0.0, 1.0);
        let inv = 1.0 - alpha;
        RgbaColor {
            r: (self.r * alpha + backdrop.r * inv).clamp(0.0, 1.0),
            g: (self.g * alpha + backdrop.g * inv).clamp(0.0, 1.0),
            b: (self.b * alpha + backdrop.b * inv).clamp(0.0, 1.0),
            a: 1.0,
        }
    }
}

/// Top menu bar silhouette (`C1`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
pub enum MenuBarShape {
    /// Edge-to-edge bar across the menu bar band.
    FullWidth,
    /// Single inset rounded pill spanning the menu bar band.
    Rounded,
    /// Two paired pills: left (app menus) and right (status items), notch-aware.
    Split,
}

/// Fill material / color style (`C2`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Enum)]
pub enum MenuBarFill {
    /// Native macOS 27 Liquid Glass with configurable opacity and optional color tint wash.
    LiquidGlass {
        opacity: f64,
        tint: Option<RgbaColor>,
        tint_opacity: f64,
    },
    /// Flat solid fill (including Notch Stealth Black `#000000`).
    SolidColor { color: RgbaColor },
    /// Linear gradient across the surface at `angle_degrees` (`0` = left-to-right, `90` = top-to-bottom).
    LinearGradient {
        start_color: RgbaColor,
        end_color: RgbaColor,
        angle_degrees: f64,
    },
}

impl MenuBarFill {
    pub fn validate(&self, field: &str) -> Result<(), BarwiseError> {
        match self {
            Self::LiquidGlass {
                opacity,
                tint,
                tint_opacity,
            } => {
                validate_range(*opacity, 0.0, 1.0, &format!("{field}.opacity"))?;
                validate_range(*tint_opacity, 0.0, 1.0, &format!("{field}.tint_opacity"))?;
                if let Some(color) = tint {
                    color.validate(&format!("{field}.tint"))?;
                }
            }
            Self::SolidColor { color } => {
                color.validate(&format!("{field}.color"))?;
            }
            Self::LinearGradient {
                start_color,
                end_color,
                angle_degrees,
            } => {
                start_color.validate(&format!("{field}.start_color"))?;
                end_color.validate(&format!("{field}.end_color"))?;
                validate_range(*angle_degrees, 0.0, 360.0, &format!("{field}.angle_degrees"))?;
            }
        }
        Ok(())
    }
}

/// Visual appearance for one mode (Light or Dark) of the top macOS menu bar (`C1`–`C4`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct MenuBarStyle {
    pub shape: MenuBarShape,
    pub fill: MenuBarFill,
    pub border_width_pt: f64,
    pub border_color: RgbaColor,
    pub shadow_radius_pt: f64,
    pub shadow_opacity: f64,
    pub corner_radius_pt: f64,
    pub horizontal_inset_pt: f64,
    pub vertical_inset_pt: f64,
    /// Foreground text/icon contrast brightness in `[0.45, 1.0]` (`1.0` = full native brightness,
    /// lower values apply a click-through `layer = 25` softening veil matching the bar fill).
    #[serde(default = "default_foreground_contrast")]
    pub foreground_contrast: f64,
}

impl MenuBarStyle {
    pub fn validate(&self, field: &str) -> Result<(), BarwiseError> {
        self.fill.validate(&format!("{field}.fill"))?;
        validate_range(self.border_width_pt, 0.0, 4.0, &format!("{field}.border_width_pt"))?;
        self.border_color.validate(&format!("{field}.border_color"))?;
        validate_range(
            self.shadow_radius_pt,
            0.0,
            24.0,
            &format!("{field}.shadow_radius_pt"),
        )?;
        validate_range(self.shadow_opacity, 0.0, 1.0, &format!("{field}.shadow_opacity"))?;
        validate_range(
            self.corner_radius_pt,
            0.0,
            24.0,
            &format!("{field}.corner_radius_pt"),
        )?;
        validate_range(
            self.horizontal_inset_pt,
            0.0,
            40.0,
            &format!("{field}.horizontal_inset_pt"),
        )?;
        validate_range(
            self.vertical_inset_pt,
            0.0,
            10.0,
            &format!("{field}.vertical_inset_pt"),
        )?;
        validate_range(
            self.foreground_contrast,
            MIN_FOREGROUND_CONTRAST,
            MAX_FOREGROUND_CONTRAST,
            &format!("{field}.foreground_contrast"),
        )?;
        Ok(())
    }
}

/// Visual appearance for one mode (Light or Dark) of the floating Barwise Bar (`C5`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct BarwiseBarStyle {
    pub fill: MenuBarFill,
    pub border_width_pt: f64,
    pub border_color: RgbaColor,
    pub shadow_radius_pt: f64,
    pub shadow_opacity: f64,
    pub corner_radius_pt: f64,
    /// Foreground text, separator, and template-symbol brightness in `[0.45, 1.0]` (`1.0` = native).
    #[serde(default = "default_foreground_contrast")]
    pub foreground_contrast: f64,
    /// Optional custom foreground text/symbol color (`None` = automatic high-contrast Light/Dark).
    #[serde(default)]
    pub text_color: Option<RgbaColor>,
    /// Icon brightness/opacity multiplier in `[0.45, 1.0]` (`1.0` = full brightness).
    #[serde(default = "default_bar_icon_opacity")]
    pub icon_opacity: f64,
}

impl BarwiseBarStyle {
    pub fn validate(&self, field: &str) -> Result<(), BarwiseError> {
        self.fill.validate(&format!("{field}.fill"))?;
        validate_range(self.border_width_pt, 0.0, 4.0, &format!("{field}.border_width_pt"))?;
        self.border_color.validate(&format!("{field}.border_color"))?;
        validate_range(
            self.shadow_radius_pt,
            0.0,
            32.0,
            &format!("{field}.shadow_radius_pt"),
        )?;
        validate_range(self.shadow_opacity, 0.0, 1.0, &format!("{field}.shadow_opacity"))?;
        validate_range(
            self.corner_radius_pt,
            4.0,
            28.0,
            &format!("{field}.corner_radius_pt"),
        )?;
        validate_range(
            self.foreground_contrast,
            MIN_FOREGROUND_CONTRAST,
            MAX_FOREGROUND_CONTRAST,
            &format!("{field}.foreground_contrast"),
        )?;
        if let Some(text_color) = &self.text_color {
            text_color.validate(&format!("{field}.text_color"))?;
        }
        validate_range(
            self.icon_opacity,
            MIN_BAR_ICON_OPACITY,
            MAX_BAR_ICON_OPACITY,
            &format!("{field}.icon_opacity"),
        )?;
        Ok(())
    }

    /// Derives a floating Barwise Bar surface matching a top menu bar style.
    pub fn from_menu_bar_style(style: &MenuBarStyle) -> Self {
        let corner = if style.corner_radius_pt >= 6.0 {
            style.corner_radius_pt.clamp(6.0, 24.0)
        } else {
            14.0
        };
        let contrast = safe_clamp(
            style.foreground_contrast,
            MIN_FOREGROUND_CONTRAST,
            MAX_FOREGROUND_CONTRAST,
        );
        Self {
            fill: style.fill.clone(),
            border_width_pt: style.border_width_pt.max(0.5),
            border_color: style.border_color,
            shadow_radius_pt: style.shadow_radius_pt.max(8.0),
            shadow_opacity: style.shadow_opacity.max(0.22),
            corner_radius_pt: corner,
            foreground_contrast: contrast,
            text_color: None,
            icon_opacity: contrast,
        }
    }
}

/// Whether the floating Barwise Bar inherits the active menu bar theme or uses its own (`C5`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
pub enum BarwiseBarThemeMode {
    /// Inherits the active menu bar fill/border/shadow (falls back to native Liquid Glass if styling is Off).
    MatchMenuBar,
    /// Uses an independent Light/Dark custom surface style.
    Custom,
}

/// Independent Light & Dark styles for the floating Barwise Bar when in `Custom` mode (`C5`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct CustomBarwiseBarTheme {
    pub light: BarwiseBarStyle,
    pub dark: BarwiseBarStyle,
}

impl Default for CustomBarwiseBarTheme {
    fn default() -> Self {
        Self {
            light: BarwiseBarStyle {
                fill: MenuBarFill::LiquidGlass {
                    opacity: 0.92,
                    tint: Some(RgbaColor::new(1.0, 1.0, 1.0, 1.0)),
                    tint_opacity: 0.16,
                },
                border_width_pt: 0.75,
                border_color: RgbaColor::new(0.0, 0.0, 0.0, 0.14),
                shadow_radius_pt: 12.0,
                shadow_opacity: 0.18,
                corner_radius_pt: 14.0,
                foreground_contrast: MAX_FOREGROUND_CONTRAST,
                text_color: None,
                icon_opacity: MAX_BAR_ICON_OPACITY,
            },
            dark: BarwiseBarStyle {
                fill: MenuBarFill::LiquidGlass {
                    opacity: 0.92,
                    tint: Some(RgbaColor::new(0.12, 0.14, 0.18, 1.0)),
                    tint_opacity: 0.22,
                },
                border_width_pt: 0.75,
                border_color: RgbaColor::new(1.0, 1.0, 1.0, 0.18),
                shadow_radius_pt: 14.0,
                shadow_opacity: 0.34,
                corner_radius_pt: 14.0,
                foreground_contrast: MAX_FOREGROUND_CONTRAST,
                text_color: None,
                icon_opacity: MAX_BAR_ICON_OPACITY,
            },
        }
    }
}

impl CustomBarwiseBarTheme {
    pub fn validate(&self) -> Result<(), BarwiseError> {
        self.light.validate("custom_barwise_bar_theme.light")?;
        self.dark.validate("custom_barwise_bar_theme.dark")?;
        Ok(())
    }
}

/// A named, appearance-only menu bar theme (separate Light & Dark styles, `C4` / `C6`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct MenuBarTheme {
    pub id: String,
    pub name: String,
    pub is_built_in: bool,
    pub light: MenuBarStyle,
    pub dark: MenuBarStyle,
}

impl MenuBarTheme {
    pub fn validate(&self) -> Result<(), BarwiseError> {
        if self.id.trim().is_empty() {
            return Err(BarwiseError::InvalidInput {
                message: "theme id must not be empty".to_string(),
            });
        }
        if self.name.trim().is_empty() {
            return Err(BarwiseError::InvalidInput {
                message: format!("theme '{}' name must not be empty", self.id),
            });
        }
        self.light.validate(&format!("theme.{}.light", self.id))?;
        self.dark.validate(&format!("theme.{}.dark", self.id))?;
        Ok(())
    }

    pub fn style_for_mode(&self, is_dark_mode: bool) -> &MenuBarStyle {
        if is_dark_mode {
            &self.dark
        } else {
            &self.light
        }
    }
}

/// Persisted Phase 3 appearance configuration (`appearance-state.json`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct AppearanceConfig {
    pub schema_version: u32,
    /// Off by default on fresh install until enabled or a preset is selected.
    pub menu_bar_styling_enabled: bool,
    /// Active built-in preset ID or custom theme ID.
    pub active_theme_id: String,
    /// Optional unsaved/live customization over the active preset's Light & Dark styles.
    #[serde(default)]
    pub active_style_override: Option<MenuBarTheme>,
    /// User-saved custom themes (appearance-only, strictly decoupled from layout sections).
    #[serde(default)]
    pub custom_themes: Vec<MenuBarTheme>,
    /// Independent Barwise Bar theme mode (`MatchMenuBar` or `Custom`, `C5`).
    #[serde(default = "default_barwise_bar_theme_mode")]
    pub barwise_bar_theme_mode: BarwiseBarThemeMode,
    /// Custom Light/Dark Barwise Bar style used when `barwise_bar_theme_mode == Custom`.
    #[serde(default)]
    pub custom_barwise_bar_theme: CustomBarwiseBarTheme,
}

fn default_barwise_bar_theme_mode() -> BarwiseBarThemeMode {
    BarwiseBarThemeMode::MatchMenuBar
}

impl Default for AppearanceConfig {
    fn default() -> Self {
        Self {
            schema_version: APPEARANCE_CONFIG_SCHEMA_VERSION,
            menu_bar_styling_enabled: false,
            active_theme_id: PRESET_CLEAR_GLASS_ID.to_string(),
            active_style_override: None,
            custom_themes: Vec::new(),
            barwise_bar_theme_mode: BarwiseBarThemeMode::MatchMenuBar,
            custom_barwise_bar_theme: CustomBarwiseBarTheme::default(),
        }
    }
}

impl AppearanceConfig {
    /// Validates schema version, active theme resolution, custom themes, and color/geometry bounds.
    pub fn validate(&self) -> Result<(), BarwiseError> {
        if self.schema_version != APPEARANCE_CONFIG_SCHEMA_VERSION {
            return Err(BarwiseError::SchemaVersionUnsupported {
                found: self.schema_version,
                supported: APPEARANCE_CONFIG_SCHEMA_VERSION,
                message: format!(
                    "appearance config schema version {} is not supported by this version of Barwise",
                    self.schema_version
                ),
            });
        }
        if self.active_theme_id.trim().is_empty() {
            return Err(BarwiseError::InvalidInput {
                message: "active_theme_id must not be empty".to_string(),
            });
        }

        let builtin_ids: Vec<String> = builtin_menu_bar_presets()
            .into_iter()
            .map(|p| p.id)
            .collect();
        let mut seen_custom = Vec::with_capacity(self.custom_themes.len());

        for custom in &self.custom_themes {
            custom.validate()?;
            if custom.is_built_in || builtin_ids.iter().any(|id| id == &custom.id) {
                return Err(BarwiseError::InvalidInput {
                    message: format!(
                        "custom theme '{}' cannot reuse a built-in preset identifier or built-in flag",
                        custom.id
                    ),
                });
            }
            if seen_custom.iter().any(|id| id == &custom.id) {
                return Err(BarwiseError::InvalidInput {
                    message: format!("duplicate custom theme id '{}'", custom.id),
                });
            }
            seen_custom.push(custom.id.clone());
        }

        if let Some(override_theme) = &self.active_style_override {
            override_theme.validate()?;
        }

        self.custom_barwise_bar_theme.validate()?;
        Ok(())
    }

    /// Resolves the active `MenuBarTheme` (override > matching built-in/custom > Clear Glass fallback).
    pub fn resolve_active_theme(&self) -> MenuBarTheme {
        if let Some(override_theme) = &self.active_style_override {
            return override_theme.clone();
        }
        if let Some(builtin) = builtin_menu_bar_presets()
            .into_iter()
            .find(|p| p.id == self.active_theme_id)
        {
            return builtin;
        }
        if let Some(custom) = self
            .custom_themes
            .iter()
            .find(|t| t.id == self.active_theme_id)
        {
            return custom.clone();
        }
        preset_clear_glass()
    }

    pub fn sort_canonical(&mut self) {
        self.custom_themes
            .sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()).then_with(|| a.id.cmp(&b.id)));
    }
}

/// WCAG contrast classification for menu bar foreground readability.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
pub enum ContrastRating {
    /// Contrast ratio >= 7.0:1 (crisp readability).
    Aaa,
    /// Contrast ratio >= 4.5:1 (good readability).
    Aa,
    /// Contrast ratio < 4.5:1 (icons or menu labels may lose contrast against bright/busy fills).
    LowContrast,
}

/// Result of evaluating WCAG readability of a `MenuBarStyle` in Light or Dark mode.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct ContrastEvaluation {
    pub contrast_ratio: f64,
    pub rating: ContrastRating,
    pub effective_background: RgbaColor,
    pub assumed_foreground: RgbaColor,
    pub advisory: String,
}

/// Computed per-display overlay pill rectangles in top-left display coordinates.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct OverlayPillLayout {
    /// One rect for `FullWidth` / `Rounded`, or two rects `[left_pill, right_pill]` for `Split`.
    pub rects: Vec<Rect>,
    /// Effective corner radius clamped to half the pill height.
    pub effective_corner_radius: f64,
    /// `false` when full-screen hidden or display geometry is invalid.
    pub is_visible: bool,
    /// `true` when `Split` pills hugged live cached AX content frames rather than geometric fallback.
    pub used_content_bounds: bool,
}

/// Resolved floating Barwise Bar styling (`C5`), indicating whether to fall back to native Liquid Glass.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct ResolvedBarwiseBarStyle {
    /// When `true`, render stock native macOS Liquid Glass (Match Menu Bar while menu bar styling is Off).
    pub use_native_liquid_glass: bool,
    pub style: BarwiseBarStyle,
    /// Effective foreground RGBA (already incorporating custom `text_color` or surface-aware auto
    /// light/dark foreground multiplied by `foreground_contrast`).
    pub resolved_foreground_color: RgbaColor,
}

// MARK: - 6 Curated Built-In Presets (C6)

/// Returns all 6 curated built-in menu bar presets in deterministic gallery order (`C6`).
#[uniffi::export]
pub fn builtin_menu_bar_presets() -> Vec<MenuBarTheme> {
    vec![
        preset_clear_glass(),
        preset_frosted(),
        preset_notch_stealth_black(),
        preset_split_pills(),
        preset_soft_gradient(),
        preset_minimal_hairline(),
    ]
}

fn preset_clear_glass() -> MenuBarTheme {
    MenuBarTheme {
        id: PRESET_CLEAR_GLASS_ID.to_string(),
        name: "Clear Glass".to_string(),
        is_built_in: true,
        light: MenuBarStyle {
            shape: MenuBarShape::Rounded,
            fill: MenuBarFill::LiquidGlass {
                opacity: 0.78,
                tint: Some(RgbaColor::new(1.0, 1.0, 1.0, 1.0)),
                tint_opacity: 0.14,
            },
            border_width_pt: 0.75,
            border_color: RgbaColor::new(0.0, 0.0, 0.0, 0.12),
            shadow_radius_pt: 4.0,
            shadow_opacity: 0.08,
            corner_radius_pt: 10.0,
            horizontal_inset_pt: 6.0,
            vertical_inset_pt: 2.0,
            foreground_contrast: MAX_FOREGROUND_CONTRAST,
        },
        dark: MenuBarStyle {
            shape: MenuBarShape::Rounded,
            fill: MenuBarFill::LiquidGlass {
                opacity: 0.80,
                tint: Some(RgbaColor::new(0.10, 0.12, 0.16, 1.0)),
                tint_opacity: 0.18,
            },
            border_width_pt: 0.75,
            border_color: RgbaColor::new(1.0, 1.0, 1.0, 0.16),
            shadow_radius_pt: 5.0,
            shadow_opacity: 0.22,
            corner_radius_pt: 10.0,
            horizontal_inset_pt: 6.0,
            vertical_inset_pt: 2.0,
            foreground_contrast: MAX_FOREGROUND_CONTRAST,
        },
    }
}

fn preset_frosted() -> MenuBarTheme {
    MenuBarTheme {
        id: PRESET_FROSTED_ID.to_string(),
        name: "Frosted".to_string(),
        is_built_in: true,
        light: MenuBarStyle {
            shape: MenuBarShape::FullWidth,
            fill: MenuBarFill::LiquidGlass {
                opacity: 0.96,
                tint: Some(RgbaColor::new(0.95, 0.96, 0.98, 1.0)),
                tint_opacity: 0.42,
            },
            border_width_pt: 0.75,
            border_color: RgbaColor::new(0.0, 0.0, 0.0, 0.10),
            shadow_radius_pt: 2.0,
            shadow_opacity: 0.06,
            corner_radius_pt: 0.0,
            horizontal_inset_pt: 0.0,
            vertical_inset_pt: 0.0,
            foreground_contrast: MAX_FOREGROUND_CONTRAST,
        },
        dark: MenuBarStyle {
            shape: MenuBarShape::FullWidth,
            fill: MenuBarFill::LiquidGlass {
                opacity: 0.96,
                tint: Some(RgbaColor::new(0.11, 0.12, 0.15, 1.0)),
                tint_opacity: 0.48,
            },
            border_width_pt: 0.75,
            border_color: RgbaColor::new(1.0, 1.0, 1.0, 0.14),
            shadow_radius_pt: 3.0,
            shadow_opacity: 0.18,
            corner_radius_pt: 0.0,
            horizontal_inset_pt: 0.0,
            vertical_inset_pt: 0.0,
            foreground_contrast: MAX_FOREGROUND_CONTRAST,
        },
    }
}

fn preset_notch_stealth_black() -> MenuBarTheme {
    let stealth = MenuBarStyle {
        shape: MenuBarShape::FullWidth,
        fill: MenuBarFill::SolidColor {
            color: RgbaColor::new(0.0, 0.0, 0.0, 1.0),
        },
        border_width_pt: 0.5,
        border_color: RgbaColor::new(1.0, 1.0, 1.0, 0.08),
        shadow_radius_pt: 0.0,
        shadow_opacity: 0.0,
        corner_radius_pt: 0.0,
        horizontal_inset_pt: 0.0,
        vertical_inset_pt: 0.0,
        foreground_contrast: MAX_FOREGROUND_CONTRAST,
    };
    MenuBarTheme {
        id: PRESET_NOTCH_STEALTH_BLACK_ID.to_string(),
        name: "Notch Stealth Black".to_string(),
        is_built_in: true,
        light: stealth.clone(),
        dark: stealth,
    }
}

fn preset_split_pills() -> MenuBarTheme {
    MenuBarTheme {
        id: PRESET_SPLIT_PILLS_ID.to_string(),
        name: "Split Pills".to_string(),
        is_built_in: true,
        light: MenuBarStyle {
            shape: MenuBarShape::Split,
            fill: MenuBarFill::LiquidGlass {
                opacity: 0.88,
                tint: Some(RgbaColor::new(0.98, 0.99, 1.0, 1.0)),
                tint_opacity: 0.24,
            },
            border_width_pt: 0.75,
            border_color: RgbaColor::new(0.0, 0.0, 0.0, 0.14),
            shadow_radius_pt: 5.0,
            shadow_opacity: 0.12,
            corner_radius_pt: 11.0,
            horizontal_inset_pt: 6.0,
            vertical_inset_pt: 2.0,
            foreground_contrast: MAX_FOREGROUND_CONTRAST,
        },
        dark: MenuBarStyle {
            shape: MenuBarShape::Split,
            fill: MenuBarFill::LiquidGlass {
                opacity: 0.90,
                tint: Some(RgbaColor::new(0.08, 0.10, 0.14, 1.0)),
                tint_opacity: 0.30,
            },
            border_width_pt: 0.75,
            border_color: RgbaColor::new(1.0, 1.0, 1.0, 0.18),
            shadow_radius_pt: 6.0,
            shadow_opacity: 0.28,
            corner_radius_pt: 11.0,
            horizontal_inset_pt: 6.0,
            vertical_inset_pt: 2.0,
            foreground_contrast: MAX_FOREGROUND_CONTRAST,
        },
    }
}

fn preset_soft_gradient() -> MenuBarTheme {
    MenuBarTheme {
        id: PRESET_SOFT_GRADIENT_ID.to_string(),
        name: "Soft Gradient".to_string(),
        is_built_in: true,
        light: MenuBarStyle {
            shape: MenuBarShape::Rounded,
            fill: MenuBarFill::LinearGradient {
                start_color: RgbaColor::new(0.90, 0.94, 0.99, 0.86),
                end_color: RgbaColor::new(0.96, 0.91, 0.98, 0.86),
                angle_degrees: 0.0,
            },
            border_width_pt: 0.75,
            border_color: RgbaColor::new(0.15, 0.20, 0.35, 0.14),
            shadow_radius_pt: 4.0,
            shadow_opacity: 0.10,
            corner_radius_pt: 10.0,
            horizontal_inset_pt: 6.0,
            vertical_inset_pt: 2.0,
            foreground_contrast: MAX_FOREGROUND_CONTRAST,
        },
        dark: MenuBarStyle {
            shape: MenuBarShape::Rounded,
            fill: MenuBarFill::LinearGradient {
                start_color: RgbaColor::new(0.09, 0.13, 0.22, 0.90),
                end_color: RgbaColor::new(0.17, 0.11, 0.24, 0.90),
                angle_degrees: 0.0,
            },
            border_width_pt: 0.75,
            border_color: RgbaColor::new(0.85, 0.90, 1.0, 0.16),
            shadow_radius_pt: 5.0,
            shadow_opacity: 0.26,
            corner_radius_pt: 10.0,
            horizontal_inset_pt: 6.0,
            vertical_inset_pt: 2.0,
            foreground_contrast: MAX_FOREGROUND_CONTRAST,
        },
    }
}

fn preset_minimal_hairline() -> MenuBarTheme {
    MenuBarTheme {
        id: PRESET_MINIMAL_HAIRLINE_ID.to_string(),
        name: "Minimal Hairline".to_string(),
        is_built_in: true,
        light: MenuBarStyle {
            shape: MenuBarShape::FullWidth,
            fill: MenuBarFill::LiquidGlass {
                opacity: 0.35,
                tint: None,
                tint_opacity: 0.0,
            },
            border_width_pt: 1.0,
            border_color: RgbaColor::new(0.0, 0.0, 0.0, 0.20),
            shadow_radius_pt: 0.0,
            shadow_opacity: 0.0,
            corner_radius_pt: 0.0,
            horizontal_inset_pt: 0.0,
            vertical_inset_pt: 0.0,
            foreground_contrast: MAX_FOREGROUND_CONTRAST,
        },
        dark: MenuBarStyle {
            shape: MenuBarShape::FullWidth,
            fill: MenuBarFill::LiquidGlass {
                opacity: 0.35,
                tint: None,
                tint_opacity: 0.0,
            },
            border_width_pt: 1.0,
            border_color: RgbaColor::new(1.0, 1.0, 1.0, 0.22),
            shadow_radius_pt: 0.0,
            shadow_opacity: 0.0,
            corner_radius_pt: 0.0,
            horizontal_inset_pt: 0.0,
            vertical_inset_pt: 0.0,
            foreground_contrast: MAX_FOREGROUND_CONTRAST,
        },
    }
}

// MARK: - WCAG Luminance & Contrast Math (3.1)

/// Computes WCAG 2.1 relative luminance in `[0.0, 1.0]` for an sRGB color.
#[uniffi::export]
pub fn relative_luminance(color: RgbaColor) -> f64 {
    fn linearize(channel: f64) -> f64 {
        let c = if channel.is_finite() {
            channel.clamp(0.0, 1.0)
        } else {
            0.0
        };
        if c <= 0.04045 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    }
    0.2126 * linearize(color.r) + 0.7152 * linearize(color.g) + 0.0722 * linearize(color.b)
}

/// Computes WCAG 2.1 contrast ratio in `[1.0, 21.0]` between two opaque colors.
#[uniffi::export]
pub fn contrast_ratio(foreground: RgbaColor, background: RgbaColor) -> f64 {
    let l1 = relative_luminance(foreground);
    let l2 = relative_luminance(background);
    let (lighter, darker) = if l1 >= l2 { (l1, l2) } else { (l2, l1) };
    (lighter + 0.05) / (darker + 0.05)
}

/// Returns the `layer = 25` softening veil opacity in `[0.0, 0.55]` for a given
/// `foreground_contrast` in `[0.45, 1.0]`. Returns `0.0` at native full brightness (`>= 0.999`).
#[uniffi::export]
pub fn foreground_veil_opacity(foreground_contrast: f64) -> f64 {
    let clamped = safe_clamp(
        foreground_contrast,
        MIN_FOREGROUND_CONTRAST,
        MAX_FOREGROUND_CONTRAST,
    );
    if clamped >= 0.999 {
        0.0
    } else {
        (1.0 - clamped).clamp(0.0, 1.0 - MIN_FOREGROUND_CONTRAST)
    }
}

fn effective_fill_background(fill: &MenuBarFill, is_dark_mode: bool) -> RgbaColor {
    // Representative neutral desktop wallpaper baseline for translucent fills.
    let wallpaper_baseline = if is_dark_mode {
        RgbaColor::new(0.14, 0.16, 0.20, 1.0)
    } else {
        RgbaColor::new(0.86, 0.88, 0.92, 1.0)
    };

    match fill {
        MenuBarFill::SolidColor { color } => color.composite_over(wallpaper_baseline),
        MenuBarFill::LinearGradient {
            start_color,
            end_color,
            ..
        } => {
            let start = start_color.composite_over(wallpaper_baseline);
            let end = end_color.composite_over(wallpaper_baseline);
            RgbaColor::new(
                (start.r + end.r) * 0.5,
                (start.g + end.g) * 0.5,
                (start.b + end.b) * 0.5,
                1.0,
            )
        }
        MenuBarFill::LiquidGlass {
            opacity,
            tint,
            tint_opacity,
        } => {
            let glass_base = if is_dark_mode {
                RgbaColor::new(0.12, 0.13, 0.16, (opacity * 0.65).clamp(0.0, 1.0))
            } else {
                RgbaColor::new(0.95, 0.96, 0.98, (opacity * 0.65).clamp(0.0, 1.0))
            };
            let after_glass = glass_base.composite_over(wallpaper_baseline);
            if let Some(tint_color) = tint {
                let wash = RgbaColor::new(
                    tint_color.r,
                    tint_color.g,
                    tint_color.b,
                    (tint_color.a * tint_opacity).clamp(0.0, 1.0),
                );
                wash.composite_over(after_glass)
            } else {
                after_glass
            }
        }
    }
}

fn auto_foreground_for_background(effective_background: RgbaColor, is_dark_mode: bool) -> RgbaColor {
    let bg_lum = relative_luminance(effective_background);
    if is_dark_mode || bg_lum < 0.35 {
        RgbaColor::new(1.0, 1.0, 1.0, 1.0)
    } else {
        RgbaColor::new(0.08, 0.08, 0.10, 1.0)
    }
}

fn resolve_barwise_bar_foreground_rgba(style: &BarwiseBarStyle, is_dark_mode: bool) -> RgbaColor {
    let contrast = safe_clamp(
        style.foreground_contrast,
        MIN_FOREGROUND_CONTRAST,
        MAX_FOREGROUND_CONTRAST,
    );
    let base = match style.text_color {
        Some(custom) => custom,
        None => {
            let effective_bg = effective_fill_background(&style.fill, is_dark_mode);
            let bg_lum = relative_luminance(effective_bg);
            // For the floating bar, decide purely from surface luminance so a dark custom/stealth
            // bar in Light Mode gets readable light foreground (and a light bar in Dark Mode gets dark).
            if bg_lum < 0.35 {
                RgbaColor::new(1.0, 1.0, 1.0, 1.0)
            } else {
                RgbaColor::new(0.08, 0.08, 0.10, 1.0)
            }
        }
    };
    RgbaColor::new(base.r, base.g, base.b, (base.a * contrast).clamp(0.0, 1.0))
}

/// Evaluates expected menu bar icon/label readability against `style` in Light or Dark mode,
/// including any active `layer = 25` foreground contrast softening veil.
#[uniffi::export]
pub fn evaluate_menu_bar_contrast(style: MenuBarStyle, is_dark_mode: bool) -> ContrastEvaluation {
    let base_background = effective_fill_background(&style.fill, is_dark_mode);
    // macOS switches menu bar foreground glyphs dynamically based on wallpaper/mode luminance.
    let raw_foreground = auto_foreground_for_background(base_background, is_dark_mode);

    let veil_alpha = foreground_veil_opacity(style.foreground_contrast);
    let (effective_background, assumed_foreground) = if veil_alpha > 0.001 {
        let veil_rgb = match &style.fill {
            MenuBarFill::SolidColor { .. } | MenuBarFill::LinearGradient { .. } => base_background,
            MenuBarFill::LiquidGlass { tint, tint_opacity, .. } => {
                let neutral = if is_dark_mode || relative_luminance(base_background) < 0.35 {
                    RgbaColor::new(0.06, 0.07, 0.09, 1.0)
                } else {
                    RgbaColor::new(0.96, 0.97, 0.98, 1.0)
                };
                if let Some(tint_color) = tint {
                    RgbaColor::new(
                        tint_color.r,
                        tint_color.g,
                        tint_color.b,
                        (tint_color.a * tint_opacity * 0.5).clamp(0.0, 0.5),
                    )
                    .composite_over(neutral)
                } else {
                    neutral
                }
            }
        };
        let veil = RgbaColor::new(veil_rgb.r, veil_rgb.g, veil_rgb.b, veil_alpha);
        let eff_bg = match &style.fill {
            // Solid/gradient fill composited over itself leaves background color unchanged.
            MenuBarFill::SolidColor { .. } | MenuBarFill::LinearGradient { .. } => base_background,
            MenuBarFill::LiquidGlass { .. } => veil.composite_over(base_background),
        };
        let eff_fg = veil.composite_over(raw_foreground);
        (eff_bg, eff_fg)
    } else {
        (base_background, raw_foreground)
    };

    let ratio = contrast_ratio(assumed_foreground, effective_background);
    let contrast_pct = (safe_clamp(
        style.foreground_contrast,
        MIN_FOREGROUND_CONTRAST,
        MAX_FOREGROUND_CONTRAST,
    ) * 100.0)
        .round() as i32;
    let softened = veil_alpha > 0.001;

    let (rating, advisory) = if ratio >= 7.0 {
        (
            ContrastRating::Aaa,
            if softened {
                format!("WCAG AAA ({ratio:.1}:1) — softened foreground ({contrast_pct}%), crisp readability.")
            } else {
                format!("WCAG AAA ({ratio:.1}:1) — crisp menu bar readability.")
            },
        )
    } else if ratio >= 4.5 {
        (
            ContrastRating::Aa,
            if softened {
                format!("WCAG AA ({ratio:.1}:1) — softened foreground ({contrast_pct}%), clear readability.")
            } else {
                format!("WCAG AA ({ratio:.1}:1) — clear menu bar readability.")
            },
        )
    } else {
        (
            ContrastRating::LowContrast,
            if softened {
                format!(
                    "Low contrast ({ratio:.1}:1) — raise Foreground Brightness above {contrast_pct}% or adjust fill."
                )
            } else {
                format!(
                    "Low contrast ({ratio:.1}:1) — consider increasing opacity or choosing a darker/lighter tint."
                )
            },
        )
    };

    ContrastEvaluation {
        contrast_ratio: ratio,
        rating,
        effective_background,
        assumed_foreground,
        advisory,
    }
}

/// Evaluates WCAG readability of the floating Barwise Bar foreground (`text_color` +
/// `foreground_contrast`) against its resolved surface fill.
#[uniffi::export]
pub fn evaluate_barwise_bar_contrast(
    style: BarwiseBarStyle,
    is_dark_mode: bool,
) -> ContrastEvaluation {
    let effective_background = effective_fill_background(&style.fill, is_dark_mode);
    let fg_rgba = resolve_barwise_bar_foreground_rgba(&style, is_dark_mode);
    let perceived_foreground = fg_rgba.composite_over(effective_background);
    let ratio = contrast_ratio(perceived_foreground, effective_background);

    let (rating, advisory) = if ratio >= 7.0 {
        (
            ContrastRating::Aaa,
            format!("WCAG AAA ({ratio:.1}:1) — crisp floating bar readability."),
        )
    } else if ratio >= 4.5 {
        (
            ContrastRating::Aa,
            format!("WCAG AA ({ratio:.1}:1) — clear floating bar readability."),
        )
    } else {
        (
            ContrastRating::LowContrast,
            format!(
                "Low contrast ({ratio:.1}:1) — adjust text color or brightness for clearer labels."
            ),
        )
    };

    ContrastEvaluation {
        contrast_ratio: ratio,
        rating,
        effective_background,
        assumed_foreground: perceived_foreground,
        advisory,
    }
}

// MARK: - Per-Display Overlay & Split-Pill Geometry Solver (3.1 / C1)

/// Computes per-display overlay pill rectangles in top-left display coordinates.
///
/// For `MenuBarShape::Split`, uses cached AX bounds (`left_content_frames` for frontmost
/// app menus, `right_content_frames` for visible status items) filtered to `display`,
/// clamped against any hardware `notch_rect` and a minimum center gap, and falls back
/// cleanly to notch-split or balanced geometric split when AX bounds are unavailable.
#[uniffi::export]
pub fn compute_menu_bar_overlay_layout(
    display: DisplayMenuBarGeometry,
    style: MenuBarStyle,
    left_content_frames: Vec<Rect>,
    right_content_frames: Vec<Rect>,
) -> OverlayPillLayout {
    if display.is_fullscreen_hidden
        || !display.screen_bounds.is_valid()
        || !display.menu_bar_height.is_finite()
        || display.menu_bar_height < 4.0
        || display.screen_bounds.width < 120.0
    {
        return OverlayPillLayout {
            rects: Vec::new(),
            effective_corner_radius: 0.0,
            is_visible: false,
            used_content_bounds: false,
        };
    }

    let screen = display.screen_bounds;
    let bar_h = display.menu_bar_height;

    let (h_inset, v_inset) = match style.shape {
        MenuBarShape::FullWidth => (0.0, 0.0),
        MenuBarShape::Rounded | MenuBarShape::Split => (
            safe_clamp(style.horizontal_inset_pt, 0.0, (screen.width * 0.1).min(40.0)),
            safe_clamp(style.vertical_inset_pt, 0.0, (bar_h * 0.25).min(10.0)),
        ),
    };

    let pill_y = screen.y + v_inset;
    let pill_h = (bar_h - 2.0 * v_inset).max(4.0);
    let corner_radius = match style.shape {
        MenuBarShape::FullWidth => 0.0,
        MenuBarShape::Rounded | MenuBarShape::Split => {
            safe_clamp(style.corner_radius_pt, 0.0, pill_h * 0.5)
        }
    };

    match style.shape {
        MenuBarShape::FullWidth | MenuBarShape::Rounded => {
            let rect = Rect {
                x: screen.x + h_inset,
                y: pill_y,
                width: (screen.width - 2.0 * h_inset).max(1.0),
                height: pill_h,
            };
            OverlayPillLayout {
                rects: vec![rect],
                effective_corner_radius: corner_radius,
                is_visible: true,
                used_content_bounds: false,
            }
        }
        MenuBarShape::Split => compute_split_pills(
            &display,
            h_inset,
            pill_y,
            pill_h,
            corner_radius,
            &left_content_frames,
            &right_content_frames,
        ),
    }
}

fn compute_split_pills(
    display: &DisplayMenuBarGeometry,
    h_inset: f64,
    pill_y: f64,
    pill_h: f64,
    corner_radius: f64,
    left_content_frames: &[Rect],
    right_content_frames: &[Rect],
) -> OverlayPillLayout {
    let screen = display.screen_bounds;
    let band = Rect {
        x: screen.x,
        y: screen.y,
        width: screen.width,
        height: display.menu_bar_height + 4.0,
    };

    let min_x = screen.x + h_inset;
    let max_x = screen.max_x() - h_inset;
    let usable_w = (max_x - min_x).max(2.0);

    // Determine hard inner boundaries around hardware notch (if present on this display).
    let (left_hard_max_x, right_hard_min_x) = match display.notch_rect.filter(|n| n.is_valid()) {
        Some(notch) if notch.x > min_x + SPLIT_PILL_MIN_WIDTH_PT && notch.max_x() < max_x - SPLIT_PILL_MIN_WIDTH_PT => (
            (notch.x - SPLIT_PILL_NOTCH_CLEARANCE_PT).max(min_x + SPLIT_PILL_MIN_WIDTH_PT),
            (notch.max_x() + SPLIT_PILL_NOTCH_CLEARANCE_PT).min(max_x - SPLIT_PILL_MIN_WIDTH_PT),
        ),
        _ => (
            max_x - SPLIT_PILL_MIN_CENTER_GAP_PT - SPLIT_PILL_MIN_WIDTH_PT,
            min_x + SPLIT_PILL_MIN_CENTER_GAP_PT + SPLIT_PILL_MIN_WIDTH_PT,
        ),
    };

    // Filter cached AX frames belonging to this display's menu bar band.
    let left_ax_max = left_content_frames
        .iter()
        .filter(|r| r.is_valid() && r.width > 0.5 && r.intersects(&band))
        .map(Rect::max_x)
        .reduce(f64::max);

    let right_ax_min = right_content_frames
        .iter()
        .filter(|r| r.is_valid() && r.width > 0.5 && r.intersects(&band))
        .map(|r| r.x)
        .reduce(f64::min);

    let used_content_bounds = left_ax_max.is_some() || right_ax_min.is_some();

    // Compute desired left pill right-edge & right pill left-edge.
    let fallback_half_w = ((usable_w - SPLIT_PILL_MIN_CENTER_GAP_PT) * 0.42).max(SPLIT_PILL_MIN_WIDTH_PT);

    let mut left_end = match left_ax_max {
        Some(content_max_x) => {
            (content_max_x + SPLIT_PILL_CONTENT_PADDING_PT)
                .max(min_x + SPLIT_PILL_MIN_WIDTH_PT)
                .min(left_hard_max_x)
        }
        None => {
            if display.notch_rect.is_some() {
                left_hard_max_x
            } else {
                (min_x + fallback_half_w).min(left_hard_max_x)
            }
        }
    };

    let mut right_start = match right_ax_min {
        Some(content_min_x) => {
            (content_min_x - SPLIT_PILL_CONTENT_PADDING_PT)
                .min(max_x - SPLIT_PILL_MIN_WIDTH_PT)
                .max(right_hard_min_x)
        }
        None => {
            if display.notch_rect.is_some() {
                right_hard_min_x
            } else {
                (max_x - fallback_half_w).max(right_hard_min_x)
            }
        }
    };

    // Enforce guaranteed non-overlapping center gap on non-notched / crowded displays.
    if right_start - left_end < SPLIT_PILL_MIN_CENTER_GAP_PT {
        let midpoint = ((left_end + right_start) * 0.5).clamp(
            min_x + SPLIT_PILL_MIN_WIDTH_PT + SPLIT_PILL_MIN_CENTER_GAP_PT * 0.5,
            max_x - SPLIT_PILL_MIN_WIDTH_PT - SPLIT_PILL_MIN_CENTER_GAP_PT * 0.5,
        );
        left_end = (midpoint - SPLIT_PILL_MIN_CENTER_GAP_PT * 0.5)
            .clamp(min_x + 1.0, left_hard_max_x);
        right_start = (midpoint + SPLIT_PILL_MIN_CENTER_GAP_PT * 0.5)
            .clamp(right_hard_min_x, max_x - 1.0);
    }

    let left_rect = Rect {
        x: min_x,
        y: pill_y,
        width: (left_end - min_x).max(1.0),
        height: pill_h,
    };
    let right_rect = Rect {
        x: right_start,
        y: pill_y,
        width: (max_x - right_start).max(1.0),
        height: pill_h,
    };

    OverlayPillLayout {
        rects: vec![left_rect, right_rect],
        effective_corner_radius: corner_radius,
        is_visible: true,
        used_content_bounds,
    }
}

fn safe_clamp(value: f64, min: f64, max: f64) -> f64 {
    if !value.is_finite() {
        return min;
    }
    if max < min {
        return min;
    }
    value.clamp(min, max)
}

fn validate_range(value: f64, min: f64, max: f64, field: &str) -> Result<(), BarwiseError> {
    if !value.is_finite() || value < min || value > max {
        return Err(BarwiseError::InvalidInput {
            message: format!("{field} ({value}) must be between {min} and {max}"),
        });
    }
    Ok(())
}

// MARK: - AppearanceConfig UniFFI Operations & Atomic Persistence

/// Returns the default `AppearanceConfig` (menu bar styling OFF until enabled or preset chosen).
#[uniffi::export]
pub fn default_appearance_config() -> AppearanceConfig {
    AppearanceConfig::default()
}

/// Resolves the active `MenuBarStyle` for the given Light/Dark mode.
#[uniffi::export]
pub fn resolve_active_menu_bar_style(config: AppearanceConfig, is_dark_mode: bool) -> MenuBarStyle {
    let theme = config.resolve_active_theme();
    theme.style_for_mode(is_dark_mode).clone()
}

/// Resolves the floating Barwise Bar style (`C5`: Match Menu Bar vs. Custom Theme).
#[uniffi::export]
pub fn resolve_active_barwise_bar_style(
    config: AppearanceConfig,
    is_dark_mode: bool,
) -> ResolvedBarwiseBarStyle {
    match config.barwise_bar_theme_mode {
        BarwiseBarThemeMode::Custom => {
            let style = if is_dark_mode {
                config.custom_barwise_bar_theme.dark
            } else {
                config.custom_barwise_bar_theme.light
            };
            let resolved_foreground_color = resolve_barwise_bar_foreground_rgba(&style, is_dark_mode);
            ResolvedBarwiseBarStyle {
                use_native_liquid_glass: false,
                style,
                resolved_foreground_color,
            }
        }
        BarwiseBarThemeMode::MatchMenuBar => {
            if !config.menu_bar_styling_enabled {
                let fallback = CustomBarwiseBarTheme::default();
                let style = if is_dark_mode {
                    fallback.dark
                } else {
                    fallback.light
                };
                let resolved_foreground_color =
                    resolve_barwise_bar_foreground_rgba(&style, is_dark_mode);
                ResolvedBarwiseBarStyle {
                    use_native_liquid_glass: true,
                    style,
                    resolved_foreground_color,
                }
            } else {
                let active_bar_style = resolve_active_menu_bar_style(config, is_dark_mode);
                let style = BarwiseBarStyle::from_menu_bar_style(&active_bar_style);
                let resolved_foreground_color =
                    resolve_barwise_bar_foreground_rgba(&style, is_dark_mode);
                ResolvedBarwiseBarStyle {
                    use_native_liquid_glass: false,
                    style,
                    resolved_foreground_color,
                }
            }
        }
    }
}

/// Enables or disables top menu bar visual styling overlays.
#[uniffi::export]
pub fn appearance_set_styling_enabled(
    mut config: AppearanceConfig,
    enabled: bool,
) -> Result<AppearanceConfig, BarwiseError> {
    config.menu_bar_styling_enabled = enabled;
    config.validate()?;
    Ok(config)
}

/// Selects a built-in preset or saved custom theme by ID (and enables menu bar styling).
#[uniffi::export]
pub fn appearance_select_theme(
    mut config: AppearanceConfig,
    theme_id: String,
    enable_styling: bool,
) -> Result<AppearanceConfig, BarwiseError> {
    let trimmed = theme_id.trim();
    let exists = builtin_menu_bar_presets().iter().any(|p| p.id == trimmed)
        || config.custom_themes.iter().any(|t| t.id == trimmed);
    if !exists {
        return Err(BarwiseError::EntryNotFound {
            target: trimmed.to_string(),
            message: "no built-in preset or custom theme matches this identifier".to_string(),
        });
    }
    config.active_theme_id = trimmed.to_string();
    config.active_style_override = None;
    if enable_styling {
        config.menu_bar_styling_enabled = true;
    }
    config.validate()?;
    Ok(config)
}

/// Updates the live Light or Dark `MenuBarStyle` on the active theme (storing a validated live override).
#[uniffi::export]
pub fn appearance_update_active_style(
    mut config: AppearanceConfig,
    is_dark_mode: bool,
    style: MenuBarStyle,
) -> Result<AppearanceConfig, BarwiseError> {
    style.validate("active_style")?;
    let mut working = config.resolve_active_theme();
    if is_dark_mode {
        working.dark = style;
    } else {
        working.light = style;
    }

    // If editing a custom theme directly, persist straight into that custom theme;
    // if editing a built-in preset, keep the preset immutable and store a live override.
    if !working.is_built_in {
        if let Some(slot) = config
            .custom_themes
            .iter_mut()
            .find(|t| t.id == working.id)
        {
            *slot = working;
            config.active_style_override = None;
        } else {
            config.active_style_override = Some(working);
        }
    } else {
        config.active_style_override = Some(working);
    }

    config.menu_bar_styling_enabled = true;
    config.validate()?;
    Ok(config)
}

/// Saves the current active Light/Dark styles as a new (or updated) user custom theme.
#[uniffi::export]
pub fn appearance_save_custom_theme(
    mut config: AppearanceConfig,
    id: String,
    name: String,
) -> Result<AppearanceConfig, BarwiseError> {
    let clean_id = id.trim().to_string();
    let clean_name = name.trim().to_string();
    if clean_id.is_empty() {
        return Err(BarwiseError::InvalidInput {
            message: "custom theme id must not be empty".to_string(),
        });
    }
    if clean_name.is_empty() {
        return Err(BarwiseError::InvalidInput {
            message: "custom theme name must not be empty".to_string(),
        });
    }
    if builtin_menu_bar_presets()
        .iter()
        .any(|p| p.id == clean_id)
    {
        return Err(BarwiseError::ProtectedTarget {
            target: clean_id,
            message: "built-in presets are immutable; choose a distinct custom theme id".to_string(),
        });
    }

    let active = config.resolve_active_theme();
    let custom = MenuBarTheme {
        id: clean_id.clone(),
        name: clean_name,
        is_built_in: false,
        light: active.light,
        dark: active.dark,
    };
    custom.validate()?;

    if let Some(existing) = config.custom_themes.iter_mut().find(|t| t.id == clean_id) {
        *existing = custom;
    } else {
        config.custom_themes.push(custom);
    }
    config.active_theme_id = clean_id;
    config.active_style_override = None;
    config.menu_bar_styling_enabled = true;
    config.sort_canonical();
    config.validate()?;
    Ok(config)
}

/// Discards any unsaved live style overrides and reverts to the active preset or custom theme.
#[uniffi::export]
pub fn appearance_discard_active_override(mut config: AppearanceConfig) -> AppearanceConfig {
    config.active_style_override = None;
    config
}

/// Updates an existing custom theme in place with the current active Light/Dark styles
/// (and optional new display name), preventing accidental duplicate custom themes.
#[uniffi::export]
pub fn appearance_update_custom_theme(
    mut config: AppearanceConfig,
    theme_id: String,
    new_name: Option<String>,
) -> Result<AppearanceConfig, BarwiseError> {
    let clean_id = theme_id.trim();
    if builtin_menu_bar_presets().iter().any(|p| p.id == clean_id) {
        return Err(BarwiseError::ProtectedTarget {
            target: clean_id.to_string(),
            message: "built-in presets are immutable; save your edits as a new custom theme instead"
                .to_string(),
        });
    }

    let active = config.resolve_active_theme();
    let Some(existing) = config.custom_themes.iter_mut().find(|t| t.id == clean_id) else {
        return Err(BarwiseError::EntryNotFound {
            target: clean_id.to_string(),
            message: "custom theme not found".to_string(),
        });
    };

    if let Some(raw_name) = new_name {
        let trimmed = raw_name.trim().to_string();
        if trimmed.is_empty() {
            return Err(BarwiseError::InvalidInput {
                message: "custom theme name must not be empty".to_string(),
            });
        }
        existing.name = trimmed;
    }

    existing.light = active.light;
    existing.dark = active.dark;
    config.active_theme_id = clean_id.to_string();
    config.active_style_override = None;
    config.sort_canonical();
    config.validate()?;
    Ok(config)
}

/// Deletes a user custom theme by ID (built-in presets cannot be deleted).
#[uniffi::export]
pub fn appearance_delete_custom_theme(
    mut config: AppearanceConfig,
    theme_id: String,
) -> Result<AppearanceConfig, BarwiseError> {
    let trimmed = theme_id.trim();
    if builtin_menu_bar_presets().iter().any(|p| p.id == trimmed) {
        return Err(BarwiseError::ProtectedTarget {
            target: trimmed.to_string(),
            message: "built-in presets cannot be deleted".to_string(),
        });
    }
    let before = config.custom_themes.len();
    config.custom_themes.retain(|t| t.id != trimmed);
    if config.custom_themes.len() == before {
        return Err(BarwiseError::EntryNotFound {
            target: trimmed.to_string(),
            message: "custom theme not found".to_string(),
        });
    }
    if config.active_theme_id == trimmed {
        config.active_theme_id = PRESET_CLEAR_GLASS_ID.to_string();
        config.active_style_override = None;
    }
    config.validate()?;
    Ok(config)
}

/// Updates independent Barwise Bar theme mode (`MatchMenuBar` vs. `Custom`) and custom style (`C5`).
#[uniffi::export]
pub fn appearance_update_barwise_bar_theme(
    mut config: AppearanceConfig,
    mode: BarwiseBarThemeMode,
    custom_theme: CustomBarwiseBarTheme,
) -> Result<AppearanceConfig, BarwiseError> {
    custom_theme.validate()?;
    config.barwise_bar_theme_mode = mode;
    config.custom_barwise_bar_theme = custom_theme;
    config.validate()?;
    Ok(config)
}

/// Resets `AppearanceConfig` back to native defaults (styling OFF, Clear Glass preset,
/// Match Menu Bar), optionally preserving user-saved custom themes.
#[uniffi::export]
pub fn appearance_reset_to_default(
    config: AppearanceConfig,
    preserve_custom_themes: bool,
) -> AppearanceConfig {
    let mut reset = AppearanceConfig::default();
    if preserve_custom_themes {
        reset.custom_themes = config.custom_themes;
        reset.sort_canonical();
    }
    reset
}

/// Atomically persists `AppearanceConfig` as pretty JSON (`appearance-state.json`).
#[uniffi::export]
pub fn save_appearance_config(
    path: String,
    mut config: AppearanceConfig,
) -> Result<(), BarwiseError> {
    config.validate()?;
    config.sort_canonical();
    let target_path = PathBuf::from(&path);
    let payload = serde_json::to_vec_pretty(&config).map_err(|err| {
        BarwiseError::StatePersistence {
            message: format!("failed to serialize appearance config JSON: {err}"),
        }
    })?;
    atomic_write_file(&target_path, &payload).map_err(|msg| BarwiseError::StatePersistence {
        message: msg,
    })
}

/// Loads `AppearanceConfig` from `path`, returning default (Off) if the file does not exist yet.
#[uniffi::export]
pub fn load_appearance_config(path: String) -> Result<AppearanceConfig, BarwiseError> {
    let target_path = Path::new(&path);
    if !target_path.exists() {
        return Ok(AppearanceConfig::default());
    }
    let bytes = fs::read(target_path).map_err(|err| BarwiseError::StatePersistence {
        message: format!("failed to read appearance config at '{path}': {err}"),
    })?;
    let mut config: AppearanceConfig =
        serde_json::from_slice(&bytes).map_err(|err| BarwiseError::StatePersistence {
            message: format!("failed to parse appearance config JSON at '{path}': {err}"),
        })?;
    config.validate()?;
    config.sort_canonical();
    Ok(config)
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;
    use tempfile::tempdir;

    use super::*;

    fn notched_display() -> DisplayMenuBarGeometry {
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

    fn non_notched_display() -> DisplayMenuBarGeometry {
        DisplayMenuBarGeometry {
            display_id: "display-2".to_string(),
            screen_bounds: Rect {
                x: 0.0,
                y: 0.0,
                width: 1920.0,
                height: 1080.0,
            },
            menu_bar_height: 30.0,
            notch_rect: None,
            is_fullscreen_hidden: false,
        }
    }

    #[test]
    fn all_six_builtin_presets_are_valid_and_unique() {
        let presets = builtin_menu_bar_presets();
        assert_eq!(presets.len(), 6);
        let mut ids = Vec::new();
        for preset in &presets {
            assert!(preset.is_built_in);
            assert!(preset.validate().is_ok());
            assert!(!ids.contains(&preset.id));
            ids.push(preset.id.clone());
        }
    }

    #[test]
    fn default_appearance_starts_disabled_and_barwise_bar_falls_back_to_native_glass() {
        let cfg = default_appearance_config();
        assert!(!cfg.menu_bar_styling_enabled);
        assert_eq!(cfg.active_theme_id, PRESET_CLEAR_GLASS_ID);
        assert_eq!(cfg.barwise_bar_theme_mode, BarwiseBarThemeMode::MatchMenuBar);

        let bar = resolve_active_barwise_bar_style(cfg.clone(), true);
        assert!(bar.use_native_liquid_glass);

        let enabled = appearance_select_theme(cfg, PRESET_NOTCH_STEALTH_BLACK_ID.to_string(), true)
            .expect("select preset");
        assert!(enabled.menu_bar_styling_enabled);
        let themed_bar = resolve_active_barwise_bar_style(enabled, true);
        assert!(!themed_bar.use_native_liquid_glass);
        assert_eq!(
            themed_bar.style.fill,
            MenuBarFill::SolidColor {
                color: RgbaColor::new(0.0, 0.0, 0.0, 1.0)
            }
        );
    }

    #[test]
    fn wcag_contrast_math_matches_known_values() {
        let black = RgbaColor::new(0.0, 0.0, 0.0, 1.0);
        let white = RgbaColor::new(1.0, 1.0, 1.0, 1.0);
        assert!((relative_luminance(black) - 0.0).abs() < 1e-6);
        assert!((relative_luminance(white) - 1.0).abs() < 1e-6);
        assert!((contrast_ratio(white, black) - 21.0).abs() < 1e-3);
        assert!((contrast_ratio(black, black) - 1.0).abs() < 1e-6);

        let stealth = preset_notch_stealth_black().dark;
        let eval = evaluate_menu_bar_contrast(stealth, true);
        assert_eq!(eval.rating, ContrastRating::Aaa);
        assert!(eval.contrast_ratio >= 20.9);
    }

    #[test]
    fn split_pills_hug_cached_ax_bounds_and_clamp_to_notch() {
        let style = preset_split_pills().dark;
        let display = notched_display();
        let left_frames = vec![
            Rect { x: 8.0, y: 0.0, width: 42.0, height: 30.0 },
            Rect { x: 52.0, y: 0.0, width: 220.0, height: 30.0 },
        ];
        let right_frames = vec![
            Rect { x: 1180.0, y: 0.0, width: 28.0, height: 30.0 },
            Rect { x: 1420.0, y: 0.0, width: 84.0, height: 30.0 },
        ];

        let layout = compute_menu_bar_overlay_layout(display.clone(), style, left_frames, right_frames);
        assert!(layout.is_visible);
        assert!(layout.used_content_bounds);
        assert_eq!(layout.rects.len(), 2);

        let left = layout.rects[0];
        let right = layout.rects[1];
        let notch = display.notch_rect.expect("notch");
        assert!(left.max_x() < notch.x);
        assert!(right.x > notch.max_x());
        assert!((left.max_x() - (272.0 + SPLIT_PILL_CONTENT_PADDING_PT)).abs() < 0.01);
        assert!((right.x - (1180.0 - SPLIT_PILL_CONTENT_PADDING_PT)).abs() < 0.01);
    }

    #[test]
    fn split_pills_fallback_cleanly_on_non_notched_display_without_ax_frames() {
        let style = preset_split_pills().light;
        let display = non_notched_display();
        let layout = compute_menu_bar_overlay_layout(display.clone(), style, vec![], vec![]);
        assert!(layout.is_visible);
        assert!(!layout.used_content_bounds);
        assert_eq!(layout.rects.len(), 2);
        assert!(layout.rects[1].x - layout.rects[0].max_x() >= SPLIT_PILL_MIN_CENTER_GAP_PT - 0.01);
    }

    #[test]
    fn fullscreen_hidden_display_produces_invisible_overlay_layout() {
        let mut display = non_notched_display();
        display.is_fullscreen_hidden = true;
        let layout = compute_menu_bar_overlay_layout(
            display,
            preset_frosted().dark,
            vec![],
            vec![],
        );
        assert!(!layout.is_visible);
        assert!(layout.rects.is_empty());
    }

    #[test]
    fn custom_theme_lifecycle_and_atomic_persistence() {
        let dir = tempdir().expect("tempdir");
        let path = dir.path().join("appearance-state.json");
        let path_str = path.to_string_lossy().to_string();

        let cfg = load_appearance_config(path_str.clone()).expect("default when missing");
        assert!(!cfg.menu_bar_styling_enabled);

        let mut custom_style = preset_soft_gradient().dark;
        custom_style.corner_radius_pt = 12.0;
        let updated = appearance_update_active_style(cfg, true, custom_style.clone()).expect("update");
        let saved = appearance_save_custom_theme(
            updated,
            "custom-midnight".to_string(),
            "Midnight Aurora".to_string(),
        )
        .expect("save custom");
        assert_eq!(saved.active_theme_id, "custom-midnight");
        assert_eq!(saved.custom_themes.len(), 1);

        save_appearance_config(path_str.clone(), saved.clone()).expect("persist");
        let reloaded = load_appearance_config(path_str).expect("reload");
        assert_eq!(reloaded, saved);
        assert_eq!(resolve_active_menu_bar_style(reloaded.clone(), true), custom_style);

        // Built-in preset deletion is rejected.
        let err = appearance_delete_custom_theme(reloaded.clone(), PRESET_CLEAR_GLASS_ID.to_string());
        assert!(matches!(err, Err(BarwiseError::ProtectedTarget { .. })));

        // Deleting active custom theme falls back to Clear Glass cleanly.
        let after_delete =
            appearance_delete_custom_theme(reloaded, "custom-midnight".to_string()).expect("delete");
        assert!(after_delete.custom_themes.is_empty());
        assert_eq!(after_delete.active_theme_id, PRESET_CLEAR_GLASS_ID);
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]

        #[test]
        fn prop_contrast_ratio_is_symmetric_and_in_wcag_bounds(
            r1 in 0.0f64..=1.0,
            g1 in 0.0f64..=1.0,
            b1 in 0.0f64..=1.0,
            r2 in 0.0f64..=1.0,
            g2 in 0.0f64..=1.0,
            b2 in 0.0f64..=1.0,
        ) {
            let c1 = RgbaColor::new(r1, g1, b1, 1.0);
            let c2 = RgbaColor::new(r2, g2, b2, 1.0);
            let ratio_ab = contrast_ratio(c1, c2);
            let ratio_ba = contrast_ratio(c2, c1);
            prop_assert!((ratio_ab - ratio_ba).abs() < 1e-9);
            prop_assert!(ratio_ab >= 1.0 - 1e-9);
            prop_assert!(ratio_ab <= 21.0 + 1e-6);
        }

        #[test]
        fn prop_split_pills_never_overlap_or_escape_display_bounds(
            screen_w in 600.0f64..3840.0,
            bar_h in 22.0f64..44.0,
            has_notch in any::<bool>(),
            left_content_end in 60.0f64..2000.0,
            right_content_start in 100.0f64..3700.0,
            h_inset in 0.0f64..24.0,
            v_inset in 0.0f64..6.0,
        ) {
            let notch = if has_notch {
                Some(Rect {
                    x: screen_w * 0.5 - 95.0,
                    y: 0.0,
                    width: 190.0,
                    height: bar_h,
                })
            } else {
                None
            };
            let display = DisplayMenuBarGeometry {
                display_id: "prop".to_string(),
                screen_bounds: Rect {
                    x: 0.0,
                    y: 0.0,
                    width: screen_w,
                    height: 900.0,
                },
                menu_bar_height: bar_h,
                notch_rect: notch,
                is_fullscreen_hidden: false,
            };
            let mut style = preset_split_pills().dark;
            style.horizontal_inset_pt = h_inset;
            style.vertical_inset_pt = v_inset;

            let left_frames = vec![Rect {
                x: 8.0,
                y: 0.0,
                width: left_content_end.min(screen_w - 16.0),
                height: bar_h,
            }];
            let rx = right_content_start.min(screen_w - 40.0);
            let right_frames = vec![Rect {
                x: rx,
                y: 0.0,
                width: (screen_w - rx).max(20.0),
                height: bar_h,
            }];

            let layout = compute_menu_bar_overlay_layout(display.clone(), style, left_frames, right_frames);
            prop_assert!(layout.is_visible);
            prop_assert_eq!(layout.rects.len(), 2);

            let left = layout.rects[0];
            let right = layout.rects[1];
            prop_assert!(left.is_valid() && right.is_valid());
            prop_assert!(left.x >= display.screen_bounds.x - 1e-6);
            prop_assert!(right.max_x() <= display.screen_bounds.max_x() + 1e-6);
            prop_assert!(left.max_x() < right.x);
            if let Some(n) = notch {
                prop_assert!(left.max_x() <= n.x + 1e-6);
                prop_assert!(right.x >= n.max_x() - 1e-6);
            }
        }
    }

    #[test]
    fn reset_appearance_optionally_preserves_custom_themes() {
        let mut cfg = default_appearance_config();
        cfg = appearance_select_theme(cfg, PRESET_FROSTED_ID.to_string(), true)
            .expect("select frosted");
        cfg = appearance_save_custom_theme(
            cfg,
            "custom-midnight".to_string(),
            "Midnight".to_string(),
        )
        .expect("save custom");

        let kept = appearance_reset_to_default(cfg.clone(), true);
        assert!(!kept.menu_bar_styling_enabled);
        assert_eq!(kept.active_theme_id, PRESET_CLEAR_GLASS_ID);
        assert_eq!(kept.custom_themes.len(), 1);
        assert_eq!(kept.custom_themes[0].id, "custom-midnight");

        let wiped = appearance_reset_to_default(cfg, false);
        assert!(!wiped.menu_bar_styling_enabled);
        assert_eq!(wiped.active_theme_id, PRESET_CLEAR_GLASS_ID);
        assert!(wiped.custom_themes.is_empty());
    }

    #[test]
    fn discard_override_and_update_custom_theme_in_place() {
        let mut cfg = default_appearance_config();
        cfg = appearance_select_theme(cfg, PRESET_CLEAR_GLASS_ID.to_string(), true)
            .expect("select clear glass");
        let mut tweaked = resolve_active_menu_bar_style(cfg.clone(), true);
        tweaked.border_width_pt = 2.0;
        let modified = appearance_update_active_style(cfg, true, tweaked.clone()).expect("modify");
        assert!(modified.active_style_override.is_some());

        let reverted = appearance_discard_active_override(modified.clone());
        assert!(reverted.active_style_override.is_none());
        assert_eq!(
            resolve_active_menu_bar_style(reverted, true),
            preset_clear_glass().dark
        );

        let saved = appearance_save_custom_theme(
            modified,
            "custom-ink".to_string(),
            "Ink".to_string(),
        )
        .expect("save custom");
        let renamed = appearance_update_custom_theme(
            saved,
            "custom-ink".to_string(),
            Some("Deep Ink".to_string()),
        )
        .expect("update custom");
        assert_eq!(renamed.custom_themes.len(), 1);
        assert_eq!(renamed.custom_themes[0].name, "Deep Ink");
        assert_eq!(renamed.custom_themes[0].dark, tweaked);

        let protected_err = appearance_update_custom_theme(
            renamed,
            PRESET_CLEAR_GLASS_ID.to_string(),
            Some("Nope".to_string()),
        );
        assert!(matches!(protected_err, Err(BarwiseError::ProtectedTarget { .. })));
    }

    #[test]
    fn foreground_contrast_softens_stealth_black_and_validates_bounds() {
        let mut stealth = preset_notch_stealth_black().dark;
        assert!((foreground_veil_opacity(1.0) - 0.0).abs() < 1e-9);
        assert!((foreground_veil_opacity(0.75) - 0.25).abs() < 1e-9);

        stealth.foreground_contrast = 0.75;
        assert!(stealth.validate("stealth").is_ok());
        let eval_75 = evaluate_menu_bar_contrast(stealth.clone(), true);
        assert_eq!(eval_75.rating, ContrastRating::Aaa);
        assert!(eval_75.contrast_ratio > 10.5 && eval_75.contrast_ratio < 12.0);
        assert!((eval_75.assumed_foreground.r - 0.75).abs() < 1e-6);
        assert!(eval_75.advisory.contains("75%"));

        stealth.foreground_contrast = 0.50;
        let eval_50 = evaluate_menu_bar_contrast(stealth.clone(), true);
        assert_eq!(eval_50.rating, ContrastRating::Aa);
        assert!(eval_50.contrast_ratio >= 5.0 && eval_50.contrast_ratio < 6.0);

        stealth.foreground_contrast = MIN_FOREGROUND_CONTRAST;
        let eval_min = evaluate_menu_bar_contrast(stealth.clone(), true);
        assert_eq!(eval_min.rating, ContrastRating::LowContrast);
        assert!(eval_min.contrast_ratio >= 4.2 && eval_min.contrast_ratio < 4.5);
        assert!(eval_min.advisory.contains("raise Foreground Brightness"));

        // Out-of-bounds contrast must fail validation.
        stealth.foreground_contrast = 0.20;
        assert!(matches!(
            stealth.validate("stealth"),
            Err(BarwiseError::InvalidInput { .. })
        ));
        stealth.foreground_contrast = 1.10;
        assert!(matches!(
            stealth.validate("stealth"),
            Err(BarwiseError::InvalidInput { .. })
        ));
    }

    #[test]
    fn barwise_bar_inherits_foreground_contrast_and_evaluates_custom_text_color() {
        let mut cfg = appearance_select_theme(
            default_appearance_config(),
            PRESET_NOTCH_STEALTH_BLACK_ID.to_string(),
            true,
        )
        .expect("select stealth");
        let mut dark = resolve_active_menu_bar_style(cfg.clone(), true);
        dark.foreground_contrast = 0.70;
        cfg = appearance_update_active_style(cfg, true, dark).expect("update active style");

        // In MatchMenuBar mode, Barwise Bar automatically inherits foreground_contrast + icon_opacity.
        let matched = resolve_active_barwise_bar_style(cfg.clone(), true);
        assert!(!matched.use_native_liquid_glass);
        assert!((matched.style.foreground_contrast - 0.70).abs() < 1e-6);
        assert!((matched.style.icon_opacity - 0.70).abs() < 1e-6);
        assert!((matched.resolved_foreground_color.a - 0.70).abs() < 1e-6);

        // Even in Light Mode, Notch Stealth Black resolves a light foreground for the floating bar!
        let matched_light_mode = resolve_active_barwise_bar_style(cfg, false);
        assert!(matched_light_mode.resolved_foreground_color.r > 0.9);

        // Custom text color on black floating bar: soft off-white is AAA, dark gray is LowContrast.
        let mut custom = CustomBarwiseBarTheme::default().dark;
        custom.fill = MenuBarFill::SolidColor {
            color: RgbaColor::new(0.0, 0.0, 0.0, 1.0),
        };
        custom.text_color = Some(RgbaColor::new(0.72, 0.74, 0.78, 1.0));
        custom.foreground_contrast = 1.0;
        let eval_good = evaluate_barwise_bar_contrast(custom.clone(), true);
        assert_eq!(eval_good.rating, ContrastRating::Aaa);
        assert!(eval_good.contrast_ratio > 9.5);

        custom.text_color = Some(RgbaColor::new(0.20, 0.22, 0.25, 1.0));
        let eval_low = evaluate_barwise_bar_contrast(custom.clone(), true);
        assert_eq!(eval_low.rating, ContrastRating::LowContrast);
        assert!(eval_low.contrast_ratio < 4.5);

        // Out-of-bounds icon_opacity fails validation.
        custom.icon_opacity = 0.10;
        assert!(matches!(
            custom.validate("custom"),
            Err(BarwiseError::InvalidInput { .. })
        ));
    }

    #[test]
    fn legacy_appearance_json_without_foreground_fields_deserializes_with_defaults() {
        let legacy_json = r#"{
            "schema_version": 1,
            "menu_bar_styling_enabled": true,
            "active_theme_id": "builtin-notch-stealth-black",
            "active_style_override": null,
            "custom_themes": [
                {
                    "id": "custom-legacy",
                    "name": "Legacy Black",
                    "is_built_in": false,
                    "light": {
                        "shape": "FullWidth",
                        "fill": { "SolidColor": { "color": { "r": 0.0, "g": 0.0, "b": 0.0, "a": 1.0 } } },
                        "border_width_pt": 0.5,
                        "border_color": { "r": 1.0, "g": 1.0, "b": 1.0, "a": 0.1 },
                        "shadow_radius_pt": 0.0,
                        "shadow_opacity": 0.0,
                        "corner_radius_pt": 0.0,
                        "horizontal_inset_pt": 0.0,
                        "vertical_inset_pt": 0.0
                    },
                    "dark": {
                        "shape": "FullWidth",
                        "fill": { "SolidColor": { "color": { "r": 0.0, "g": 0.0, "b": 0.0, "a": 1.0 } } },
                        "border_width_pt": 0.5,
                        "border_color": { "r": 1.0, "g": 1.0, "b": 1.0, "a": 0.1 },
                        "shadow_radius_pt": 0.0,
                        "shadow_opacity": 0.0,
                        "corner_radius_pt": 0.0,
                        "horizontal_inset_pt": 0.0,
                        "vertical_inset_pt": 0.0
                    }
                }
            ],
            "barwise_bar_theme_mode": "Custom",
            "custom_barwise_bar_theme": {
                "light": {
                    "fill": { "SolidColor": { "color": { "r": 0.95, "g": 0.95, "b": 0.95, "a": 1.0 } } },
                    "border_width_pt": 1.0,
                    "border_color": { "r": 0.0, "g": 0.0, "b": 0.0, "a": 0.1 },
                    "shadow_radius_pt": 8.0,
                    "shadow_opacity": 0.2,
                    "corner_radius_pt": 14.0
                },
                "dark": {
                    "fill": { "SolidColor": { "color": { "r": 0.0, "g": 0.0, "b": 0.0, "a": 1.0 } } },
                    "border_width_pt": 1.0,
                    "border_color": { "r": 1.0, "g": 1.0, "b": 1.0, "a": 0.1 },
                    "shadow_radius_pt": 8.0,
                    "shadow_opacity": 0.3,
                    "corner_radius_pt": 14.0
                }
            }
        }"#;

        let parsed: AppearanceConfig =
            serde_json::from_str(legacy_json).expect("legacy json deserializes");
        assert!(parsed.validate().is_ok());
        assert!((parsed.custom_themes[0].dark.foreground_contrast - 1.0).abs() < 1e-9);
        assert!((parsed.custom_barwise_bar_theme.dark.foreground_contrast - 1.0).abs() < 1e-9);
        assert_eq!(parsed.custom_barwise_bar_theme.dark.text_color, None);
        assert!((parsed.custom_barwise_bar_theme.dark.icon_opacity - 1.0).abs() < 1e-9);
    }
}
