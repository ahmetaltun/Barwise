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
use crate::spacing::{BarwiseBarSpacingMode, MenuBarSpacingConfig};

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
    Battery,
    UserSwitcher,
    Timer,
    TimeMachine,
    Vpn,
    AccessibilityShortcuts,
    Hearing,
    KeyboardBrightness,
    VoiceControl,
    Weather,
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
            Self::Battery,
            Self::UserSwitcher,
            Self::Timer,
            Self::TimeMachine,
            Self::Vpn,
            Self::AccessibilityShortcuts,
            Self::Hearing,
            Self::KeyboardBrightness,
            Self::VoiceControl,
            Self::Weather,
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
            Self::Battery => "Battery",
            Self::UserSwitcher => "UserSwitcher",
            Self::Timer => "Timer",
            Self::TimeMachine => "TimeMachine",
            Self::Vpn => "VPN",
            Self::AccessibilityShortcuts => "AccessibilityShortcuts",
            Self::Hearing => "Hearing",
            Self::KeyboardBrightness => "KeyboardBrightness",
            Self::VoiceControl => "VoiceControl",
            Self::Weather => "Weather",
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
            Self::Battery => ("Battery", "com.apple.controlcenter", "Battery", true),
            Self::UserSwitcher => (
                "Fast User Switching",
                "com.apple.controlcenter",
                "UserSwitcher",
                true,
            ),
            Self::Timer => ("Timer", "com.apple.controlcenter", "Timer", true),
            Self::TimeMachine => ("Time Machine", "com.apple.controlcenter", "TimeMachine", true),
            Self::Vpn => ("VPN", "com.apple.controlcenter", "VPN", true),
            Self::AccessibilityShortcuts => (
                "Accessibility Shortcuts",
                "com.apple.controlcenter",
                "AccessibilityShortcuts",
                true,
            ),
            Self::Hearing => ("Hearing", "com.apple.controlcenter", "Hearing", true),
            Self::KeyboardBrightness => (
                "Keyboard Brightness",
                "com.apple.controlcenter",
                "KeyboardBrightness",
                true,
            ),
            Self::VoiceControl => (
                "Voice Control",
                "com.apple.controlcenter",
                "VoiceControl",
                true,
            ),
            Self::Weather => ("Weather", "com.apple.controlcenter", "Weather", true),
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
    "com.apple.MenuBarAgent",
    "MenuBarAgent",
    "com.apple.systemuiserver.clock",
    "com.apple.accessibility.AXVisualSupportAgent",
    "AXVisualSupportAgent",
    "status:com.apple.accessibility.AXVisualSupportAgent::Item-0",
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

fn is_macos27_3_system_indicator_id(id: &str) -> bool {
    let trimmed = id.trim();
    trimmed == "com.apple.accessibility.AXVisualSupportAgent"
        || trimmed == "AXVisualSupportAgent"
        || trimmed.starts_with("status:com.apple.accessibility.AXVisualSupportAgent::")
        || trimmed.ends_with("/AXVisualSupportAgent.app/Contents/MacOS/AXVisualSupportAgent")
}

/// Returns `true` if an app bundle ID / binary path belongs to Barwise itself
/// or an unhideable macOS system anchor (Clock, Control Center, AXVisualSupportAgent).
#[uniffi::export]
pub fn is_protected_app_id(id: &str) -> bool {
    let trimmed = id.trim();
    if PROTECTED_IDENTIFIERS.contains(&trimmed) || is_macos27_3_system_indicator_id(trimmed) {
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

/// Default horizontal inner padding (in points) for the floating Barwise Bar panel.
pub const DEFAULT_BARWISE_BAR_HORIZONTAL_PADDING_PT: u32 = 12;
/// Default vertical inner padding (in points) for the floating Barwise Bar panel.
pub const DEFAULT_BARWISE_BAR_VERTICAL_PADDING_PT: u32 = 6;
/// Maximum number of passive visual separators allowed across both menu bars.
pub const MAX_SEPARATORS: usize = 12;
/// Minimum horizontal width (in points) for a passive visual separator.
pub const MIN_SEPARATOR_WIDTH_PT: u32 = 4;
/// Maximum horizontal width (in points) for a passive visual separator.
pub const MAX_SEPARATOR_WIDTH_PT: u32 = 64;
/// Minimum opacity percentage for a visible separator glyph.
pub const MIN_SEPARATOR_OPACITY_PERCENT: u32 = 10;
/// Maximum opacity percentage for a visible separator glyph.
pub const MAX_SEPARATOR_OPACITY_PERCENT: u32 = 100;
/// Default opacity percentage for newly created separators.
pub const DEFAULT_SEPARATOR_OPACITY_PERCENT: u32 = 40;
/// Minimum left or right padding space (in points) around a visible separator (`Hairline`/`Dot`/`Slash`).
pub const MIN_SEPARATOR_SIDE_SPACE_PT: u32 = 2;
/// Maximum left or right padding space (in points) around a passive separator.
pub const MAX_SEPARATOR_SIDE_SPACE_PT: u32 = 32;
/// Default left/right padding space (in points) for newly created or migrated visible separators.
pub const DEFAULT_SEPARATOR_SIDE_SPACE_PT: u32 = 8;
/// Maximum character length for a user-assigned separator display name.
pub const MAX_SEPARATOR_NAME_LEN: usize = 40;
/// Stable `NSStatusItem.autosaveName` prefix for top menu bar passive separators.
pub const SEPARATOR_AUTOSAVE_PREFIX: &str = "barwise-sep-";
/// Stable item ID prefix used inside `barwise_bar_order` for Barwise Bar separators.
pub const SEPARATOR_BARWISE_BAR_ID_PREFIX: &str = "sep:";

/// Visual rendering style for a passive menu bar separator.
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize, uniffi::Enum,
)]
pub enum SeparatorStyle {
    /// Subtle vertical rounded bar (`|`).
    Hairline,
    /// Small centered circular dot (`•`).
    Dot,
    /// Invisible fixed-width horizontal gap (` `).
    BlankSpacer,
    /// Subtle angled diagonal slash (`/`).
    Slash,
}

/// Which menu bar hosts a passive visual separator.
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize, uniffi::Enum,
)]
pub enum SeparatorLocation {
    /// Native passive `NSStatusItem` on the top macOS 27 menu bar.
    TopMenuBar,
    /// Passive divider tile inside the floating Barwise Bar.
    BarwiseBar,
}

fn default_separator_side_space_pt_serde() -> u32 {
    DEFAULT_SEPARATOR_SIDE_SPACE_PT
}

/// A passive, visual-only separator owned and managed by Barwise inside the Layout Editor.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Record)]
pub struct MenuBarSeparator {
    pub id: String,
    #[serde(default)]
    pub name: String,
    pub style: SeparatorStyle,
    pub location: SeparatorLocation,
    pub width_pt: u32,
    pub opacity_percent: u32,
    #[serde(default = "default_separator_side_space_pt_serde")]
    pub leading_space_pt: u32,
    #[serde(default = "default_separator_side_space_pt_serde")]
    pub trailing_space_pt: u32,
}

impl MenuBarSeparator {
    /// Stable `NSStatusItem.autosaveName` used on the top menu bar.
    pub fn autosave_name(&self) -> String {
        format!("{SEPARATOR_AUTOSAVE_PREFIX}{}", self.id)
    }

    /// Stable ID used inside `LayoutConfig.barwise_bar_order` for Barwise Bar separators.
    pub fn barwise_bar_item_id(&self) -> String {
        format!("{SEPARATOR_BARWISE_BAR_ID_PREFIX}{}", self.id)
    }

    /// Short human-readable badge derived from `id` (e.g. `"s1"` -> `"#1"`).
    pub fn short_badge(&self) -> String {
        if let Some(num) = self.id.strip_prefix('s') {
            if !num.is_empty() && num.bytes().all(|b| b.is_ascii_digit()) {
                return format!("#{num}");
            }
        }
        format!("#{}", self.id)
    }

    /// Human-readable label for Layout Editor chips and rows (falls back to `"Separator #1"`).
    pub fn display_name(&self) -> String {
        let trimmed = self.name.trim();
        if !trimmed.is_empty() {
            return trimmed.to_string();
        }
        format!("Separator {}", self.short_badge())
    }

    /// Intrinsic glyph box width (excluding user-configured left/right spacing).
    pub fn core_width_pt(&self) -> u32 {
        match self.style {
            SeparatorStyle::Hairline => 4,
            SeparatorStyle::Dot => 6,
            SeparatorStyle::Slash => 8,
            SeparatorStyle::BlankSpacer => self.width_pt,
        }
    }

    /// Total horizontal footprint in points (`leading_space_pt + core_width_pt + trailing_space_pt`).
    pub fn total_width_pt(&self) -> u32 {
        self.leading_space_pt
            .saturating_add(self.core_width_pt())
            .saturating_add(self.trailing_space_pt)
    }

    /// Upgrades legacy `0 pt` side-spacing values on visible separators to `DEFAULT_SEPARATOR_SIDE_SPACE_PT`.
    pub fn normalize_legacy_defaults(&mut self) {
        self.name = self.name.trim().to_string();
        if self.style == SeparatorStyle::BlankSpacer {
            if self.width_pt < MIN_SEPARATOR_WIDTH_PT {
                self.width_pt = default_separator_width_pt(SeparatorStyle::BlankSpacer);
            }
        } else {
            if self.leading_space_pt < MIN_SEPARATOR_SIDE_SPACE_PT {
                self.leading_space_pt = DEFAULT_SEPARATOR_SIDE_SPACE_PT;
            }
            if self.trailing_space_pt < MIN_SEPARATOR_SIDE_SPACE_PT {
                self.trailing_space_pt = DEFAULT_SEPARATOR_SIDE_SPACE_PT;
            }
        }
    }
}

/// Returns the short visual badge for a separator ID (e.g. `"s1"` -> `"#1"`).
#[uniffi::export]
pub fn separator_short_badge(id: String) -> String {
    if let Some(num) = id.strip_prefix('s') {
        if !num.is_empty() && num.bytes().all(|b| b.is_ascii_digit()) {
            return format!("#{num}");
        }
    }
    format!("#{id}")
}

/// Returns the human-readable display name for a [`MenuBarSeparator`].
#[uniffi::export]
pub fn separator_display_name(separator: MenuBarSeparator) -> String {
    separator.display_name()
}

/// Returns the default side padding (in points) for visible separators (`Hairline`/`Dot`/`Slash`).
#[uniffi::export]
pub fn default_separator_side_space_pt() -> u32 {
    DEFAULT_SEPARATOR_SIDE_SPACE_PT
}

/// Returns the minimum side padding (in points) for visible separators (`Hairline`/`Dot`/`Slash`).
#[uniffi::export]
pub fn min_separator_side_space_pt() -> u32 {
    MIN_SEPARATOR_SIDE_SPACE_PT
}

/// Returns the stable `NSStatusItem.autosaveName` for a separator ID.
#[uniffi::export]
pub fn separator_autosave_name(id: String) -> String {
    format!("{SEPARATOR_AUTOSAVE_PREFIX}{id}")
}

/// Returns the stable `barwise_bar_order` ID for a Barwise Bar separator.
#[uniffi::export]
pub fn separator_barwise_bar_item_id(id: String) -> String {
    format!("{SEPARATOR_BARWISE_BAR_ID_PREFIX}{id}")
}

/// Returns the intrinsic glyph box width (excluding left/right padding) for a [`MenuBarSeparator`].
#[uniffi::export]
pub fn separator_core_width_pt(separator: MenuBarSeparator) -> u32 {
    separator.core_width_pt()
}

/// Returns the total horizontal footprint (in points) for a [`MenuBarSeparator`].
#[uniffi::export]
pub fn separator_total_width_pt(separator: MenuBarSeparator) -> u32 {
    separator.total_width_pt()
}

/// Returns the recommended default horizontal width (in points) for a [`SeparatorStyle`].
#[uniffi::export]
pub fn default_separator_width_pt(style: SeparatorStyle) -> u32 {
    match style {
        SeparatorStyle::Hairline => 4,
        SeparatorStyle::Dot => 6,
        SeparatorStyle::BlankSpacer => 18,
        SeparatorStyle::Slash => 8,
    }
}

fn default_barwise_bar_horizontal_padding_pt() -> u32 {
    DEFAULT_BARWISE_BAR_HORIZONTAL_PADDING_PT
}

fn default_barwise_bar_vertical_padding_pt() -> u32 {
    DEFAULT_BARWISE_BAR_VERTICAL_PADDING_PT
}

fn default_barwise_bar_spacing_mode() -> BarwiseBarSpacingMode {
    BarwiseBarSpacingMode::MatchMenuBar
}

/// Barwise Bar visual density, padding, positioning, hover, and auto-hide configuration (`2.1`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct BarwiseBarConfig {
    pub position: BarwiseBarPosition,
    pub icon_size_pt: u32,
    pub item_spacing_pt: u32,
    #[serde(default = "default_barwise_bar_horizontal_padding_pt")]
    pub horizontal_padding_pt: u32,
    #[serde(default = "default_barwise_bar_vertical_padding_pt")]
    pub vertical_padding_pt: u32,
    pub show_labels: bool,
    pub auto_hide: AutoHideStrategy,
    pub auto_hide_delay_ms: u64,
    pub hover_anchor_to_reveal: bool,
    pub hover_delay_ms: u64,
    #[serde(default = "default_barwise_bar_spacing_mode")]
    pub spacing_mode: BarwiseBarSpacingMode,
    #[serde(default)]
    pub independent_spacing: MenuBarSpacingConfig,
}

impl Default for BarwiseBarConfig {
    fn default() -> Self {
        Self {
            position: BarwiseBarPosition::UnderIcon,
            icon_size_pt: 22,
            item_spacing_pt: 8,
            horizontal_padding_pt: DEFAULT_BARWISE_BAR_HORIZONTAL_PADDING_PT,
            vertical_padding_pt: DEFAULT_BARWISE_BAR_VERTICAL_PADDING_PT,
            show_labels: false,
            auto_hide: AutoHideStrategy::OutsideClickOrEscape,
            auto_hide_delay_ms: 400,
            hover_anchor_to_reveal: false,
            hover_delay_ms: 200,
            spacing_mode: BarwiseBarSpacingMode::MatchMenuBar,
            independent_spacing: MenuBarSpacingConfig::default(),
        }
    }
}

/// Independent opt-in Empty Menu Bar Space hover/click reveal triggers (`B6` / `ADR-007`).
///
/// Both reveal toggles default strictly to `false` (empty-space right-click / Control+click menu
/// is always enabled when Accessibility is granted).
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

/// Returns default [`EmptySpaceTriggerConfig`] (both opt-in reveal triggers OFF).
#[uniffi::export]
pub fn default_empty_space_trigger_config() -> EmptySpaceTriggerConfig {
    EmptySpaceTriggerConfig::default()
}

fn default_command_drag_to_drawer_enabled() -> bool {
    true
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
    /// Opt-out toggle for two-way `⌘`-drag direct-to-drawer (`A5`).
    /// Defaults to `true`; disabling alongside empty-space & hover triggers allows
    /// Barwise to release its passive `CGEventTap` completely on macOS 27.3+.
    #[serde(default = "default_command_drag_to_drawer_enabled")]
    pub command_drag_to_drawer_enabled: bool,
    #[serde(default = "default_hotkey_bindings")]
    pub hotkeys: Vec<HotkeyBinding>,
    /// User-customized left-to-right ordering of item IDs inside the Barwise Bar.
    #[serde(default)]
    pub barwise_bar_order: Vec<String>,
    /// Passive visual separators rendered on the top menu bar and/or inside the Barwise Bar.
    #[serde(default)]
    pub separators: Vec<MenuBarSeparator>,
    /// Horizontal (left/right) top menu bar status item spacing configuration.
    #[serde(default)]
    pub menu_bar_spacing: MenuBarSpacingConfig,
    /// Hides Barwise's own menu bar anchor icon when `true`.
    /// Defaults to `false` so fresh installs always display the icon in the menu bar;
    /// users can still access Barwise via empty-space right-click or by reopening the app.
    #[serde(default)]
    pub hide_menu_bar_icon: bool,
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
            command_drag_to_drawer_enabled: default_command_drag_to_drawer_enabled(),
            hotkeys: default_hotkey_bindings(),
            barwise_bar_order: Vec::new(),
            separators: Vec::new(),
            menu_bar_spacing: MenuBarSpacingConfig::default(),
            hide_menu_bar_icon: false,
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

    /// Normalizes legacy persisted separator fields (e.g. upgrading pre-spacing `0 pt` values to defaults).
    pub fn normalize_separators(&mut self) {
        for sep in &mut self.separators {
            sep.normalize_legacy_defaults();
        }
    }

    /// Migrates pre-27.3 persisted configs that captured `AXVisualSupportAgent` before it was
    /// classified as a permanently protected macOS 27.3+ system indicator (`M-029`), preserving
    /// all other user rules, separators, hotkeys, and spacing settings intact.
    pub fn normalize_protected_system_rules(&mut self) {
        self.rules.retain(|rule| match &rule.target {
            VisibilityTarget::App { id } => !is_macos27_3_system_indicator_id(id),
            VisibilityTarget::SystemControl { .. } => true,
        });
        self.barwise_bar_order.retain(|item_id| {
            !item_id.starts_with("app:com.apple.accessibility.AXVisualSupportAgent")
                && !item_id.starts_with("app:AXVisualSupportAgent")
        });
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
        validate_hotkeys(&self.hotkeys)?;
        validate_separators(&self.separators)?;
        self.menu_bar_spacing.validate()?;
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
    if cfg.item_spacing_pt > 32 {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "Barwise Bar item_spacing_pt ({}) must be between 0 and 32 pt",
                cfg.item_spacing_pt
            ),
        });
    }
    cfg.independent_spacing.validate()?;
    if cfg.horizontal_padding_pt > 32 {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "Barwise Bar horizontal_padding_pt ({}) must be between 0 and 32 pt",
                cfg.horizontal_padding_pt
            ),
        });
    }
    if cfg.vertical_padding_pt > 24 {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "Barwise Bar vertical_padding_pt ({}) must be between 0 and 24 pt",
                cfg.vertical_padding_pt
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

fn hotkey_action_display_name(action: HotkeyAction) -> &'static str {
    match action {
        HotkeyAction::ToggleReveal => "Toggle Barwise Bar / Reveal",
        HotkeyAction::ToggleRevealAlwaysHidden => "Reveal + Always Hidden",
        HotkeyAction::QuickSearch => "Quick Keyboard Search",
        HotkeyAction::TogglePresentationMode => "Toggle Presentation Mode",
    }
}

fn validate_hotkeys(hotkeys: &[HotkeyBinding]) -> Result<(), BarwiseError> {
    for (idx, binding) in hotkeys.iter().enumerate() {
        if binding.enabled && binding.modifiers == 0 {
            return Err(BarwiseError::InvalidInput {
                message: format!(
                    "Enabled shortcut for '{}' must include at least one modifier key (⌃, ⌥, ⇧, or ⌘).",
                    hotkey_action_display_name(binding.action)
                ),
            });
        }
        if !binding.enabled {
            continue;
        }
        if let Some(conflict) = hotkeys[..idx].iter().find(|prev| {
            prev.enabled
                && prev.action != binding.action
                && prev.key_code == binding.key_code
                && prev.modifiers == binding.modifiers
        }) {
            let label = if !binding.display_label.trim().is_empty() {
                binding.display_label.trim()
            } else {
                "selected shortcut"
            };
            return Err(BarwiseError::InvalidInput {
                message: format!(
                    "Shortcut {label} is already assigned to '{}'. Choose a different shortcut for '{}'.",
                    hotkey_action_display_name(conflict.action),
                    hotkey_action_display_name(binding.action),
                ),
            });
        }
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

fn validate_separator(separator: &MenuBarSeparator) -> Result<(), BarwiseError> {
    let trimmed = separator.id.trim();
    if trimmed.is_empty() || trimmed != separator.id || trimmed.len() > 64 {
        return Err(BarwiseError::InvalidInput {
            message: "separator id must be 1..=64 non-whitespace characters".to_string(),
        });
    }
    if !trimmed
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "separator id '{}' may only contain ASCII letters, digits, '-' or '_'",
                separator.id
            ),
        });
    }
    if separator.name.trim().chars().count() > MAX_SEPARATOR_NAME_LEN {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "separator name must be at most {MAX_SEPARATOR_NAME_LEN} characters"
            ),
        });
    }
    if !(MIN_SEPARATOR_WIDTH_PT..=MAX_SEPARATOR_WIDTH_PT).contains(&separator.width_pt) {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "separator width_pt ({}) must be between {} and {} pt",
                separator.width_pt, MIN_SEPARATOR_WIDTH_PT, MAX_SEPARATOR_WIDTH_PT
            ),
        });
    }
    if !(MIN_SEPARATOR_OPACITY_PERCENT..=MAX_SEPARATOR_OPACITY_PERCENT)
        .contains(&separator.opacity_percent)
    {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "separator opacity_percent ({}) must be between {} and {}",
                separator.opacity_percent,
                MIN_SEPARATOR_OPACITY_PERCENT,
                MAX_SEPARATOR_OPACITY_PERCENT
            ),
        });
    }
    let min_side = if separator.style == SeparatorStyle::BlankSpacer {
        0
    } else {
        MIN_SEPARATOR_SIDE_SPACE_PT
    };
    if !(min_side..=MAX_SEPARATOR_SIDE_SPACE_PT).contains(&separator.leading_space_pt) {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "separator leading_space_pt ({}) must be between {} and {} pt",
                separator.leading_space_pt, min_side, MAX_SEPARATOR_SIDE_SPACE_PT
            ),
        });
    }
    if !(min_side..=MAX_SEPARATOR_SIDE_SPACE_PT).contains(&separator.trailing_space_pt) {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "separator trailing_space_pt ({}) must be between {} and {} pt",
                separator.trailing_space_pt, min_side, MAX_SEPARATOR_SIDE_SPACE_PT
            ),
        });
    }
    Ok(())
}

fn validate_separators(separators: &[MenuBarSeparator]) -> Result<(), BarwiseError> {
    if separators.len() > MAX_SEPARATORS {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "at most {MAX_SEPARATORS} passive visual separators are allowed (found {})",
                separators.len()
            ),
        });
    }
    for (idx, sep) in separators.iter().enumerate() {
        validate_separator(sep)?;
        if separators[..idx].iter().any(|prev| prev.id == sep.id) {
            return Err(BarwiseError::InvalidInput {
                message: format!("duplicate separator id '{}'", sep.id),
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

/// Returns an updated [`LayoutConfig`] with validated horizontal top menu bar item spacing.
#[uniffi::export]
pub fn layout_update_menu_bar_spacing(
    mut config: LayoutConfig,
    menu_bar_spacing: MenuBarSpacingConfig,
) -> Result<LayoutConfig, BarwiseError> {
    menu_bar_spacing.validate()?;
    config.menu_bar_spacing = menu_bar_spacing;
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
            message: format!(
                "Enabled shortcut for '{}' must include at least one modifier key (⌃, ⌥, ⇧, or ⌘).",
                hotkey_action_display_name(binding.action)
            ),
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
    validate_hotkeys(&config.hotkeys)?;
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

/// Adds a new passive visual separator to `config`, enforcing uniqueness and the max cap.
#[uniffi::export]
pub fn layout_add_separator(
    mut config: LayoutConfig,
    separator: MenuBarSeparator,
) -> Result<LayoutConfig, BarwiseError> {
    validate_separator(&separator)?;
    if config.separators.len() >= MAX_SEPARATORS {
        return Err(BarwiseError::InvalidInput {
            message: format!(
                "maximum of {MAX_SEPARATORS} visual separators reached; remove an existing separator first"
            ),
        });
    }
    if config.separators.iter().any(|s| s.id == separator.id) {
        return Err(BarwiseError::InvalidInput {
            message: format!("a separator with id '{}' already exists", separator.id),
        });
    }
    if separator.location == SeparatorLocation::BarwiseBar && !config.barwise_bar_order.is_empty() {
        let order_id = separator.barwise_bar_item_id();
        if !config.barwise_bar_order.contains(&order_id) {
            config.barwise_bar_order.push(order_id);
        }
    }
    config.separators.push(separator);
    Ok(config)
}

/// Updates an existing passive visual separator by `id`.
#[uniffi::export]
pub fn layout_update_separator(
    mut config: LayoutConfig,
    separator: MenuBarSeparator,
) -> Result<LayoutConfig, BarwiseError> {
    validate_separator(&separator)?;
    let Some(existing) = config
        .separators
        .iter_mut()
        .find(|s| s.id == separator.id)
    else {
        return Err(BarwiseError::EntryNotFound {
            target: separator.id.clone(),
            message: format!("separator '{}' does not exist", separator.id),
        });
    };
    let prev_location = existing.location;
    *existing = separator.clone();

    let order_id = separator.barwise_bar_item_id();
    if prev_location != separator.location {
        match separator.location {
            SeparatorLocation::TopMenuBar => {
                config.barwise_bar_order.retain(|id| id != &order_id);
            }
            SeparatorLocation::BarwiseBar => {
                if !config.barwise_bar_order.is_empty()
                    && !config.barwise_bar_order.contains(&order_id)
                {
                    config.barwise_bar_order.push(order_id);
                }
            }
        }
    }
    Ok(config)
}

/// Removes a passive visual separator by `id` and cleans up any Barwise Bar order reference.
#[uniffi::export]
pub fn layout_remove_separator(
    mut config: LayoutConfig,
    separator_id: String,
) -> Result<LayoutConfig, BarwiseError> {
    let before = config.separators.len();
    config.separators.retain(|s| s.id != separator_id);
    if config.separators.len() == before {
        return Err(BarwiseError::EntryNotFound {
            target: separator_id.clone(),
            message: format!("separator '{separator_id}' does not exist"),
        });
    }
    let order_id = separator_barwise_bar_item_id(separator_id);
    config.barwise_bar_order.retain(|id| id != &order_id);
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
    config.normalize_separators();
    config.normalize_protected_system_rules();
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
        assert!(is_protected_app_id("com.apple.accessibility.AXVisualSupportAgent"));
        assert!(is_protected_app_id(
            "status:com.apple.accessibility.AXVisualSupportAgent::Item-0"
        ));
        assert!(is_protected_app_id(
            "file:///System/Library/PrivateFrameworks/UniversalAccess.framework/Versions/A/Resources/AXVisualSupportAgent.app/Contents/MacOS/AXVisualSupportAgent"
        ));

        let ax_err = config
            .set_section(
                VisibilityTarget::App {
                    id: "com.apple.accessibility.AXVisualSupportAgent".to_string(),
                },
                Section::Hidden,
            )
            .expect_err("macOS 27.3 AXVisualSupportAgent must be protected");
        assert!(matches!(ax_err, BarwiseError::ProtectedTarget { .. }));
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
            hide_menu_bar_icon: true,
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
        assert!(loaded.command_drag_to_drawer_enabled);
        assert!(!loaded.hide_menu_bar_icon);
        assert_eq!(loaded.hotkeys.len(), 4);
    }

    #[test]
    fn loads_legacy_config_by_migrating_ax_visual_support_agent_hidden_rule() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("legacy-273-ax.json");
        let legacy_json = r#"{
            "schema_version": 1,
            "new_app_default": "Visible",
            "default_reveal_mode": "BarwiseBar",
            "per_display_reveal_modes": [],
            "rules": [
                {
                    "target": { "App": { "id": "com.apple.accessibility.AXVisualSupportAgent" } },
                    "section": "Hidden",
                    "show_while_frontmost": false
                },
                {
                    "target": { "App": { "id": "com.barwise.fakeitems" } },
                    "section": "Hidden",
                    "show_while_frontmost": false
                }
            ],
            "auto_presentation_enabled": false,
            "auto_resync_on_stall": false,
            "barwise_bar_order": [
                "app:com.apple.accessibility.AXVisualSupportAgent",
                "app:com.barwise.fakeitems::0"
            ]
        }"#;
        fs::write(&path, legacy_json).expect("write");

        let loaded = load_layout_config(path.to_string_lossy().into_owned()).expect("migrate and load");
        assert_eq!(loaded.rules.len(), 1);
        assert_eq!(
            loaded.rules[0].target,
            VisibilityTarget::App {
                id: "com.barwise.fakeitems".to_string()
            }
        );
        assert_eq!(loaded.barwise_bar_order, vec!["app:com.barwise.fakeitems::0"]);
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

    #[test]
    fn barwise_bar_padding_defaults_validate_and_load_backward_compatibly() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("legacy-no-padding.json");
        let legacy_json = r#"{
            "schema_version": 1,
            "new_app_default": "Visible",
            "default_reveal_mode": "BarwiseBar",
            "per_display_reveal_modes": [],
            "rules": [],
            "auto_presentation_enabled": false,
            "auto_resync_on_stall": false,
            "barwise_bar": {
                "position": "UnderIcon",
                "icon_size_pt": 24,
                "item_spacing_pt": 10,
                "show_labels": true,
                "auto_hide": "OutsideClickOrEscape",
                "auto_hide_delay_ms": 400,
                "hover_anchor_to_reveal": false,
                "hover_delay_ms": 200
            }
        }"#;
        fs::write(&path, legacy_json).expect("write");

        let loaded = load_layout_config(path.to_string_lossy().into_owned()).expect("load");
        assert_eq!(
            loaded.barwise_bar.horizontal_padding_pt,
            DEFAULT_BARWISE_BAR_HORIZONTAL_PADDING_PT
        );
        assert_eq!(
            loaded.barwise_bar.vertical_padding_pt,
            DEFAULT_BARWISE_BAR_VERTICAL_PADDING_PT
        );

        let mut custom = loaded.barwise_bar.clone();
        custom.horizontal_padding_pt = 0;
        custom.vertical_padding_pt = 0;
        let updated = layout_update_barwise_bar(loaded.clone(), custom).expect("0 pt padding valid");
        assert_eq!(updated.barwise_bar.horizontal_padding_pt, 0);
        assert_eq!(updated.barwise_bar.vertical_padding_pt, 0);

        let mut too_wide = loaded.barwise_bar.clone();
        too_wide.horizontal_padding_pt = 33;
        assert!(matches!(
            layout_update_barwise_bar(loaded.clone(), too_wide),
            Err(BarwiseError::InvalidInput { .. })
        ));

        let mut too_tall = loaded.barwise_bar.clone();
        too_tall.vertical_padding_pt = 25;
        assert!(matches!(
            layout_update_barwise_bar(loaded, too_tall),
            Err(BarwiseError::InvalidInput { .. })
        ));
    }

    #[test]
    fn separators_crud_validation_and_persistence_round_trip() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("layout-with-separators.json");

        let mut cfg = default_layout_config();
        cfg = layout_set_barwise_bar_order(cfg, vec!["app:com.example.a#0".to_string()])
            .expect("set order");

        let top_sep = MenuBarSeparator {
            id: "top-1".to_string(),
            name: "Work Divider".to_string(),
            style: SeparatorStyle::Hairline,
            location: SeparatorLocation::TopMenuBar,
            width_pt: default_separator_width_pt(SeparatorStyle::Hairline),
            opacity_percent: DEFAULT_SEPARATOR_OPACITY_PERCENT,
            leading_space_pt: 6,
            trailing_space_pt: 12,
        };
        let bar_sep = MenuBarSeparator {
            id: "bar-1".to_string(),
            name: String::new(),
            style: SeparatorStyle::BlankSpacer,
            location: SeparatorLocation::BarwiseBar,
            width_pt: default_separator_width_pt(SeparatorStyle::BlankSpacer),
            opacity_percent: 40,
            leading_space_pt: 0,
            trailing_space_pt: 0,
        };
        assert_eq!(separator_display_name(top_sep.clone()), "Work Divider");
        assert_eq!(separator_display_name(bar_sep.clone()), "Separator #bar-1");
        assert_eq!(separator_short_badge("s2".to_string()), "#2");
        assert_eq!(separator_core_width_pt(top_sep.clone()), 4);
        assert_eq!(separator_total_width_pt(top_sep.clone()), 22);
        assert_eq!(separator_total_width_pt(bar_sep.clone()), 18);

        cfg = layout_add_separator(cfg, top_sep.clone()).expect("add top sep");
        cfg = layout_add_separator(cfg, bar_sep.clone()).expect("add bar sep");
        assert_eq!(cfg.separators.len(), 2);
        assert_eq!(
            cfg.barwise_bar_order,
            vec!["app:com.example.a#0".to_string(), "sep:bar-1".to_string()]
        );
        assert_eq!(separator_autosave_name("top-1".to_string()), "barwise-sep-top-1");

        // Reject duplicate ID
        assert!(matches!(
            layout_add_separator(cfg.clone(), top_sep.clone()),
            Err(BarwiseError::InvalidInput { .. })
        ));

        // Reject invalid characters in ID (e.g. "::" or space)
        let bad_id = MenuBarSeparator {
            id: "bad::id".to_string(),
            ..top_sep.clone()
        };
        assert!(matches!(
            layout_add_separator(cfg.clone(), bad_id),
            Err(BarwiseError::InvalidInput { .. })
        ));

        // Reject out-of-range width and opacity
        let bad_width = MenuBarSeparator {
            id: "w-bad".to_string(),
            width_pt: 2,
            ..top_sep.clone()
        };
        assert!(matches!(
            layout_add_separator(cfg.clone(), bad_width),
            Err(BarwiseError::InvalidInput { .. })
        ));
        let bad_opacity = MenuBarSeparator {
            id: "o-bad".to_string(),
            opacity_percent: 5,
            ..top_sep.clone()
        };
        assert!(matches!(
            layout_add_separator(cfg.clone(), bad_opacity),
            Err(BarwiseError::InvalidInput { .. })
        ));
        let bad_leading = MenuBarSeparator {
            id: "l-bad".to_string(),
            leading_space_pt: MAX_SEPARATOR_SIDE_SPACE_PT + 1,
            ..top_sep.clone()
        };
        assert!(matches!(
            layout_add_separator(cfg.clone(), bad_leading),
            Err(BarwiseError::InvalidInput { .. })
        ));
        let zero_leading = MenuBarSeparator {
            id: "l-zero".to_string(),
            leading_space_pt: 0,
            ..top_sep.clone()
        };
        assert!(matches!(
            layout_add_separator(cfg.clone(), zero_leading),
            Err(BarwiseError::InvalidInput { .. })
        ));
        let bad_trailing = MenuBarSeparator {
            id: "r-bad".to_string(),
            trailing_space_pt: MAX_SEPARATOR_SIDE_SPACE_PT + 1,
            ..top_sep.clone()
        };
        assert!(matches!(
            layout_add_separator(cfg.clone(), bad_trailing),
            Err(BarwiseError::InvalidInput { .. })
        ));

        // Update location BarwiseBar -> TopMenuBar removes from barwise_bar_order
        let moved_sep = MenuBarSeparator {
            style: SeparatorStyle::Slash,
            location: SeparatorLocation::TopMenuBar,
            width_pt: 8,
            leading_space_pt: DEFAULT_SEPARATOR_SIDE_SPACE_PT,
            trailing_space_pt: DEFAULT_SEPARATOR_SIDE_SPACE_PT,
            ..bar_sep
        };
        cfg = layout_update_separator(cfg, moved_sep).expect("update sep");
        assert_eq!(cfg.barwise_bar_order, vec!["app:com.example.a#0".to_string()]);

        // Persist and reload cleanly
        save_layout_config(path.to_string_lossy().into_owned(), cfg.clone()).expect("save");
        let loaded = load_layout_config(path.to_string_lossy().into_owned()).expect("load");
        assert_eq!(loaded.separators, cfg.separators);

        // Enforce MAX_SEPARATORS cap
        let mut capped = default_layout_config();
        for idx in 0..MAX_SEPARATORS {
            capped = layout_add_separator(
                capped,
                MenuBarSeparator {
                    id: format!("sep-{idx}"),
                    name: format!("Separator {}", idx + 1),
                    style: SeparatorStyle::Dot,
                    location: SeparatorLocation::TopMenuBar,
                    width_pt: 6,
                    opacity_percent: 45,
                    leading_space_pt: 4,
                    trailing_space_pt: 4,
                },
            )
            .expect("add within cap");
        }
        assert!(matches!(
            layout_add_separator(
                capped,
                MenuBarSeparator {
                    id: "sep-overflow".to_string(),
                    name: String::new(),
                    style: SeparatorStyle::Dot,
                    location: SeparatorLocation::TopMenuBar,
                    width_pt: 6,
                    opacity_percent: 45,
                    leading_space_pt: 4,
                    trailing_space_pt: 4,
                }
            ),
            Err(BarwiseError::InvalidInput { .. })
        ));

        // Legacy layout JSON with 0pt side spacing or missing name upgrades cleanly on load.
        let legacy_path = dir.path().join("legacy-zero-sep.json");
        let legacy_json = r#"{
            "schema_version": 1,
            "new_app_default": "Visible",
            "default_reveal_mode": "BarwiseBar",
            "per_display_reveal_modes": [],
            "rules": [],
            "auto_presentation_enabled": false,
            "auto_resync_on_stall": false,
            "separators": [
                {
                    "id": "s1",
                    "style": "Hairline",
                    "location": "BarwiseBar",
                    "width_pt": 10,
                    "opacity_percent": 40,
                    "leading_space_pt": 0,
                    "trailing_space_pt": 0
                }
            ]
        }"#;
        fs::write(&legacy_path, legacy_json).expect("write legacy");
        let migrated =
            load_layout_config(legacy_path.to_string_lossy().into_owned()).expect("load legacy");
        assert_eq!(migrated.separators.len(), 1);
        assert_eq!(
            migrated.separators[0].leading_space_pt,
            DEFAULT_SEPARATOR_SIDE_SPACE_PT
        );
        assert_eq!(
            migrated.separators[0].trailing_space_pt,
            DEFAULT_SEPARATOR_SIDE_SPACE_PT
        );
        assert_eq!(migrated.separators[0].display_name(), "Separator #1");

        // Remove separator
        let after_remove =
            layout_remove_separator(loaded, "top-1".to_string()).expect("remove sep");
        assert_eq!(after_remove.separators.len(), 1);
        assert_eq!(after_remove.separators[0].id, "bar-1");
        assert!(matches!(
            layout_remove_separator(after_remove, "missing".to_string()),
            Err(BarwiseError::EntryNotFound { .. })
        ));
    }

    #[test]
    fn hotkey_validation_rejects_duplicate_enabled_shortcuts_and_allows_disabled() {
        let cfg = default_layout_config();
        let ctrl_opt = HOTKEY_MOD_CONTROL | HOTKEY_MOD_OPTION;

        // Default ToggleReveal is ⌃⌥B (key_code=11, ctrl|opt). Assigning same combo to QuickSearch must fail.
        let duplicate = HotkeyBinding {
            action: HotkeyAction::QuickSearch,
            key_code: 11,
            modifiers: ctrl_opt,
            enabled: true,
            display_label: "⌃⌥B".to_string(),
        };
        let err = layout_set_hotkey(cfg.clone(), duplicate.clone());
        assert!(matches!(err, Err(BarwiseError::InvalidInput { .. })));

        // Disabled duplicate is allowed so users can disable a conflicting shortcut safely.
        let disabled_duplicate = HotkeyBinding {
            enabled: false,
            ..duplicate
        };
        let updated = layout_set_hotkey(cfg, disabled_duplicate).expect("disabled duplicate ok");
        assert!(updated.validate().is_ok());
    }
}
