#![forbid(unsafe_code)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

//! Deterministic, monotonic-time state machines for Barwise (`1.2`).
//!
//! Pure, clock-injected (`now_ms: u64`) transitions with zero OS calls so every
//! interaction can be exhaustively unit-tested and property-tested:
//! - **Presentation Mode (`D3`):** manual + optional auto-detect (display mirroring /
//!   Screen Sharing), hiding all non-protected items while overriding `Show While Frontmost`,
//!   `InlineExpand`, and hover triggers.
//! - **Show While Frontmost (`A7`):** 500ms dwell debounce preventing `⌘-Tab` thrashing.
//! - **Hover / Click Permission Latch (`B6`):** click/hotkey reveal latches `hover_allowed = false`;
//!   concealing resets `hover_allowed = true` so hover and click never fight.
//! - **MenuBarAgent Stall Cooldown:** 1.5s verification delay + 30s rate-limit on re-syncs.

use serde::{Deserialize, Serialize};

use crate::layout::{LayoutConfig, RevealMode, Section, VisibilityTarget};

/// Default frontmost-app dwell debounce duration (`A7`).
pub const FRONTMOST_DWELL_MS: u64 = 500;
/// Delay after mutating system switches before verifying AX visibility for stalls.
pub const STALL_CHECK_DELAY_MS: u64 = 1_500;
/// Minimum cooldown between `MenuBarAgent` re-sync restarts.
pub const RESYNC_COOLDOWN_MS: u64 = 30_000;

/// How the current reveal (`Barwise Bar` or `Inline Expand`) was triggered.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum RevealSource {
    Click,
    OptionClick,
    Hover,
    Hotkey,
}

/// Pending frontmost app waiting for the 500ms dwell debounce to expire.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct PendingFrontmost {
    pub app_id: String,
    pub since_ms: u64,
}

/// Snapshot of Barwise's deterministic runtime state machines.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct EngineState {
    /// When `true`, Barwise is paused and leaves all items restored/visible.
    pub is_paused: bool,
    /// User-toggled Presentation / Clean Mode.
    pub manual_presentation: bool,
    /// Live signal from display mirroring / macOS Screen Sharing.
    pub auto_presentation_signal: bool,
    /// Whether `Hidden` (and optionally `AlwaysHidden`) items are currently revealed.
    pub is_revealed: bool,
    /// Which trigger opened the current reveal.
    pub reveal_source: Option<RevealSource>,
    /// When `true` (e.g., `⌥`-click), `AlwaysHidden` items are also revealed.
    pub include_always_hidden: bool,
    /// Permission latch (`B6`): `false` after click/hotkey reveal until concealed.
    pub hover_allowed: bool,
    /// Frontmost candidate waiting for the 500ms dwell timer.
    pub pending_frontmost: Option<PendingFrontmost>,
    /// Confirmed frontmost app after completing the 500ms dwell.
    pub active_frontmost: Option<String>,
    /// Dwell debounce threshold in milliseconds (default 500ms).
    pub frontmost_dwell_ms: u64,
    /// Timestamp of the last `MenuBarAgent` re-sync (for 30s rate limiting).
    pub last_resync_ms: Option<u64>,
}

impl Default for EngineState {
    fn default() -> Self {
        Self {
            is_paused: false,
            manual_presentation: false,
            auto_presentation_signal: false,
            is_revealed: false,
            reveal_source: None,
            include_always_hidden: false,
            hover_allowed: true,
            pending_frontmost: None,
            active_frontmost: None,
            frontmost_dwell_ms: FRONTMOST_DWELL_MS,
            last_resync_ms: None,
        }
    }
}

/// Inputs fed into the deterministic [`reduce_engine_state`] reducer.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum EngineEvent {
    SetPaused { paused: bool },
    SetManualPresentation { enabled: bool },
    SetAutoPresentationSignal { active: bool },
    ClickReveal { include_always_hidden: bool },
    HotkeyReveal { include_always_hidden: bool },
    HoverReveal,
    HoverLeave,
    Conceal,
    FrontmostAppChanged { app_id: Option<String>, now_ms: u64 },
    Tick { now_ms: u64 },
    RecordResync { now_ms: u64 },
}

/// Why a target resolved to `desired_visible = true/false`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum VisibilityReason {
    Protected,
    Paused,
    PresentationMode,
    InlineExpand,
    InlineExpandAlwaysHidden,
    ShowWhileFrontmost,
    SectionVisible,
    SectionHidden,
    SectionAlwaysHidden,
}

/// Computed desired visibility for a single manageable target.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TargetVisibilityDecision {
    pub target: VisibilityTarget,
    pub desired_visible: bool,
    pub reason: VisibilityReason,
}

impl EngineState {
    /// Returns `true` when Presentation Mode is actively engaged.
    pub fn is_presentation_active(&self, config: &LayoutConfig) -> bool {
        self.manual_presentation || (config.auto_presentation_enabled && self.auto_presentation_signal)
    }

    /// Returns the next monotonic timestamp (ms) when [`EngineEvent::Tick`] should fire, if any.
    pub fn next_deadline_ms(&self) -> Option<u64> {
        self.pending_frontmost
            .as_ref()
            .map(|pending| pending.since_ms.saturating_add(self.frontmost_dwell_ms))
    }

    /// Returns `true` if a `MenuBarAgent` re-sync is permitted outside the 30s cooldown.
    pub fn can_resync(&self, now_ms: u64) -> bool {
        match self.last_resync_ms {
            None => true,
            Some(last) => now_ms.saturating_sub(last) >= RESYNC_COOLDOWN_MS,
        }
    }

    /// Applies one deterministic event to the state machine.
    pub fn apply(&mut self, event: EngineEvent, config: &LayoutConfig) {
        match event {
            EngineEvent::SetPaused { paused } => {
                self.is_paused = paused;
                if paused {
                    self.clear_reveal();
                }
            }
            EngineEvent::SetManualPresentation { enabled } => {
                self.manual_presentation = enabled;
                if self.is_presentation_active(config) {
                    self.clear_reveal();
                }
            }
            EngineEvent::SetAutoPresentationSignal { active } => {
                self.auto_presentation_signal = active;
                if self.is_presentation_active(config) {
                    self.clear_reveal();
                }
            }
            EngineEvent::ClickReveal {
                include_always_hidden,
            } => {
                if self.is_paused || self.is_presentation_active(config) {
                    return;
                }
                if self.is_revealed && self.include_always_hidden == include_always_hidden {
                    self.clear_reveal();
                } else {
                    self.is_revealed = true;
                    self.reveal_source = Some(if include_always_hidden {
                        RevealSource::OptionClick
                    } else {
                        RevealSource::Click
                    });
                    self.include_always_hidden = include_always_hidden;
                    // Latch hover OFF after explicit click reveal (B6 / L-008).
                    self.hover_allowed = false;
                }
            }
            EngineEvent::HotkeyReveal {
                include_always_hidden,
            } => {
                if self.is_paused || self.is_presentation_active(config) {
                    return;
                }
                if self.is_revealed && self.include_always_hidden == include_always_hidden {
                    self.clear_reveal();
                } else {
                    self.is_revealed = true;
                    self.reveal_source = Some(RevealSource::Hotkey);
                    self.include_always_hidden = include_always_hidden;
                    self.hover_allowed = false;
                }
            }
            EngineEvent::HoverReveal => {
                if self.is_paused || self.is_presentation_active(config) || !self.hover_allowed {
                    return;
                }
                if !self.is_revealed {
                    self.is_revealed = true;
                    self.reveal_source = Some(RevealSource::Hover);
                    self.include_always_hidden = false;
                }
            }
            EngineEvent::HoverLeave => {
                // Never block conceal-on-leave for hover-initiated reveals (L-008).
                if self.is_revealed && self.reveal_source == Some(RevealSource::Hover) {
                    self.clear_reveal();
                }
            }
            EngineEvent::Conceal => {
                self.clear_reveal();
            }
            EngineEvent::FrontmostAppChanged { app_id, now_ms } => {
                let normalized = app_id.filter(|id| !id.trim().is_empty());
                if normalized == self.active_frontmost {
                    // Returned to the already-active app; cancel any stale pending candidate.
                    self.pending_frontmost = None;
                    return;
                }

                // Leaving the previously active app immediately ends its temporary reveal
                // and starts the 500ms dwell timer for the newly focused app.
                self.active_frontmost = None;
                self.pending_frontmost = normalized.map(|id| PendingFrontmost {
                    app_id: id,
                    since_ms: now_ms,
                });

                // Support zero-dwell configurations immediately.
                if self.frontmost_dwell_ms == 0 {
                    self.promote_pending_frontmost(now_ms);
                }
            }
            EngineEvent::Tick { now_ms } => {
                self.promote_pending_frontmost(now_ms);
            }
            EngineEvent::RecordResync { now_ms } => {
                self.last_resync_ms = Some(now_ms);
            }
        }
    }

    fn clear_reveal(&mut self) {
        self.is_revealed = false;
        self.reveal_source = None;
        self.include_always_hidden = false;
        self.hover_allowed = true;
    }

    fn promote_pending_frontmost(&mut self, now_ms: u64) {
        if let Some(pending) = &self.pending_frontmost {
            if now_ms.saturating_sub(pending.since_ms) >= self.frontmost_dwell_ms {
                self.active_frontmost = Some(pending.app_id.clone());
                self.pending_frontmost = None;
            }
        }
    }
}

/// Evaluates desired visibility for every target using the strict precedence lattice:
/// `Protected > Paused > PresentationMode > InlineExpand > ShowWhileFrontmost > BaseSection`.
pub fn compute_desired_visibility_ref(
    config: &LayoutConfig,
    state: &EngineState,
    targets: &[VisibilityTarget],
    active_display_mode: RevealMode,
) -> Vec<TargetVisibilityDecision> {
    let presentation_active = state.is_presentation_active(config);
    let inline_expand_active =
        state.is_revealed && active_display_mode == RevealMode::InlineExpand;

    targets
        .iter()
        .map(|target| {
            // 1. Protected anchors (Barwise, Clock, Control Center) are always visible.
            if target.is_protected() {
                return TargetVisibilityDecision {
                    target: target.clone(),
                    desired_visible: true,
                    reason: VisibilityReason::Protected,
                };
            }

            // 2. Paused mode yields full control back to macOS (all restored/visible).
            if state.is_paused {
                return TargetVisibilityDecision {
                    target: target.clone(),
                    desired_visible: true,
                    reason: VisibilityReason::Paused,
                };
            }

            // 3. Presentation Mode hides every non-protected manageable item.
            if presentation_active {
                return TargetVisibilityDecision {
                    target: target.clone(),
                    desired_visible: false,
                    reason: VisibilityReason::PresentationMode,
                };
            }

            let section = config.effective_section(target);

            // 4. Inline Expand reveal on the active display.
            if inline_expand_active {
                match section {
                    Section::Visible => {
                        return TargetVisibilityDecision {
                            target: target.clone(),
                            desired_visible: true,
                            reason: VisibilityReason::SectionVisible,
                        };
                    }
                    Section::Hidden => {
                        return TargetVisibilityDecision {
                            target: target.clone(),
                            desired_visible: true,
                            reason: VisibilityReason::InlineExpand,
                        };
                    }
                    Section::AlwaysHidden if state.include_always_hidden => {
                        return TargetVisibilityDecision {
                            target: target.clone(),
                            desired_visible: true,
                            reason: VisibilityReason::InlineExpandAlwaysHidden,
                        };
                    }
                    Section::AlwaysHidden => {}
                }
            }

            // 5. Show While Frontmost (only after 500ms dwell confirmation).
            if let VisibilityTarget::App { id } = target {
                if state.active_frontmost.as_deref() == Some(id.as_str())
                    && config.show_while_frontmost_enabled(target)
                {
                    return TargetVisibilityDecision {
                        target: target.clone(),
                        desired_visible: true,
                        reason: VisibilityReason::ShowWhileFrontmost,
                    };
                }
            }

            // 6. Base Section rule.
            match section {
                Section::Visible => TargetVisibilityDecision {
                    target: target.clone(),
                    desired_visible: true,
                    reason: VisibilityReason::SectionVisible,
                },
                Section::Hidden => TargetVisibilityDecision {
                    target: target.clone(),
                    desired_visible: false,
                    reason: VisibilityReason::SectionHidden,
                },
                Section::AlwaysHidden => TargetVisibilityDecision {
                    target: target.clone(),
                    desired_visible: false,
                    reason: VisibilityReason::SectionAlwaysHidden,
                },
            }
        })
        .collect()
}

// MARK: - UniFFI exports

/// Returns a fresh default [`EngineState`].
#[uniffi::export]
pub fn default_engine_state() -> EngineState {
    EngineState::default()
}

/// Pure reducer applying `event` to `state` under `config`.
#[uniffi::export]
pub fn reduce_engine_state(
    mut state: EngineState,
    event: EngineEvent,
    config: LayoutConfig,
) -> EngineState {
    state.apply(event, &config);
    state
}

/// Evaluates whether Presentation Mode is currently active.
#[uniffi::export]
pub fn engine_is_presentation_active(state: EngineState, config: LayoutConfig) -> bool {
    state.is_presentation_active(&config)
}

/// Returns the next monotonic tick deadline (ms), if a frontmost dwell timer is pending.
#[uniffi::export]
pub fn engine_next_deadline_ms(state: EngineState) -> Option<u64> {
    state.next_deadline_ms()
}

/// Returns `true` if a `MenuBarAgent` re-sync is allowed at `now_ms`.
#[uniffi::export]
pub fn engine_can_resync(state: EngineState, now_ms: u64) -> bool {
    state.can_resync(now_ms)
}

/// Computes desired visibility decisions for `targets`.
#[uniffi::export]
pub fn compute_desired_visibility(
    config: LayoutConfig,
    state: EngineState,
    targets: Vec<VisibilityTarget>,
    active_display_mode: RevealMode,
) -> Vec<TargetVisibilityDecision> {
    compute_desired_visibility_ref(&config, &state, &targets, active_display_mode)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::layout::SystemControlId;
    use proptest::prelude::*;

    fn sample_config() -> LayoutConfig {
        let mut config = LayoutConfig::default();
        config
            .set_section(
                VisibilityTarget::App {
                    id: "com.app.visible".to_string(),
                },
                Section::Visible,
            )
            .expect("visible");
        config
            .set_section(
                VisibilityTarget::App {
                    id: "com.app.hidden".to_string(),
                },
                Section::Hidden,
            )
            .expect("hidden");
        config
            .set_show_while_frontmost(
                VisibilityTarget::App {
                    id: "com.app.hidden".to_string(),
                },
                true,
            )
            .expect("frontmost");
        config
            .set_section(
                VisibilityTarget::App {
                    id: "com.app.always".to_string(),
                },
                Section::AlwaysHidden,
            )
            .expect("always");
        config
    }

    #[test]
    fn frontmost_dwell_debounces_rapid_cmd_tab_switches() {
        let config = sample_config();
        let mut state = EngineState::default();
        let targets = vec![VisibilityTarget::App {
            id: "com.app.hidden".to_string(),
        }];

        state.apply(
            EngineEvent::FrontmostAppChanged {
                app_id: Some("com.app.hidden".to_string()),
                now_ms: 1_000,
            },
            &config,
        );
        assert_eq!(state.next_deadline_ms(), Some(1_500));

        // 499ms elapsed -> still hidden!
        state.apply(EngineEvent::Tick { now_ms: 1_499 }, &config);
        let before =
            compute_desired_visibility_ref(&config, &state, &targets, RevealMode::BarwiseBar);
        assert!(!before[0].desired_visible);

        // 500ms elapsed -> promoted!
        state.apply(EngineEvent::Tick { now_ms: 1_500 }, &config);
        let after =
            compute_desired_visibility_ref(&config, &state, &targets, RevealMode::BarwiseBar);
        assert!(after[0].desired_visible);
        assert_eq!(after[0].reason, VisibilityReason::ShowWhileFrontmost);

        // Switching away revokes immediately without waiting 500ms
        state.apply(
            EngineEvent::FrontmostAppChanged {
                app_id: Some("com.other.app".to_string()),
                now_ms: 1_600,
            },
            &config,
        );
        let left =
            compute_desired_visibility_ref(&config, &state, &targets, RevealMode::BarwiseBar);
        assert!(!left[0].desired_visible);
    }

    #[test]
    fn presentation_mode_hides_all_non_protected_and_overrides_frontmost_and_hover() {
        let mut config = sample_config();
        config.auto_presentation_enabled = true;
        let mut state = EngineState::default();

        // Confirm frontmost reveal + click reveal first
        state.apply(
            EngineEvent::FrontmostAppChanged {
                app_id: Some("com.app.hidden".to_string()),
                now_ms: 0,
            },
            &config,
        );
        state.apply(EngineEvent::Tick { now_ms: 500 }, &config);
        state.apply(
            EngineEvent::ClickReveal {
                include_always_hidden: true,
            },
            &config,
        );
        assert!(state.is_revealed);

        // Engage auto-presentation signal
        state.apply(
            EngineEvent::SetAutoPresentationSignal { active: true },
            &config,
        );
        assert!(!state.is_revealed);

        // Hover reveal is suppressed while Presentation Mode is active
        state.apply(EngineEvent::HoverReveal, &config);
        assert!(!state.is_revealed);

        let targets = vec![
            VisibilityTarget::App {
                id: "com.barwise.app".to_string(),
            },
            VisibilityTarget::App {
                id: "com.app.visible".to_string(),
            },
            VisibilityTarget::App {
                id: "com.app.hidden".to_string(),
            },
            VisibilityTarget::SystemControl {
                control: SystemControlId::Wifi,
            },
        ];

        let decisions =
            compute_desired_visibility_ref(&config, &state, &targets, RevealMode::InlineExpand);
        assert!(decisions[0].desired_visible);
        assert_eq!(decisions[0].reason, VisibilityReason::Protected);
        assert!(!decisions[1].desired_visible);
        assert_eq!(decisions[1].reason, VisibilityReason::PresentationMode);
        assert!(!decisions[2].desired_visible);
        assert_eq!(decisions[2].reason, VisibilityReason::PresentationMode);
        assert!(!decisions[3].desired_visible);
        assert_eq!(decisions[3].reason, VisibilityReason::PresentationMode);
    }

    #[test]
    fn hover_click_permission_latch_prevents_conflicts() {
        let config = sample_config();
        let mut state = EngineState::default();

        assert!(state.hover_allowed);

        // Click reveal latches hover_allowed = false
        state.apply(
            EngineEvent::ClickReveal {
                include_always_hidden: false,
            },
            &config,
        );
        assert!(state.is_revealed);
        assert!(!state.hover_allowed);

        // HoverLeave must NOT dismiss a click-initiated reveal
        state.apply(EngineEvent::HoverLeave, &config);
        assert!(state.is_revealed);

        // Explicit Conceal resets hover_allowed = true
        state.apply(EngineEvent::Conceal, &config);
        assert!(!state.is_revealed);
        assert!(state.hover_allowed);

        // HoverReveal now works and HoverLeave dismisses it cleanly
        state.apply(EngineEvent::HoverReveal, &config);
        assert!(state.is_revealed);
        assert_eq!(state.reveal_source, Some(RevealSource::Hover));
        state.apply(EngineEvent::HoverLeave, &config);
        assert!(!state.is_revealed);
        assert!(state.hover_allowed);
    }

    #[test]
    fn inline_expand_respects_option_click_for_always_hidden() {
        let config = sample_config();
        let mut state = EngineState::default();
        let targets = vec![
            VisibilityTarget::App {
                id: "com.app.hidden".to_string(),
            },
            VisibilityTarget::App {
                id: "com.app.always".to_string(),
            },
        ];

        // Standard click reveals Hidden but NOT AlwaysHidden
        state.apply(
            EngineEvent::ClickReveal {
                include_always_hidden: false,
            },
            &config,
        );
        let d1 =
            compute_desired_visibility_ref(&config, &state, &targets, RevealMode::InlineExpand);
        assert!(d1[0].desired_visible);
        assert!(!d1[1].desired_visible);

        // Option-click reveals BOTH Hidden and AlwaysHidden
        state.apply(
            EngineEvent::ClickReveal {
                include_always_hidden: true,
            },
            &config,
        );
        let d2 =
            compute_desired_visibility_ref(&config, &state, &targets, RevealMode::InlineExpand);
        assert!(d2[0].desired_visible);
        assert!(d2[1].desired_visible);
        assert_eq!(d2[1].reason, VisibilityReason::InlineExpandAlwaysHidden);
    }

    #[test]
    fn resync_cooldown_enforces_30s_rate_limit() {
        let config = sample_config();
        let mut state = EngineState::default();
        assert!(state.can_resync(10_000));
        state.apply(EngineEvent::RecordResync { now_ms: 10_000 }, &config);
        assert!(!state.can_resync(39_999));
        assert!(state.can_resync(40_000));
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]

        #[test]
        fn prop_state_machine_never_hides_protected_or_enters_stuck_latch(
            ops in proptest::collection::vec(0u8..10, 1..40),
            step_ms in proptest::collection::vec(0u64..700, 1..40),
        ) {
            let mut config = sample_config();
            config.auto_presentation_enabled = true;
            let mut state = EngineState::default();
            let mut now_ms = 0u64;

            let targets = vec![
                VisibilityTarget::App { id: "com.barwise.app".to_string() },
                VisibilityTarget::App { id: "com.app.visible".to_string() },
                VisibilityTarget::App { id: "com.app.hidden".to_string() },
                VisibilityTarget::App { id: "com.app.always".to_string() },
            ];

            for (i, op) in ops.iter().enumerate() {
                now_ms = now_ms.saturating_add(step_ms[i % step_ms.len()]);
                let event = match op {
                    0 => EngineEvent::SetPaused { paused: true },
                    1 => EngineEvent::SetPaused { paused: false },
                    2 => EngineEvent::SetManualPresentation { enabled: true },
                    3 => EngineEvent::SetManualPresentation { enabled: false },
                    4 => EngineEvent::ClickReveal { include_always_hidden: false },
                    5 => EngineEvent::ClickReveal { include_always_hidden: true },
                    6 => EngineEvent::HoverReveal,
                    7 => EngineEvent::HoverLeave,
                    8 => EngineEvent::Conceal,
                    _ => EngineEvent::FrontmostAppChanged {
                        app_id: Some("com.app.hidden".to_string()),
                        now_ms,
                    },
                };
                state.apply(event, &config);
                state.apply(EngineEvent::Tick { now_ms }, &config);

                // Invariant 1: When not revealed, hover_allowed MUST never be stuck false.
                if !state.is_revealed {
                    prop_assert!(state.hover_allowed);
                    prop_assert!(!state.include_always_hidden);
                }

                // Invariant 2: Protected target NEVER becomes hidden.
                let decisions = compute_desired_visibility_ref(
                    &config,
                    &state,
                    &targets,
                    RevealMode::InlineExpand,
                );
                prop_assert!(decisions[0].desired_visible);
                prop_assert_eq!(decisions[0].reason, VisibilityReason::Protected);

                // Invariant 3: Presentation Mode ALWAYS overrides every non-protected target.
                if !state.is_paused && state.is_presentation_active(&config) {
                    prop_assert!(!state.is_revealed);
                    for d in &decisions[1..] {
                        prop_assert!(!d.desired_visible);
                        prop_assert_eq!(d.reason, VisibilityReason::PresentationMode);
                    }
                }
            }
        }
    }
}
