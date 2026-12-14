#![forbid(unsafe_code)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

//! 3-Section menu bar layout model, target identity, protected anchors,
//! midpoint position solver, and atomic layout persistence.
//!
//! # Architectural Model (Phase 1)
//! - **Bundle-level visibility:** macOS 27 controls third-party apps via a single
//!   `isAllowed` switch per app in `trackedApplications`. Visibility sections
//!   (`Visible`, `Hidden`, `AlwaysHidden`) and `show_while_frontmost` therefore
//!   bind to a [`VisibilityTarget`] (an app bundle / adhoc binary or a system control).
//! - **Slot-level ordering:** individual status icons (including multi-item apps)
//!   retain independent [`crate::plist_store::PositionEntry`] keys solved by
//!   [`solver::solve_midpoint_reorder`].

pub mod solver;

use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use serde::{Deserialize, Serialize};

use crate::error::BarwiseError;

pub use solver::{
    DEFAULT_MOVE_BUDGET, DEFAULT_POSITION_STEP, MIN_POSITION_GAP, PROTECTED_POSITION_KEYS,
    SolveOrderResult, is_protected_position_key, solve_midpoint_reorder,
    solve_midpoint_reorder_ref,
};

/// Current schema version for persisted Phase 1 `LayoutConfig` JSON files.
pub const LAYOUT_CONFIG_SCHEMA_VERSION: u32 = 1;

static TMP_SEQ: AtomicU64 = AtomicU64::new(0);

/// One of Barwise's three menu bar organization sections.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
pub enum Section {
    /// Always shown in the top macOS menu bar (unless overridden by Presentation Mode).
    Visible,
    /// Tucked away from the top bar; revealed via Barwise Bar, Inline Expand, or Show While Frontmost.
    Hidden,
    /// Hidden from both the top bar and default Barwise Bar; revealed only via Option-click or Inspector.
    AlwaysHidden,
}

/// How tucked-away items are revealed on a specific display.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
pub enum RevealMode {
    /// Floating Liquid Glass secondary bar panel (ideal for notched displays).
    BarwiseBar,
    /// Temporarily expands hidden items inline on the top menu bar (ideal for wide monitors).
    InlineExpand,
}

/// Default section assigned to newly discovered third-party menu bar apps (`A6`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
pub enum NewAppDefault {
    Visible,
    Hidden,
}

impl NewAppDefault {
    /// Converts this default rule into its corresponding [`Section`].
    pub fn as_section(self) -> Section {
        match self {
            Self::Visible => Section::Visible,
            Self::Hidden => Section::Hidden,
        }
    }
}

/// Manageable macOS 27 system menu bar controls (`L-002`).
///
/// Clock and Control Center have no user hide switch and are permanently protected.
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize, uniffi::Enum,
)]
pub enum SystemControlId {
    Wifi,
    Bluetooth,
    AirDrop,
    FocusModes,
    ScreenMirroring,
    Display,
    Sound,
    NowPlaying,
    UserSwitcher,
    Timer,
    TimeMachine,
    Vpn,
    Spotlight,
    TextInput,
}

/// Preference domain & key metadata for a [`SystemControlId`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SystemControlDescriptor {
    pub id: SystemControlId,
    pub display_name: String,
    pub preference_domain: String,
    pub preference_key: String,
    pub uses_current_host: bool,
}

impl SystemControlId {
    /// Returns every manageable system control in deterministic UI order.
    pub fn all() -> Vec<Self> {
        vec![
            Self::Wifi,
            Self::Bluetooth,
            Self::AirDrop,
            Self::FocusModes,
            Self::ScreenMirroring,
            Self::Display,
            Self::Sound,
            Self::NowPlaying,
            Self::UserSwitcher,
            Self::Timer,
            Self::TimeMachine,
            Self::Vpn,
            Self::Spotlight,
            Self::TextInput,
        ]
    }

    /// Returns a stable machine-readable key suffix for serialization and maps.
    pub fn stable_key(self) -> &'static str {
        match self {
            Self::Wifi => "WiFi",
            Self::Bluetooth => "Bluetooth",
            Self::AirDrop => "AirDrop",
            Self::FocusModes => "FocusModes",
            Self::ScreenMirroring => "ScreenMirroring",
            Self::Display => "Display",
            Self::Sound => "Sound",
            Self::NowPlaying => "NowPlaying",
            Self::UserSwitcher => "UserSwitcher",
            Self::Timer => "Timer",
            Self::TimeMachine => "TimeMachine",
            Self::Vpn => "VPN",
            Self::Spotlight => "Spotlight",
            Self::TextInput => "TextInput",
        }
    }

    /// Returns human-readable metadata and macOS preference routing for this control.
    pub fn descriptor(self) -> SystemControlDescriptor {
        let (display_name, domain, key, current_host) = match self {
            Self::Wifi => ("Wi-Fi", "com.apple.controlcenter", "WiFi", true),
            Self::Bluetooth => ("Bluetooth", "com.apple.controlcenter", "Bluetooth", true),
            Self::AirDrop => ("AirDrop", "com.apple.controlcenter", "AirDrop", true),
            Self::FocusModes => ("Focus", "com.apple.controlcenter", "FocusModes", true),
            Self::ScreenMirroring => (
                "Screen Mirroring",
                "com.apple.controlcenter",
                "ScreenMirroring",
                true,
            ),
            Self::Display => ("Display", "com.apple.controlcenter", "Display", true),
            Self::Sound => ("Sound", "com.apple.controlcenter", "Sound", true),
            Self::NowPlaying => ("Now Playing", "com.apple.controlcenter", "NowPlaying", true),
            Self::UserSwitcher => (
                "Fast User Switching",
                "com.apple.controlcenter",
                "UserSwitcher",
                true,
            ),
            Self::Timer => ("Timer", "com.apple.controlcenter", "Timer", true),
            Self::TimeMachine => ("Time Machine", "com.apple.controlcenter", "TimeMachine", true),
            Self::Vpn => ("VPN", "com.apple.controlcenter", "VPN", true),
            Self::Spotlight => ("Spotlight", "com.apple.Spotlight", "MenuItemHidden", true),
            Self::TextInput => ("Text Input", "com.apple.TextInputMenu", "visible", false),
        };
        SystemControlDescriptor {
            id: self,
            display_name: display_name.to_string(),
            preference_domain: domain.to_string(),
            preference_key: key.to_string(),
            uses_current_host: current_host,
        }
    }
}

/// Returns descriptors for all manageable macOS 27 system controls.
#[uniffi::export]
pub fn all_system_controls() -> Vec<SystemControlDescriptor> {
    SystemControlId::all()
        .into_iter()
        .map(SystemControlId::descriptor)
        .collect()
}

/// Bundle-level or system-control visibility target managed by Barwise.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize, uniffi::Enum)]
pub enum VisibilityTarget {
    /// Third-party application (bundle ID or adhoc binary relative URL).
    App { id: String },
    /// Built-in macOS system menu extra.
    SystemControl { control: SystemControlId },
}

/// Canonical app / module identifiers that Barwise must never hide.
const PROTECTED_IDENTIFIERS: &[&str] = &[
    "com.barwise.app",
    "Barwise",
    "module:Clock",
    "module:BentoBox-0",
    "com.apple.controlcenter",
    "com.apple.systemuiserver.clock",
];

impl VisibilityTarget {
    /// Stable canonical key used to index rules, journal entries, and diffs.
    pub fn canonical_key(&self) -> String {
        match self {
            Self::App { id } => format!("app:{id}"),
            Self::SystemControl { control } => format!("sys:{}", control.stable_key()),
        }
    }

    /// Returns `true` if this target is permanently protected from being hidden.
    pub fn is_protected(&self) -> bool {
        match self {
            Self::App { id } => is_protected_app_id(id),
            Self::SystemControl { .. } => false,
        }
    }
}

/// Returns `true` if an app bundle ID / binary path belongs to Barwise itself
/// or an unhideable macOS system anchor (Clock, Control Center).
#[uniffi::export]
pub fn is_protected_app_id(id: &str) -> bool {
    let trimmed = id.trim();
    if PROTECTED_IDENTIFIERS.contains(&trimmed) {
        return true;
    }
    // Also protect Barwise if launched as an adhocBinary URL during VM debugging.
    trimmed.ends_with("/Barwise.app/Contents/MacOS/Barwise")
}

/// Per-target organization and visibility behavior rule.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TargetRule {
    pub target: VisibilityTarget,
    pub section: Section,
    pub show_while_frontmost: bool,
}

/// Per-display reveal mode override (`A4` / `ADR-006`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct DisplayRevealSetting {
    pub display_id: String,
    pub mode: RevealMode,
}

/// Where the floating Barwise Bar panel anchors on the active display (`B4`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
pub enum BarwiseBarPosition {
    UnderIcon,
    UnderNotch,
    RightEdge,
    AtCursor,
}

/// How the floating Barwise Bar automatically conceals (`B3`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
pub enum AutoHideStrategy {
    OutsideClickOrEscape,
    PointerLeave,
    DelayedTimer,
    ManualToggle,
}

/// Barwise Bar visual density, positioning, hover, and auto-hide configuration (`2.1`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct BarwiseBarConfig {
    pub position: BarwiseBarPosition,
    pub icon_size_pt: u32,
    pub item_spacing_pt: u32,
    pub show_labels: bool,
    pub auto_hide: AutoHideStrategy,
    pub auto_hide_delay_ms: u64,
    pub hover_anchor_to_reveal: bool,
    pub hover_delay_ms: u64,
}

impl Default for BarwiseBarConfig {
    fn default() -> Self {
        Self {
            position: BarwiseBarPosition::UnderIcon,
            icon_size_pt: 22,
            item_spacing_pt: 8,
            show_labels: false,
            auto_hide: AutoHideStrategy::OutsideClickOrEscape,
            auto_hide_delay_ms: 400,
            hover_anchor_to_reveal: false,
            hover_delay_ms: 200,
        }
    }
}

/// Independent opt-in Empty Menu Bar Space hover/click triggers (`B6` / `ADR-007`).
///
/// Both toggles default strictly to `false`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct EmptySpaceTriggerConfig {
    pub click_enabled: bool,
    pub hover_enabled: bool,
    pub hover_delay_ms: u64,
}

impl Default for EmptySpaceTriggerConfig {
    fn default() -> Self {
        Self {
            click_enabled: false,
            hover_enabled: false,
            hover_delay_ms: 200,
        }
    }
}

/// Global Carbon hotkey actions supported in Phase 2 (`2.1`, `2.5`, `D3`).
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize, uniffi::Enum,
)]
pub enum HotkeyAction {
    ToggleReveal,
    ToggleRevealAlwaysHidden,
    QuickSearch,
    TogglePresentationMode,
}

/// Carbon hotkey modifier bitmask constants (platform-independent representation).
pub const HOTKEY_MOD_COMMAND: u32 = 1 << 0;
pub const HOTKEY_MOD_OPTION: u32 = 1 << 1;
pub const HOTKEY_MOD_CONTROL: u32 = 1 << 2;
pub const HOTKEY_MOD_SHIFT: u32 = 1 << 3;

/// One global hotkey binding persisted in config and registered via Carbon `RegisterEventHotKey`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct HotkeyBinding {
    pub action: HotkeyAction,
    pub key_code: u32,
    pub modifiers: u32,
    pub enabled: bool,
    pub display_label: String,
}

/// Default conflict-free global hotkey bindings (`⌃⌥B`, `⌃⌥⇧B`, `⌃⌥⌘K`, `⌃⌥P`).
#[uniffi::export]
pub fn default_hotkey_bindings() -> Vec<HotkeyBinding> {
    let ctrl_opt = HOTKEY_MOD_CONTROL | HOTKEY_MOD_OPTION;
    let ctrl_opt_shift = ctrl_opt | HOTKEY_MOD_SHIFT;
    let ctrl_opt_cmd = ctrl_opt | HOTKEY_MOD_COMMAND;
    vec![
        HotkeyBinding {
            action: HotkeyAction::ToggleReveal,
            key_code: 11, // kVK_ANSI_B
            modifiers: ctrl_opt,
            enabled: true,
            display_label: "⌃⌥B".to_string(),
        },
        HotkeyBinding {
            action: HotkeyAction::ToggleRevealAlwaysHidden,
            key_code: 11, // kVK_ANSI_B
            modifiers: ctrl_opt_shift,
            enabled: true,
            display_label: "⌃⌥⇧B".to_string(),
        },
        HotkeyBinding {
            action: HotkeyAction::QuickSearch,
            key_code: 40, // kVK_ANSI_K
            modifiers: ctrl_opt_cmd,
            enabled: true,
            display_label: "⌃⌥⌘K".to_string(),
        },
        HotkeyBinding {
            action: HotkeyAction::TogglePresentationMode,
            key_code: 35, // kVK_ANSI_P
            modifiers: ctrl_opt,
            enabled: true,
            display_label: "⌃⌥P".to_string(),
        },
    ]
}

/// Returns default [`BarwiseBarConfig`].
#[uniffi::export]
pub fn default_barwise_bar_config() -> BarwiseBarConfig {
    BarwiseBarConfig::default()
}

/// Returns default [`EmptySpaceTriggerConfig`] (both opt-in triggers OFF).
#[uniffi::export]
pub fn default_empty_space_trigger_config() -> EmptySpaceTriggerConfig {
    EmptySpaceTriggerConfig::default()
}

/// Schema-versioned layout and Phase 2 interaction configuration persisted in Rust.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct LayoutConfig {
    pub schema_version: u32,
    pub new_app_default: NewAppDefault,
    pub default_reveal_mode: RevealMode,
    pub per_display_reveal_modes: Vec<DisplayRevealSetting>,
    pub rules: Vec<TargetRule>,
    pub auto_presentation_enabled: bool,
    pub auto_resync_on_stall: bool,
    #[serde(default)]
    pub barwise_bar: BarwiseBarConfig,
    #[serde(default)]
    pub empty_space_triggers: EmptySpaceTriggerConfig,
    #[serde(default = "default_hotkey_bindings")]
    pub hotkeys: Vec<HotkeyBinding>,
    /// User-customized left-to-right ordering of item IDs inside the Barwise Bar.
    #[serde(default)]
    pub barwise_bar_order: Vec<String>,
}

impl Default for LayoutConfig {
    fn default() -> Self {
        Self {
            schema_version: LAYOUT_CONFIG_SCHEMA_VERSION,
            new_app_default: NewAppDefault::Visible,
            default_reveal_mode: RevealMode::BarwiseBar,
            per_display_reveal_modes: Vec::new(),
            rules: Vec::new(),
            auto_presentation_enabled: false,
            auto_resync_on_stall: false,
            barwise_bar: BarwiseBarConfig::default(),
            empty_space_triggers: EmptySpaceTriggerConfig::default(),
            hotkeys: default_hotkey_bindings(),
            barwise_bar_order: Vec::new(),
        }
    }
}

impl LayoutConfig {
    /// Assigns `target` to `section`, enforcing protection invariants.
    pub fn set_section(
        &mut self,
        target: VisibilityTarget,
        section: Section,
    ) -> Result<(), BarwiseError> {
        validate_target(&target)?;
        if target.is_protected() && section != Section::Visible {
            return Err(BarwiseError::ProtectedTarget {
                target: target.canonical_key(),
                message: "protected Barwise/system target must remain in Visible section"
                    .to_string(),
            });
        }

        if let Some(existing) = self.rules.iter_mut().find(|r| r.target == target) {
            existing.section = section;
        } else {
            self.rules.push(TargetRule {
                target,
                section,
                show_while_frontmost: false,
            });
            self.sort_canonical();
        }
        Ok(())
    }

    /// Toggles `show_while_frontmost` (`A7`) for an app target.
    pub fn set_show_while_frontmost(
        &mut self,
        target: VisibilityTarget,
        enabled: bool,
    ) -> Result<(), BarwiseError> {
        validate_target(&target)?;
        if matches!(target, VisibilityTarget::SystemControl { .. }) && enabled {
            return Err(BarwiseError::InvalidInput {
                message: "show_while_frontmost applies only to application targets".to_string(),
            });
        }

        if let Some(existing) = self.rules.iter_mut().find(|r| r.target == target) {
            existing.show_while_frontmost = enabled;
        } else {
            let section = self.effective_section(&target);
            self.rules.push(TargetRule {
                target,
                section,
                show_while_frontmost: enabled,
            });
            self.sort_canonical();
        }
        Ok(())
    }

    /// Sets a per-display reveal mode override.
    pub fn set_display_reveal_mode(
        &mut self,
        display_id: String,
        mode: RevealMode,
    ) -> Result<(), BarwiseError> {
        if display_id.trim().is_empty() {
            return Err(BarwiseError::InvalidInput {
                message: "display_id must not be empty".to_string(),
            });
        }
        if let Some(existing) = self
            .per_display_reveal_modes
            .iter_mut()
            .find(|d| d.display_id == display_id)
        {
            existing.mode = mode;
        } else {
            self.per_display_reveal_modes
                .push(DisplayRevealSetting { display_id, mode });
            self.sort_canonical();
        }
        Ok(())
    }

    /// Removes a per-display reveal mode override so `display_id` falls back to `default_reveal_mode`.
    pub fn clear_display_reveal_mode(&mut self, display_id: &str) {
        self.per_display_reveal_modes
            .retain(|d| d.display_id != display_id);
    }

    /// Returns the reveal mode configured for `display_id` (falling back to `default_reveal_mode`).
    pub fn reveal_mode_for_display(&self, display_id: &str) -> RevealMode {
        self.per_display_reveal_modes
            .iter()
            .find(|d| d.display_id == display_id)
            .map(|d| d.mode)
            .unwrap_or(self.default_reveal_mode)
    }

    /// Resolves the base section for `target`, honoring protection and `new_app_default`.
    pub fn effective_section(&self, target: &VisibilityTarget) -> Section {
        if target.is_protected() {
            return Section::Visible;
        }
        if let Some(rule) = self.rules.iter().find(|r| &r.target == target) {
            return rule.section;
        }
        match target {
            VisibilityTarget::App { .. } => self.new_app_default.as_section(),
            // System controls default to Visible unless explicitly tucked by the user.
            VisibilityTarget::SystemControl { .. } => Section::Visible,
        }
    }

    /// Returns whether `show_while_frontmost` is active for `target`.
    pub fn show_while_frontmost_enabled(&self, target: &VisibilityTarget) -> bool {
        self.rules
            .iter()
            .find(|r| &r.target == target)
            .is_some_and(|r| r.show_while_frontmost)
    }

    /// Validates schema version and rule invariants.
    pub fn validate(&self) -> Result<(), BarwiseError> {
        if self.schema_version != LAYOUT_CONFIG_SCHEMA_VERSION {
            return Err(BarwiseError::StatePersistence {
                message: format!(
                    "unsupported layout config schema version {} (expected {})",
                    self.schema_version, LAYOUT_CONFIG_SCHEMA_VERSION
                ),
            });
        }
        for rule in &self.rules {
            validate_target(&rule.target)?;
            if rule.target.is_protected() && rule.section != Section::Visible {
                return Err(BarwiseError::ProtectedTarget {
                    target: rule.target.canonical_key(),
                    message: "persisted layout config attempted to hide a protected target"
                        .to_string(),
                });
            }
        }
        validate_barwise_bar_config(&self.barwise_bar)?;
        validate_empty_space_triggers(&self.empty_space_triggers)?;
        Ok(())
    }

    fn sort_canonical(&mut self) {
        self.rules.sort_by_key(|a| a.target.canonical_key());
        self.per_display_reveal_modes
            .sort_by(|a, b| a.display_id.cmp(&b.display_id));
        self.hotkeys.sort_by_key(|h| h.action);
    }
}

fn validate_barwise_bar_config(cfg: &BarwiseBarConfig) -> Result<(), BarwiseError> {
    if !(16..=36).contains(&cfg.icon_size_pt) {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "Barwise Bar icon_size_pt ({}) must be between 16 and 36 pt",
                cfg.icon_size_pt
            ),
        });
    }
    if !(2..=24).contains(&cfg.item_spacing_pt) {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "Barwise Bar item_spacing_pt ({}) must be between 2 and 24 pt",
                cfg.item_spacing_pt
            ),
        });
    }
    if !(100..=15_000).contains(&cfg.auto_hide_delay_ms) {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "Barwise Bar auto_hide_delay_ms ({}) must be between 100 and 15000 ms",
                cfg.auto_hide_delay_ms
            ),
        });
    }
    if !(50..=2_000).contains(&cfg.hover_delay_ms) {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "Barwise Bar hover_delay_ms ({}) must be between 50 and 2000 ms",
                cfg.hover_delay_ms
            ),
        });
    }
    Ok(())
}

fn validate_empty_space_triggers(cfg: &EmptySpaceTriggerConfig) -> Result<(), BarwiseError> {
    if !(50..=2_000).contains(&cfg.hover_delay_ms) {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "Empty-space hover_delay_ms ({}) must be between 50 and 2000 ms",
                cfg.hover_delay_ms
            ),
        });
    }
    Ok(())
}

fn validate_target(target: &VisibilityTarget) -> Result<(), BarwiseError> {
    if let VisibilityTarget::App { id } = target {
        if id.trim().is_empty() {
            return Err(BarwiseError::InvalidInput {
                message: "app VisibilityTarget id must not be empty".to_string(),
            });
        }
    }
    Ok(())
}

/// Returns a fresh default [`LayoutConfig`].
#[uniffi::export]
pub fn default_layout_config() -> LayoutConfig {
    LayoutConfig::default()
}

/// Returns an updated [`LayoutConfig`] with `target` assigned to `section`.
#[uniffi::export]
pub fn layout_set_section(
    mut config: LayoutConfig,
    target: VisibilityTarget,
    section: Section,
) -> Result<LayoutConfig, BarwiseError> {
    config.set_section(target, section)?;
    Ok(config)
}

/// Returns an updated [`LayoutConfig`] with `show_while_frontmost` set for `target`.
#[uniffi::export]
pub fn layout_set_show_while_frontmost(
    mut config: LayoutConfig,
    target: VisibilityTarget,
    enabled: bool,
) -> Result<LayoutConfig, BarwiseError> {
    config.set_show_while_frontmost(target, enabled)?;
    Ok(config)
}

/// Returns an updated [`LayoutConfig`] with `display_id` set to `mode`.
#[uniffi::export]
pub fn layout_set_display_reveal_mode(
    mut config: LayoutConfig,
    display_id: String,
    mode: RevealMode,
) -> Result<LayoutConfig, BarwiseError> {
    config.set_display_reveal_mode(display_id, mode)?;
    Ok(config)
}

/// Removes a per-display reveal mode override so `display_id` falls back to `default_reveal_mode`.
#[uniffi::export]
pub fn layout_clear_display_reveal_mode(
    mut config: LayoutConfig,
    display_id: String,
) -> LayoutConfig {
    config.clear_display_reveal_mode(&display_id);
    config
}

/// Resets menu bar organization rules (`rules`, `new_app_default`, `barwise_bar_order`) to defaults
/// while preserving hotkeys, Barwise Bar appearance/behavior, and per-display reveal modes.
#[uniffi::export]
pub fn layout_reset_rules_to_default(mut config: LayoutConfig) -> LayoutConfig {
    config.rules.clear();
    config.new_app_default = NewAppDefault::Visible;
    config.barwise_bar_order.clear();
    config
}

/// Returns an updated [`LayoutConfig`] with validated Phase 2 Barwise Bar settings.
#[uniffi::export]
pub fn layout_update_barwise_bar(
    mut config: LayoutConfig,
    barwise_bar: BarwiseBarConfig,
) -> Result<LayoutConfig, BarwiseError> {
    validate_barwise_bar_config(&barwise_bar)?;
    config.barwise_bar = barwise_bar;
    Ok(config)
}

/// Returns an updated [`LayoutConfig`] with validated Empty Menu Bar Space trigger settings.
#[uniffi::export]
pub fn layout_update_empty_space_triggers(
    mut config: LayoutConfig,
    triggers: EmptySpaceTriggerConfig,
) -> Result<LayoutConfig, BarwiseError> {
    validate_empty_space_triggers(&triggers)?;
    config.empty_space_triggers = triggers;
    Ok(config)
}

/// Returns an updated [`LayoutConfig`] with one global hotkey binding updated or inserted.
#[uniffi::export]
pub fn layout_set_hotkey(
    mut config: LayoutConfig,
    binding: HotkeyBinding,
) -> Result<LayoutConfig, BarwiseError> {
    if binding.enabled && binding.modifiers == 0 {
        return Err(BarwiseError::InvalidInput {
            message: "enabled global hotkey must include at least one modifier key".to_string(),
        });
    }
    if let Some(existing) = config
        .hotkeys
        .iter_mut()
        .find(|h| h.action == binding.action)
    {
        *existing = binding;
    } else {
        config.hotkeys.push(binding);
    }
    config.sort_canonical();
    Ok(config)
}

/// Returns an updated [`LayoutConfig`] with deduplicated custom Barwise Bar item order.
#[uniffi::export]
pub fn layout_set_barwise_bar_order(
    mut config: LayoutConfig,
    order: Vec<String>,
) -> Result<LayoutConfig, BarwiseError> {
    let mut deduped = Vec::with_capacity(order.len());
    for id in order {
        let trimmed = id.trim();
        if !trimmed.is_empty() && !deduped.iter().any(|existing| existing == trimmed) {
            deduped.push(trimmed.to_string());
        }
    }
    config.barwise_bar_order = deduped;
    Ok(config)
}

/// Atomically persists `config` as pretty JSON (`write tmp + fsync + rename + dir fsync`).
#[uniffi::export]
pub fn save_layout_config(path: String, mut config: LayoutConfig) -> Result<(), BarwiseError> {
    config.validate()?;
    config.sort_canonical();
    let target_path = PathBuf::from(&path);
    let payload = serde_json::to_vec_pretty(&config).map_err(|err| {
        BarwiseError::StatePersistence {
            message: format!("failed to serialize layout config JSON: {err}"),
        }
    })?;
    atomic_write_file(&target_path, &payload).map_err(|msg| BarwiseError::StatePersistence {
        message: msg,
    })
}

/// Loads `LayoutConfig` from `path`, returning [`LayoutConfig::default()`] if the file does not exist yet.
#[uniffi::export]
pub fn load_layout_config(path: String) -> Result<LayoutConfig, BarwiseError> {
    let target_path = Path::new(&path);
    if !target_path.exists() {
        return Ok(LayoutConfig::default());
    }
    let bytes = fs::read(target_path).map_err(|err| BarwiseError::StatePersistence {
        message: format!("failed to read layout config at '{path}': {err}"),
    })?;
    let mut config: LayoutConfig =
        serde_json::from_slice(&bytes).map_err(|err| BarwiseError::StatePersistence {
            message: format!("failed to parse layout config JSON at '{path}': {err}"),
        })?;
    config.validate()?;
    config.sort_canonical();
    Ok(config)
}

/// Shared atomic file writer (`create temp -> write -> fsync -> rename -> dir fsync`).
pub(crate) fn atomic_write_file(target_path: &Path, bytes: &[u8]) -> Result<(), String> {
    let parent = target_path.parent().ok_or_else(|| {
        format!(
            "cannot determine parent directory for '{}'",
            target_path.display()
        )
    })?;

    if !parent.as_os_str().is_empty() {
        fs::create_dir_all(parent).map_err(|err| {
            format!(
                "failed to create directory '{}': {err}",
                parent.display()
            )
        })?;
    }

    let file_name = target_path
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| format!("invalid file name in '{}'", target_path.display()))?;

    let seq = TMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let pid = std::process::id();
    let tmp_path = parent.join(format!(".{file_name}.tmp.{pid}.{seq}"));

    let write_result = (|| -> Result<(), String> {
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&tmp_path)
            .map_err(|err| {
                format!(
                    "failed to create temporary file '{}': {err}",
                    tmp_path.display()
                )
            })?;

        file.write_all(bytes).map_err(|err| {
            format!(
                "failed to write temporary file '{}': {err}",
                tmp_path.display()
            )
        })?;

        file.sync_all().map_err(|err| {
            format!(
                "failed to fsync temporary file '{}': {err}",
                tmp_path.display()
            )
        })?;
        Ok(())
    })();

    if let Err(err) = write_result {
        let _ = fs::remove_file(&tmp_path);
        return Err(err);
    }

    if let Err(err) = fs::rename(&tmp_path, target_path) {
        let _ = fs::remove_file(&tmp_path);
        return Err(format!(
            "failed to atomically rename '{}' to '{}': {err}",
            tmp_path.display(),
            target_path.display()
        ));
    }

    // Best-effort parent directory fsync for rename durability on APFS/POSIX.
    if !parent.as_os_str().is_empty() {
        if let Ok(dir) = File::open(parent) {
            let _ = dir.sync_all();
        }
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn protects_barwise_and_unhideable_system_anchors() {
        let mut config = LayoutConfig::default();
        let err = config
            .set_section(
                VisibilityTarget::App {
                    id: "com.barwise.app".to_string(),
                },
                Section::Hidden,
            )
            .expect_err("Barwise must be protected");
        assert!(matches!(err, BarwiseError::ProtectedTarget { .. }));

        assert!(is_protected_app_id(
            "file:///Applications/Barwise.app/Contents/MacOS/Barwise"
        ));
        assert!(is_protected_app_id("module:Clock"));
        assert!(is_protected_app_id("module:BentoBox-0"));
    }

    #[test]
    fn new_app_default_applies_to_apps_but_keeps_system_controls_visible() {
        let config = LayoutConfig {
            new_app_default: NewAppDefault::Hidden,
            ..LayoutConfig::default()
        };

        assert_eq!(
            config.effective_section(&VisibilityTarget::App {
                id: "com.new.app".to_string()
            }),
            Section::Hidden
        );
        assert_eq!(
            config.effective_section(&VisibilityTarget::SystemControl {
                control: SystemControlId::Wifi
            }),
            Section::Visible
        );
    }

    #[test]
    fn layout_config_atomic_save_and_load_round_trip() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("layout-state.json");
        let path_str = path.to_string_lossy().into_owned();

        let mut config = LayoutConfig {
            new_app_default: NewAppDefault::Hidden,
            auto_presentation_enabled: true,
            ..LayoutConfig::default()
        };
        config
            .set_section(
                VisibilityTarget::App {
                    id: "com.example.chat".to_string(),
                },
                Section::AlwaysHidden,
            )
            .expect("set section");
        config
            .set_show_while_frontmost(
                VisibilityTarget::App {
                    id: "com.example.chat".to_string(),
                },
                true,
            )
            .expect("set frontmost");
        config
            .set_display_reveal_mode("display-main".to_string(), RevealMode::InlineExpand)
            .expect("set display mode");

        save_layout_config(path_str.clone(), config.clone()).expect("save");
        let loaded = load_layout_config(path_str).expect("load");
        assert_eq!(loaded, config);
        assert_eq!(
            loaded.reveal_mode_for_display("display-main"),
            RevealMode::InlineExpand
        );
        assert_eq!(
            loaded.reveal_mode_for_display("display-unknown"),
            RevealMode::BarwiseBar
        );
    }

    #[test]
    fn load_rejects_unknown_future_schema_version() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("future.json");
        let config = LayoutConfig {
            schema_version: 99,
            ..LayoutConfig::default()
        };
        let bytes = serde_json::to_vec(&config).expect("serialize");
        fs::write(&path, bytes).expect("write");

        let err = load_layout_config(path.to_string_lossy().into_owned())
            .expect_err("future schema must fail");
        assert!(matches!(err, BarwiseError::StatePersistence { .. }));
    }

    #[test]
    fn loads_phase1_layout_json_backward_compatibly_with_phase2_defaults() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("phase1-legacy.json");
        let legacy_json = r#"{
            "schema_version": 1,
            "new_app_default": "Visible",
            "default_reveal_mode": "BarwiseBar",
            "per_display_reveal_modes": [],
            "rules": [],
            "auto_presentation_enabled": false,
            "auto_resync_on_stall": false
        }"#;
        fs::write(&path, legacy_json).expect("write");

        let loaded = load_layout_config(path.to_string_lossy().into_owned()).expect("load");
        assert_eq!(loaded.barwise_bar, BarwiseBarConfig::default());
        assert_eq!(loaded.empty_space_triggers, EmptySpaceTriggerConfig::default());
        assert!(!loaded.empty_space_triggers.click_enabled);
        assert!(!loaded.empty_space_triggers.hover_enabled);
        assert_eq!(loaded.hotkeys.len(), 4);
    }

    #[test]
    fn clear_display_reveal_mode_and_reset_layout_rules() {
        let mut cfg = default_layout_config();
        cfg = layout_set_section(
            cfg,
            VisibilityTarget::App {
                id: "com.example.tool".to_string(),
            },
            Section::Hidden,
        )
        .expect("set section");
        cfg.new_app_default = NewAppDefault::Hidden;
        cfg = layout_set_display_reveal_mode(cfg, "display-2".to_string(), RevealMode::InlineExpand)
            .expect("set display mode");
        cfg = layout_set_barwise_bar_order(cfg, vec!["app:com.example.tool#0".to_string()])
            .expect("set bar order");

        let cleared = layout_clear_display_reveal_mode(cfg.clone(), "display-2".to_string());
        assert!(cleared.per_display_reveal_modes.is_empty());
        assert_eq!(cleared.reveal_mode_for_display("display-2"), RevealMode::BarwiseBar);

        let reset = layout_reset_rules_to_default(cfg);
        assert!(reset.rules.is_empty());
        assert_eq!(reset.new_app_default, NewAppDefault::Visible);
        assert!(reset.barwise_bar_order.is_empty());
        // Per-display reveal modes and hotkeys are preserved on rule reset.
        assert_eq!(reset.per_display_reveal_modes.len(), 1);
        assert_eq!(reset.hotkeys.len(), 4);
    }
}
