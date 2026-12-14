#![forbid(unsafe_code)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

//! Atomic write-ahead crash-recovery journal (`1.3`).
//!
//! # Guard-Rails Enforced
//! - **Journal before mutate (`P1-9`):** Every app `isAllowed` or system control key
//!   mutation must be recorded durably on disk (`tmp + fsync + rename + dir fsync`)
//!   before the macOS preference is modified.
//! - **First-write-wins baseline:** Repeated mutations of the same target during a
//!   session (e.g., hide -> Inline Expand -> re-hide) never overwrite the original
//!   pre-Barwise baseline.
//! - **Never re-enable user-disabled switches:** Restoring returns the exact baseline
//!   recorded prior to Barwise's first mutation.
//! - **Crash-loop circuit breaker:** If 2 or more crash recoveries occur within
//!   `CRASH_LOOP_WINDOW_MS` (60s), Barwise restores all items and starts Paused.

use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::error::BarwiseError;
use crate::layout::{SystemControlId, VisibilityTarget, atomic_write_file};
use crate::plist_store::TrackedAppPatch;

/// Schema version for the crash-recovery WAL JSON file.
pub const JOURNAL_SCHEMA_VERSION: u32 = 1;
/// Rolling window for detecting rapid repeated crashes (60 seconds).
pub const CRASH_LOOP_WINDOW_MS: u64 = 60_000;
/// Number of crash recoveries inside [`CRASH_LOOP_WINDOW_MS`] that triggers auto-pause.
pub const CRASH_LOOP_THRESHOLD: usize = 2;

/// Lifecycle status of the recovery journal.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum JournalStatus {
    /// Active session with potentially mutated macOS switches.
    Open,
    /// All Barwise-owned mutations were cleanly restored before exit.
    CleanlyClosed,
}

/// Exact pre-Barwise preference value for a manageable system menu extra.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum SystemControlBaseline {
    /// `com.apple.controlcenter` integer key (`8` = hide, `2` = active, `18` = always, `None` = missing).
    ControlCenterInt { value: Option<i64> },
    /// `com.apple.Spotlight` -> `MenuItemHidden` boolean (or `None` if absent).
    SpotlightHidden { value: Option<bool> },
    /// `com.apple.TextInputMenu` -> `visible` boolean (or `None` if absent).
    TextInputVisible { value: Option<bool> },
}

/// A single pre-Barwise baseline record captured before mutation.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum JournalEntry {
    /// Third-party app entry in `trackedApplications`.
    App {
        target_id: String,
        original_is_allowed: bool,
    },
    /// Built-in macOS system menu control.
    SystemControl {
        control: SystemControlId,
        baseline: SystemControlBaseline,
    },
}

impl JournalEntry {
    /// Canonical deduplication key matching [`VisibilityTarget::canonical_key`].
    pub fn canonical_key(&self) -> String {
        match self {
            Self::App { target_id, .. } => VisibilityTarget::App {
                id: target_id.clone(),
            }
            .canonical_key(),
            Self::SystemControl { control, .. } => {
                VisibilityTarget::SystemControl { control: *control }.canonical_key()
            }
        }
    }

    fn validate(&self) -> Result<(), BarwiseError> {
        if let Self::App { target_id, .. } = self {
            if target_id.trim().is_empty() {
                return Err(BarwiseError::InvalidInput {
                    message: "journal app target_id must not be empty".to_string(),
                });
            }
        }
        Ok(())
    }
}

/// Concrete restore action for one system control.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SystemControlRestoreAction {
    pub control: SystemControlId,
    pub baseline: SystemControlBaseline,
}

/// Complete restore plan computed from an open or active recovery journal.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RestorePlan {
    /// Surgical patches to restore `trackedApplications` to exact pre-Barwise state.
    pub app_patches: Vec<TrackedAppPatch>,
    /// System control preference values to restore to exact pre-Barwise state.
    pub system_control_actions: Vec<SystemControlRestoreAction>,
}

/// Result of inspecting the WAL journal on application launch.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LaunchRecoveryInspection {
    /// `true` if an uncommitted `Open` journal was found from a prior crash/kill.
    pub needs_recovery: bool,
    /// Exact switches to restore before applying any new layout.
    pub restore_plan: RestorePlan,
    /// `true` if crash-loop threshold (`>= 2` recoveries in 60s) is reached -> start Paused.
    pub should_start_paused: bool,
    /// Number of crash recoveries inside the rolling 60s window (including this one if recovering).
    pub recent_crash_count: u32,
    /// Number of journaled targets awaiting restoration.
    pub open_entry_count: u32,
}

/// Summary snapshot of the current on-disk journal for UI / diagnostics.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct JournalSnapshot {
    pub status: JournalStatus,
    pub entry_count: u32,
    pub updated_at_unix_ms: u64,
    pub recent_crash_count: u32,
    pub entries: Vec<JournalEntry>,
}

/// Persisted on-disk WAL JSON structure.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct JournalFile {
    schema_version: u32,
    status: JournalStatus,
    created_at_unix_ms: u64,
    updated_at_unix_ms: u64,
    entries: BTreeMap<String, JournalEntry>,
    recent_crash_recoveries_unix_ms: Vec<u64>,
}

impl JournalFile {
    fn new_closed(now_unix_ms: u64) -> Self {
        Self {
            schema_version: JOURNAL_SCHEMA_VERSION,
            status: JournalStatus::CleanlyClosed,
            created_at_unix_ms: now_unix_ms,
            updated_at_unix_ms: now_unix_ms,
            entries: BTreeMap::new(),
            recent_crash_recoveries_unix_ms: Vec::new(),
        }
    }

    fn validate(&self) -> Result<(), BarwiseError> {
        if self.schema_version != JOURNAL_SCHEMA_VERSION {
            return Err(BarwiseError::JournalCorrupt {
                message: format!(
                    "unsupported recovery journal schema version {} (expected {})",
                    self.schema_version, JOURNAL_SCHEMA_VERSION
                ),
            });
        }
        for entry in self.entries.values() {
            entry.validate()?;
        }
        Ok(())
    }

    fn prune_crash_timestamps(&mut self, now_unix_ms: u64) {
        self.recent_crash_recoveries_unix_ms
            .retain(|ts| now_unix_ms.saturating_sub(*ts) <= CRASH_LOOP_WINDOW_MS);
    }

    fn restore_plan(&self) -> RestorePlan {
        let mut app_patches = Vec::new();
        let mut system_control_actions = Vec::new();

        for entry in self.entries.values() {
            match entry {
                JournalEntry::App {
                    target_id,
                    original_is_allowed,
                } => {
                    app_patches.push(TrackedAppPatch {
                        target_id: target_id.clone(),
                        is_allowed: *original_is_allowed,
                    });
                }
                JournalEntry::SystemControl { control, baseline } => {
                    system_control_actions.push(SystemControlRestoreAction {
                        control: *control,
                        baseline: baseline.clone(),
                    });
                }
            }
        }

        RestorePlan {
            app_patches,
            system_control_actions,
        }
    }
}

fn load_journal_file_if_exists(path: &Path) -> Result<Option<JournalFile>, BarwiseError> {
    if !path.exists() {
        return Ok(None);
    }
    let bytes = fs::read(path).map_err(|err| BarwiseError::JournalIo {
        message: format!(
            "failed to read recovery journal at '{}': {err}",
            path.display()
        ),
    })?;
    if bytes.is_empty() {
        return Err(BarwiseError::JournalCorrupt {
            message: format!("recovery journal at '{}' is empty (0 bytes)", path.display()),
        });
    }
    let file: JournalFile =
        serde_json::from_slice(&bytes).map_err(|err| BarwiseError::JournalCorrupt {
            message: format!(
                "recovery journal at '{}' is malformed JSON: {err}",
                path.display()
            ),
        })?;
    file.validate()?;
    Ok(Some(file))
}

fn save_journal_file(path: &Path, file: &JournalFile) -> Result<(), BarwiseError> {
    let payload = serde_json::to_vec_pretty(file).map_err(|err| BarwiseError::JournalIo {
        message: format!("failed to serialize recovery journal JSON: {err}"),
    })?;
    atomic_write_file(path, &payload).map_err(|msg| BarwiseError::JournalIo { message: msg })
}

// MARK: - UniFFI exported journal operations

/// Inspects the on-disk journal on app launch without mutating it.
///
/// If an uncommitted `Open` journal is present, returns `needs_recovery = true` along
/// with the exact [`RestorePlan`] and whether the crash-loop circuit breaker recommends
/// starting Paused.
#[uniffi::export]
pub fn journal_inspect_on_launch(
    journal_path: String,
    now_unix_ms: u64,
) -> Result<LaunchRecoveryInspection, BarwiseError> {
    let path = Path::new(&journal_path);
    let Some(mut file) = load_journal_file_if_exists(path)? else {
        return Ok(LaunchRecoveryInspection {
            needs_recovery: false,
            restore_plan: RestorePlan {
                app_patches: Vec::new(),
                system_control_actions: Vec::new(),
            },
            should_start_paused: false,
            recent_crash_count: 0,
            open_entry_count: 0,
        });
    };

    file.prune_crash_timestamps(now_unix_ms);

    let needs_recovery = file.status == JournalStatus::Open && !file.entries.is_empty();
    let projected_crash_count = if needs_recovery {
        file.recent_crash_recoveries_unix_ms.len() + 1
    } else {
        file.recent_crash_recoveries_unix_ms.len()
    };
    let should_start_paused = needs_recovery && projected_crash_count >= CRASH_LOOP_THRESHOLD;
    let restore_plan = if needs_recovery {
        file.restore_plan()
    } else {
        RestorePlan {
            app_patches: Vec::new(),
            system_control_actions: Vec::new(),
        }
    };

    Ok(LaunchRecoveryInspection {
        needs_recovery,
        restore_plan,
        should_start_paused,
        recent_crash_count: projected_crash_count as u32,
        open_entry_count: file.entries.len() as u32,
    })
}

/// Durably records pre-Barwise baselines BEFORE Barwise mutates any macOS switches.
///
/// Enforces **first-write-wins**: targets already recorded in the open journal keep
/// their original pre-Barwise baseline verbatim.
#[uniffi::export]
pub fn journal_record_before_mutate(
    journal_path: String,
    entries: Vec<JournalEntry>,
    now_unix_ms: u64,
) -> Result<JournalSnapshot, BarwiseError> {
    for entry in &entries {
        entry.validate()?;
    }

    let path = Path::new(&journal_path);
    let mut file = load_journal_file_if_exists(path)?
        .unwrap_or_else(|| JournalFile::new_closed(now_unix_ms));

    file.prune_crash_timestamps(now_unix_ms);

    if entries.is_empty() {
        return Ok(snapshot_from_file(&file));
    }

    let mut mutated = false;
    if file.status != JournalStatus::Open {
        file.status = JournalStatus::Open;
        mutated = true;
    }

    for entry in entries {
        let key = entry.canonical_key();
        // First-write-wins: never overwrite an already-recorded pre-Barwise baseline.
        if let std::collections::btree_map::Entry::Vacant(vacant) = file.entries.entry(key) {
            vacant.insert(entry);
            mutated = true;
        }
    }

    if mutated {
        file.updated_at_unix_ms = now_unix_ms;
        save_journal_file(path, &file)?;
    }

    Ok(snapshot_from_file(&file))
}

/// Returns the current [`RestorePlan`] for clean quit or emergency "Restore All".
#[uniffi::export]
pub fn journal_restore_plan(journal_path: String) -> Result<RestorePlan, BarwiseError> {
    let path = Path::new(&journal_path);
    let Some(file) = load_journal_file_if_exists(path)? else {
        return Ok(RestorePlan {
            app_patches: Vec::new(),
            system_control_actions: Vec::new(),
        });
    };
    Ok(file.restore_plan())
}

/// Marks the journal cleanly closed after all switches have been restored (clean quit or Restore All).
#[uniffi::export]
pub fn journal_mark_cleanly_closed(
    journal_path: String,
    now_unix_ms: u64,
) -> Result<JournalSnapshot, BarwiseError> {
    let path = Path::new(&journal_path);
    let mut file = load_journal_file_if_exists(path)?
        .unwrap_or_else(|| JournalFile::new_closed(now_unix_ms));
    file.prune_crash_timestamps(now_unix_ms);
    file.status = JournalStatus::CleanlyClosed;
    file.entries.clear();
    file.updated_at_unix_ms = now_unix_ms;
    save_journal_file(path, &file)?;
    Ok(snapshot_from_file(&file))
}

/// Finalizes a launch-time crash recovery after Swift has restored all journaled switches.
///
/// Records this crash timestamp (for the 60s crash-loop breaker), clears the restored
/// entries, and marks the journal `CleanlyClosed`.
#[uniffi::export]
pub fn journal_complete_crash_recovery(
    journal_path: String,
    now_unix_ms: u64,
) -> Result<JournalSnapshot, BarwiseError> {
    let path = Path::new(&journal_path);
    let mut file = load_journal_file_if_exists(path)?
        .unwrap_or_else(|| JournalFile::new_closed(now_unix_ms));
    file.prune_crash_timestamps(now_unix_ms);
    file.recent_crash_recoveries_unix_ms.push(now_unix_ms);
    file.status = JournalStatus::CleanlyClosed;
    file.entries.clear();
    file.updated_at_unix_ms = now_unix_ms;
    save_journal_file(path, &file)?;
    Ok(snapshot_from_file(&file))
}

/// Returns a read-only [`JournalSnapshot`] for diagnostics / Phase 1 Control Window.
#[uniffi::export]
pub fn journal_snapshot(
    journal_path: String,
    now_unix_ms: u64,
) -> Result<JournalSnapshot, BarwiseError> {
    let path = Path::new(&journal_path);
    let mut file = load_journal_file_if_exists(path)?
        .unwrap_or_else(|| JournalFile::new_closed(now_unix_ms));
    file.prune_crash_timestamps(now_unix_ms);
    Ok(snapshot_from_file(&file))
}

fn snapshot_from_file(file: &JournalFile) -> JournalSnapshot {
    JournalSnapshot {
        status: file.status,
        entry_count: file.entries.len() as u32,
        updated_at_unix_ms: file.updated_at_unix_ms,
        recent_crash_count: file.recent_crash_recoveries_unix_ms.len() as u32,
        entries: file.entries.values().cloned().collect(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    #[test]
    fn first_write_wins_preserves_true_pre_barwise_baseline() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("recovery-journal.json");
        let path_str = path.to_string_lossy().into_owned();

        // User initially had app-A allowed (true) and app-B disabled (false).
        journal_record_before_mutate(
            path_str.clone(),
            vec![
                JournalEntry::App {
                    target_id: "com.example.a".to_string(),
                    original_is_allowed: true,
                },
                JournalEntry::App {
                    target_id: "com.example.b".to_string(),
                    original_is_allowed: false,
                },
                JournalEntry::SystemControl {
                    control: SystemControlId::Wifi,
                    baseline: SystemControlBaseline::ControlCenterInt { value: Some(18) },
                },
                JournalEntry::SystemControl {
                    control: SystemControlId::Bluetooth,
                    baseline: SystemControlBaseline::ControlCenterInt { value: Some(8) },
                },
            ],
            1_000,
        )
        .expect("initial record");

        // Later Inline Expand -> Re-hide attempts to record flipped current values;
        // first-write-wins MUST preserve original pre-Barwise values!
        journal_record_before_mutate(
            path_str.clone(),
            vec![
                JournalEntry::App {
                    target_id: "com.example.a".to_string(),
                    original_is_allowed: false,
                },
                JournalEntry::App {
                    target_id: "com.example.b".to_string(),
                    original_is_allowed: true,
                },
                JournalEntry::SystemControl {
                    control: SystemControlId::Wifi,
                    baseline: SystemControlBaseline::ControlCenterInt { value: Some(8) },
                },
            ],
            2_000,
        )
        .expect("subsequent record");

        let plan = journal_restore_plan(path_str).expect("restore plan");
        assert!(plan.app_patches.contains(&TrackedAppPatch {
            target_id: "com.example.a".to_string(),
            is_allowed: true,
        }));
        // Already-disabled app-B MUST remain false on restore!
        assert!(plan.app_patches.contains(&TrackedAppPatch {
            target_id: "com.example.b".to_string(),
            is_allowed: false,
        }));
        assert!(plan.system_control_actions.contains(&SystemControlRestoreAction {
            control: SystemControlId::Wifi,
            baseline: SystemControlBaseline::ControlCenterInt { value: Some(18) },
        }));
        // Already-hidden Bluetooth (8) MUST remain 8 on restore!
        assert!(plan.system_control_actions.contains(&SystemControlRestoreAction {
            control: SystemControlId::Bluetooth,
            baseline: SystemControlBaseline::ControlCenterInt { value: Some(8) },
        }));
    }

    #[test]
    fn fault_injection_orphan_tmp_and_corrupt_journal_and_crash_loop_breaker() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("recovery-journal.json");
        let path_str = path.to_string_lossy().into_owned();

        // 1. Write valid open journal, then drop a simulated crashed partial .tmp file next to it.
        journal_record_before_mutate(
            path_str.clone(),
            vec![JournalEntry::App {
                target_id: "com.example.app".to_string(),
                original_is_allowed: true,
            }],
            10_000,
        )
        .expect("record");

        fs::write(
            dir.path().join(".recovery-journal.json.tmp.9999.0"),
            b"{\"truncated",
        )
        .expect("write orphan tmp");

        // Launch 1 after crash: needs recovery, crash count 1 -> does NOT auto-pause yet.
        let insp1 = journal_inspect_on_launch(path_str.clone(), 20_000).expect("inspect 1");
        assert!(insp1.needs_recovery);
        assert!(!insp1.should_start_paused);
        assert_eq!(insp1.recent_crash_count, 1);

        journal_complete_crash_recovery(path_str.clone(), 20_000).expect("complete 1");

        // 2. Crash again 10 seconds later -> crash count 2 within 60s -> MUST trigger auto-pause!
        journal_record_before_mutate(
            path_str.clone(),
            vec![JournalEntry::App {
                target_id: "com.example.app".to_string(),
                original_is_allowed: true,
            }],
            25_000,
        )
        .expect("record 2");

        let insp2 = journal_inspect_on_launch(path_str.clone(), 30_000).expect("inspect 2");
        assert!(insp2.needs_recovery);
        assert!(insp2.should_start_paused);
        assert_eq!(insp2.recent_crash_count, 2);

        journal_complete_crash_recovery(path_str.clone(), 30_000).expect("complete 2");

        // 3. After >60s quiet window, a new crash resets to count 1 (no longer crash-looping).
        journal_record_before_mutate(
            path_str.clone(),
            vec![JournalEntry::App {
                target_id: "com.example.app".to_string(),
                original_is_allowed: true,
            }],
            100_000,
        )
        .expect("record 3");

        let insp3 = journal_inspect_on_launch(path_str.clone(), 105_000).expect("inspect 3");
        assert!(insp3.needs_recovery);
        assert!(!insp3.should_start_paused);
        assert_eq!(insp3.recent_crash_count, 1);

        // 4. Truncated/corrupt journal file returns typed JournalCorrupt error (never panics).
        let corrupt_path = dir.path().join("corrupt-journal.json");
        fs::write(&corrupt_path, b"{ \"schema_version\": 1, \"status\": ").expect("write corrupt");
        let err = journal_inspect_on_launch(corrupt_path.to_string_lossy().into_owned(), 110_000)
            .expect_err("corrupt JSON must fail");
        assert!(matches!(err, BarwiseError::JournalCorrupt { .. }));
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]

        #[test]
        fn prop_journal_always_restores_exact_initial_state_across_repeated_mutations(
            initial_flags in proptest::collection::vec(any::<bool>(), 1..8),
            flip_rounds in proptest::collection::vec(any::<bool>(), 1..12),
        ) {
            let dir = tempfile::tempdir().expect("tempdir");
            let path_str = dir.path().join("wal.json").to_string_lossy().into_owned();

            // Record true pre-Barwise initial state
            let initial_entries: Vec<JournalEntry> = initial_flags
                .iter()
                .enumerate()
                .map(|(i, allowed)| JournalEntry::App {
                    target_id: format!("com.prop.app{i}"),
                    original_is_allowed: *allowed,
                })
                .collect();

            journal_record_before_mutate(path_str.clone(), initial_entries, 1_000)
                .expect("record initial");

            // Simulate repeated subsequent hide/reveal mutations trying to re-journal different states
            for (round, flag) in flip_rounds.iter().enumerate() {
                let target_idx = round % initial_flags.len();
                journal_record_before_mutate(
                    path_str.clone(),
                    vec![JournalEntry::App {
                        target_id: format!("com.prop.app{target_idx}"),
                        original_is_allowed: *flag,
                    }],
                    2_000 + round as u64,
                )
                .expect("subsequent record");
            }

            let plan = journal_restore_plan(path_str).expect("restore plan");
            prop_assert_eq!(plan.app_patches.len(), initial_flags.len());
            for (i, expected_allowed) in initial_flags.iter().enumerate() {
                let id = format!("com.prop.app{i}");
                let patch = plan
                    .app_patches
                    .iter()
                    .find(|p| p.target_id == id)
                    .expect("app present in restore plan");
                prop_assert_eq!(patch.is_allowed, *expected_allowed);
            }
        }
    }
}
