#![forbid(unsafe_code)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

//! Tie-safe midpoint solver for `TrailingItemPreferredPositions` with an
//! anti-thrashing move budget.
//!
//! macOS 27 measures `TrailingItemPreferredPositions` in points from the **right edge**
//! of the menu bar (`module:Clock = 0.0`; larger values appear further to the left).
//! Placing `moved_key` between `right_neighbor` and `left_neighbor` therefore requires:
//! `pos(right_neighbor) < pos(moved_key) < pos(left_neighbor)`.
//!
//! When neighbors are distinct with enough room (`>= 2 * MIN_GAP`), this emits a single
//! surgical write. When neighbors are tied (as observed in real macOS 27.2.1 plists, e.g.
//! two items sharing `210.5`) or too tightly packed, it minimally re-spaces only the
//! local cluster within `move_budget`, leaving protected anchors (`module:Clock`) and all
//! unrelated items untouched.

use std::collections::{BTreeMap, BTreeSet};

use crate::error::BarwiseError;
use crate::plist_store::PositionEntry;

/// Default maximum number of position keys a single reorder may mutate.
pub const DEFAULT_MOVE_BUDGET: u32 = 16;
/// Minimum safe spacing between two adjacent items in points.
pub const MIN_POSITION_GAP: f64 = 0.25;
/// Default spacing step when appending past the leftmost item or opening a new cluster.
pub const DEFAULT_POSITION_STEP: f64 = 32.0;
/// Smaller step used when spreading a local cluster past the leftmost end.
const CLUSTER_OPEN_STEP: f64 = 8.0;
/// Tolerance for grouping floating-point ties.
const TIE_EPSILON: f64 = 1e-6;

/// Right-edge system position keys at `0.0` that no item may be placed to the right of.
pub const PROTECTED_POSITION_KEYS: &[&str] = &["module:Clock"];

/// System position keys that Barwise must never move or shift during cluster re-spacing
/// (items may still be placed to the left or right of non-`0.0` keys like Control Center
/// or macOS 27.3's `AXVisualSupportAgent`).
pub const IMMUTABLE_SYSTEM_POSITION_KEYS: &[&str] = &[
    "module:Clock",
    "module:BentoBox-0",
    "status:com.apple.accessibility.AXVisualSupportAgent::Item-0",
];

/// Output of the midpoint position solver.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SolveOrderResult {
    /// Minimal set of `TrailingItemPreferredPositions` updates to write.
    pub patches: Vec<PositionEntry>,
    /// Resolved preferred position for the moved item.
    pub target_position: f64,
    /// `true` when tied/crowded neighbors required local cluster re-spacing.
    pub used_cluster_respace: bool,
}

/// Returns `true` if `key` is a fixed right-edge anchor (`module:Clock`) that nothing may sit right of.
pub fn is_protected_position_key(key: &str) -> bool {
    PROTECTED_POSITION_KEYS.contains(&key)
}

/// Returns `true` if `key` belongs to an immutable macOS system anchor that must never be moved or shifted.
pub fn is_immutable_system_position_key(key: &str) -> bool {
    IMMUTABLE_SYSTEM_POSITION_KEYS.contains(&key)
        || key.starts_with("status:com.apple.accessibility.AXVisualSupportAgent::")
}

/// Computes the minimal set of `TrailingItemPreferredPositions` updates to place
/// `moved_key` between optional `right_neighbor` (closer to right edge / smaller value)
/// and optional `left_neighbor` (further left / larger value).
#[uniffi::export]
pub fn solve_midpoint_reorder(
    current_positions: Vec<PositionEntry>,
    moved_key: String,
    right_neighbor: Option<String>,
    left_neighbor: Option<String>,
    move_budget: u32,
) -> Result<SolveOrderResult, BarwiseError> {
    solve_midpoint_reorder_ref(
        &current_positions,
        &moved_key,
        right_neighbor.as_deref(),
        left_neighbor.as_deref(),
        move_budget,
    )
}

/// Borrowed implementation of [`solve_midpoint_reorder`].
pub fn solve_midpoint_reorder_ref(
    current_positions: &[PositionEntry],
    moved_key: &str,
    right_neighbor: Option<&str>,
    left_neighbor: Option<&str>,
    move_budget: u32,
) -> Result<SolveOrderResult, BarwiseError> {
    if moved_key.trim().is_empty() {
        return Err(BarwiseError::InvalidInput {
            message: "moved_key must not be empty".to_string(),
        });
    }
    if is_immutable_system_position_key(moved_key) {
        return Err(BarwiseError::ProtectedTarget {
            target: moved_key.to_string(),
            message: "protected system anchor cannot be reordered".to_string(),
        });
    }
    if move_budget == 0 {
        return Err(BarwiseError::InvalidInput {
            message: "move_budget must be at least 1".to_string(),
        });
    }
    if right_neighbor == Some(moved_key) || left_neighbor == Some(moved_key) {
        return Err(BarwiseError::InvalidInput {
            message: "moved_key cannot be its own neighbor".to_string(),
        });
    }
    if let (Some(r), Some(l)) = (right_neighbor, left_neighbor) {
        if r == l {
            return Err(BarwiseError::InvalidInput {
                message: format!("right_neighbor and left_neighbor cannot both be '{r}'"),
            });
        }
    }

    let mut map: BTreeMap<String, f64> = BTreeMap::new();
    for entry in current_positions {
        if entry.key.trim().is_empty() {
            return Err(BarwiseError::InvalidInput {
                message: "position entry key must not be empty".to_string(),
            });
        }
        if !entry.position.is_finite() || entry.position < 0.0 {
            return Err(BarwiseError::InvalidInput {
                message: format!(
                    "position for '{}' must be finite and >= 0.0, got {}",
                    entry.key, entry.position
                ),
            });
        }
        map.insert(entry.key.clone(), entry.position);
    }

    let right_pos = match right_neighbor {
        Some(key) => Some(*map.get(key).ok_or_else(|| BarwiseError::EntryNotFound {
            target: key.to_string(),
            message: "right_neighbor not present in TrailingItemPreferredPositions".to_string(),
        })?),
        None => None,
    };

    let left_pos = match left_neighbor {
        Some(key) => Some(*map.get(key).ok_or_else(|| BarwiseError::EntryNotFound {
            target: key.to_string(),
            message: "left_neighbor not present in TrailingItemPreferredPositions".to_string(),
        })?),
        None => None,
    };

    match (right_neighbor, right_pos, left_neighbor, left_pos) {
        // Case 1: Between two explicit neighbors
        (Some(r_key), Some(r_val), Some(l_key), Some(l_val)) => {
            if is_protected_position_key(l_key) && l_val <= TIE_EPSILON {
                return Err(BarwiseError::ProtectedTarget {
                    target: l_key.to_string(),
                    message: "cannot place items to the right of protected anchor at 0.0"
                        .to_string(),
                });
            }

            // Fast path: strict room between right and left neighbors -> single write.
            if r_val < l_val && (l_val - r_val) >= 2.0 * MIN_POSITION_GAP {
                let mid = r_val + (l_val - r_val) * 0.5;
                return Ok(SolveOrderResult {
                    patches: vec![PositionEntry {
                        key: moved_key.to_string(),
                        position: mid,
                    }],
                    target_position: mid,
                    used_cluster_respace: false,
                });
            }

            // Slow path: tied or tightly packed neighbors -> local cluster re-space.
            solve_local_cluster(&map, moved_key, Some((r_key, r_val)), Some((l_key, l_val)), move_budget)
        }

        // Case 2: Place to the right of left_neighbor (no right_neighbor)
        (None, None, Some(l_key), Some(l_val)) => {
            if is_protected_position_key(l_key) {
                return Err(BarwiseError::ProtectedTarget {
                    target: l_key.to_string(),
                    message: "cannot place items to the right of protected anchor".to_string(),
                });
            }

            let protected_floor = map
                .iter()
                .filter(|(k, _)| is_protected_position_key(k))
                .map(|(_, v)| *v)
                .fold(0.0_f64, f64::max);

            if l_val - protected_floor >= 2.0 * MIN_POSITION_GAP {
                let target = protected_floor + (l_val - protected_floor) * 0.5;
                return Ok(SolveOrderResult {
                    patches: vec![PositionEntry {
                        key: moved_key.to_string(),
                        position: target,
                    }],
                    target_position: target,
                    used_cluster_respace: false,
                });
            }

            solve_local_cluster(&map, moved_key, None, Some((l_key, l_val)), move_budget)
        }

        // Case 3: Place to the far left (only right_neighbor provided)
        (Some(_r_key), Some(r_val), None, None) => {
            let max_other = map
                .iter()
                .filter(|(k, _)| k.as_str() != moved_key)
                .map(|(_, v)| *v)
                .fold(r_val, f64::max);
            let target = max_other + DEFAULT_POSITION_STEP;
            Ok(SolveOrderResult {
                patches: vec![PositionEntry {
                    key: moved_key.to_string(),
                    position: target,
                }],
                target_position: target,
                used_cluster_respace: false,
            })
        }

        // Case 4: Neither neighbor provided -> append at leftmost edge
        (None, None, None, None) => {
            let max_other = map
                .iter()
                .filter(|(k, _)| k.as_str() != moved_key)
                .map(|(_, v)| *v)
                .fold(0.0_f64, f64::max);
            let target = max_other + DEFAULT_POSITION_STEP;
            Ok(SolveOrderResult {
                patches: vec![PositionEntry {
                    key: moved_key.to_string(),
                    position: target,
                }],
                target_position: target,
                used_cluster_respace: false,
            })
        }

        _ => Err(BarwiseError::Internal {
            message: "unreachable neighbor combination in midpoint solver".to_string(),
        }),
    }
}

fn solve_local_cluster(
    map: &BTreeMap<String, f64>,
    moved_key: &str,
    right_neighbor: Option<(&str, f64)>,
    left_neighbor: Option<(&str, f64)>,
    move_budget: u32,
) -> Result<SolveOrderResult, BarwiseError> {
    let min_anchor = match (right_neighbor, left_neighbor) {
        (Some((_, r)), Some((_, l))) => r.min(l),
        (Some((_, r)), None) => r,
        (None, Some((_, l))) => l,
        (None, None) => 0.0,
    };
    let max_anchor = match (right_neighbor, left_neighbor) {
        (Some((_, r)), Some((_, l))) => r.max(l),
        (Some((_, r)), None) => r,
        (None, Some((_, l))) => l,
        (None, None) => 0.0,
    };

    // Sort all existing entries other than moved_key by (position, key).
    let mut others: Vec<(String, f64)> = map
        .iter()
        .filter(|(k, _)| k.as_str() != moved_key)
        .map(|(k, v)| (k.clone(), *v))
        .collect();
    others.sort_by(|a, b| a.1.total_cmp(&b.1).then_with(|| a.0.cmp(&b.0)));

    let mut right_side: Vec<String> = Vec::new();
    let mut left_side: Vec<String> = Vec::new();
    let mut in_cluster: BTreeSet<String> = BTreeSet::new();

    let r_name = right_neighbor.map(|(k, _)| k);
    let l_name = left_neighbor.map(|(k, _)| k);

    // Seed initial mutable cluster with all non-protected items inside [min_anchor, max_anchor].
    for (k, pos) in &others {
        if is_protected_position_key(k) {
            continue;
        }
        let in_band = *pos >= min_anchor - TIE_EPSILON && *pos <= max_anchor + TIE_EPSILON;
        if !in_band {
            continue;
        }
        if Some(k.as_str()) == r_name {
            right_side.push(k.clone());
            in_cluster.insert(k.clone());
        } else if Some(k.as_str()) == l_name {
            left_side.push(k.clone());
            in_cluster.insert(k.clone());
        } else if let Some((_, r_val)) = right_neighbor {
            if *pos <= r_val + TIE_EPSILON {
                right_side.push(k.clone());
            } else {
                left_side.push(k.clone());
            }
            in_cluster.insert(k.clone());
        } else {
            left_side.push(k.clone());
            in_cluster.insert(k.clone());
        }
    }

    // Ensure r_name sits at the end of right_side (immediately right of moved_key)
    // and l_name sits at the front of left_side (immediately left of moved_key).
    if let Some(rn) = r_name {
        if let Some(idx) = right_side.iter().position(|k| k == rn) {
            let item = right_side.remove(idx);
            right_side.push(item);
        }
    }
    if let Some(ln) = l_name {
        if let Some(idx) = left_side.iter().position(|k| k == ln) {
            let item = left_side.remove(idx);
            left_side.insert(0, item);
        }
    }

    // Expand minimally toward left (or right if blocked by protected upper) until span fits.
    loop {
        let sequence_len = right_side.len() + 1 + left_side.len();
        if sequence_len as u32 > move_budget {
            return Err(BarwiseError::MoveBudgetExceeded {
                required: sequence_len as u32,
                budget: move_budget,
                message: format!(
                    "re-spacing tied cluster around '{moved_key}' requires {sequence_len} updates (budget {move_budget})"
                ),
            });
        }

        // Fixed lower bound: max position of any item not in cluster whose pos <= min_anchor
        // (including protected anchors at or below min_anchor).
        let lower_bound = others
            .iter()
            .filter(|(k, pos)| !in_cluster.contains(k) && *pos <= min_anchor + TIE_EPSILON)
            .map(|(_, pos)| *pos)
            .fold(0.0_f64, f64::max);

        // Fixed upper bound: min position of any item not in cluster whose pos > max_anchor
        // (or strictly > lower_bound if it was not absorbed yet).
        let next_upper = others
            .iter()
            .filter(|(k, pos)| !in_cluster.contains(k) && *pos > lower_bound + TIE_EPSILON)
            .min_by(|a, b| a.1.total_cmp(&b.1));

        let required_span = (sequence_len + 1) as f64 * MIN_POSITION_GAP;

        match next_upper {
            Some((upper_key, upper_pos)) if (*upper_pos - lower_bound) < required_span => {
                if is_immutable_system_position_key(upper_key) {
                    return Err(BarwiseError::ProtectedTarget {
                        target: upper_key.clone(),
                        message: "cannot expand cluster across a protected system anchor"
                            .to_string(),
                    });
                }
                left_side.push(upper_key.clone());
                in_cluster.insert(upper_key.clone());
            }
            Some((_, upper_pos)) => {
                return build_spaced_result(
                    &right_side,
                    moved_key,
                    &left_side,
                    lower_bound,
                    *upper_pos,
                );
            }
            None => {
                let effective_upper =
                    lower_bound + (sequence_len + 1) as f64 * CLUSTER_OPEN_STEP;
                return build_spaced_result(
                    &right_side,
                    moved_key,
                    &left_side,
                    lower_bound,
                    effective_upper,
                );
            }
        }
    }
}

fn build_spaced_result(
    right_side: &[String],
    moved_key: &str,
    left_side: &[String],
    lower_bound: f64,
    upper_bound: f64,
) -> Result<SolveOrderResult, BarwiseError> {
    let total = right_side.len() + 1 + left_side.len();
    let step = (upper_bound - lower_bound) / (total + 1) as f64;
    if !step.is_finite() || step <= 0.0 {
        return Err(BarwiseError::Internal {
            message: format!(
                "computed non-positive spacing step ({step}) between {lower_bound} and {upper_bound}"
            ),
        });
    }

    let mut patches = Vec::with_capacity(total);

    let mut idx = 0usize;
    for key in right_side {
        idx += 1;
        patches.push(PositionEntry {
            key: key.clone(),
            position: lower_bound + step * idx as f64,
        });
    }

    idx += 1;
    let target_position = lower_bound + step * idx as f64;
    patches.push(PositionEntry {
        key: moved_key.to_string(),
        position: target_position,
    });

    for key in left_side {
        idx += 1;
        patches.push(PositionEntry {
            key: key.clone(),
            position: lower_bound + step * idx as f64,
        });
    }

    Ok(SolveOrderResult {
        patches,
        target_position,
        used_cluster_respace: true,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn realistic_positions() -> Vec<PositionEntry> {
        vec![
            PositionEntry {
                key: "module:Clock".to_string(),
                position: 0.0,
            },
            PositionEntry {
                key: "module:BentoBox-0".to_string(),
                position: 117.5,
            },
            PositionEntry {
                key: "status:com.apple.campo::Item-0".to_string(),
                position: 143.5,
            },
            PositionEntry {
                key: "status:com.apple.TextInputMenuAgent::Item-0".to_string(),
                position: 175.5,
            },
            PositionEntry {
                key: "status:com.thirdparty.app-02::Item-0".to_string(),
                position: 210.5,
            },
            PositionEntry {
                key: "status:com.thirdparty.app-03::Network_speed".to_string(),
                position: 210.5,
            },
            PositionEntry {
                key: "status:com.thirdparty.app-01::Item-0".to_string(),
                position: 248.5,
            },
        ]
    }

    #[test]
    fn fast_path_emits_single_midpoint_write() {
        let positions = realistic_positions();
        let res = solve_midpoint_reorder_ref(
            &positions,
            "status:com.thirdparty.app-01::Item-0",
            Some("module:BentoBox-0"),
            Some("status:com.apple.campo::Item-0"),
            DEFAULT_MOVE_BUDGET,
        )
        .expect("fast midpoint");

        assert!(!res.used_cluster_respace);
        assert_eq!(res.patches.len(), 1);
        assert!((res.target_position - 130.5).abs() < 1e-9);
    }

    #[test]
    fn resolves_real_macos27_tied_neighbors_without_touching_unrelated_keys() {
        let positions = realistic_positions();
        let res = solve_midpoint_reorder_ref(
            &positions,
            "status:com.thirdparty.app-01::Item-0",
            Some("status:com.thirdparty.app-02::Item-0"),
            Some("status:com.thirdparty.app-03::Network_speed"),
            DEFAULT_MOVE_BUDGET,
        )
        .expect("tied cluster respace");

        assert!(res.used_cluster_respace);
        assert_eq!(res.patches.len(), 3);
        assert!(res.patches.iter().all(|p| p.key != "module:Clock"));
        assert!(res.patches.iter().all(|p| p.key != "module:BentoBox-0"));

        let r = res
            .patches
            .iter()
            .find(|p| p.key == "status:com.thirdparty.app-02::Item-0")
            .expect("right neighbor patched")
            .position;
        let m = res.target_position;
        let l = res
            .patches
            .iter()
            .find(|p| p.key == "status:com.thirdparty.app-03::Network_speed")
            .expect("left neighbor patched")
            .position;

        assert!(175.5 < r && r < m && m < l, "expected 175.5 < {r} < {m} < {l}");
    }

    #[test]
    fn protects_clock_anchor_and_enforces_move_budget() {
        let positions = realistic_positions();
        let err = solve_midpoint_reorder_ref(
            &positions,
            "module:Clock",
            None,
            Some("module:BentoBox-0"),
            DEFAULT_MOVE_BUDGET,
        )
        .expect_err("clock cannot move");
        assert!(matches!(err, BarwiseError::ProtectedTarget { .. }));

        // Control Center and macOS 27.3 AXVisualSupportAgent cannot be moved directly,
        // yet user items can still be placed cleanly to the left or right of them.
        let mut with_ax = positions.clone();
        with_ax.push(PositionEntry {
            key: "status:com.apple.accessibility.AXVisualSupportAgent::Item-0".to_string(),
            position: 162.0,
        });
        let ax_move_err = solve_midpoint_reorder_ref(
            &with_ax,
            "status:com.apple.accessibility.AXVisualSupportAgent::Item-0",
            Some("module:BentoBox-0"),
            Some("status:com.apple.TextInputMenuAgent::Item-0"),
            DEFAULT_MOVE_BUDGET,
        )
        .expect_err("AXVisualSupportAgent cannot move");
        assert!(matches!(ax_move_err, BarwiseError::ProtectedTarget { .. }));

        let bento_move_err = solve_midpoint_reorder_ref(
            &with_ax,
            "module:BentoBox-0",
            Some("module:Clock"),
            Some("status:com.apple.campo::Item-0"),
            DEFAULT_MOVE_BUDGET,
        )
        .expect_err("Control Center cannot move");
        assert!(matches!(bento_move_err, BarwiseError::ProtectedTarget { .. }));

        let right_of_ax = solve_midpoint_reorder_ref(
            &with_ax,
            "status:com.thirdparty.app-01::Item-0",
            Some("module:BentoBox-0"),
            Some("status:com.apple.accessibility.AXVisualSupportAgent::Item-0"),
            DEFAULT_MOVE_BUDGET,
        )
        .expect("placing an app right of AXVisualSupportAgent must succeed");
        assert!(117.5 < right_of_ax.target_position && right_of_ax.target_position < 162.0);
        assert!(right_of_ax
            .patches
            .iter()
            .all(|p| p.key != "status:com.apple.accessibility.AXVisualSupportAgent::Item-0"));

        // Tight budget of 2 cannot re-space a 3-item tied cluster
        let budget_err = solve_midpoint_reorder_ref(
            &positions,
            "status:com.thirdparty.app-01::Item-0",
            Some("status:com.thirdparty.app-02::Item-0"),
            Some("status:com.thirdparty.app-03::Network_speed"),
            2,
        )
        .expect_err("budget 2 should reject 3-item cluster");
        assert!(matches!(
            budget_err,
            BarwiseError::MoveBudgetExceeded {
                required: 3,
                budget: 2,
                ..
            }
        ));
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]

        #[test]
        fn prop_midpoint_solver_always_satisfies_strict_ordering_and_budget(
            raw_positions in proptest::collection::vec(0.0f64..1000.0, 3..10),
            r_idx in 0usize..10,
            l_idx in 0usize..10,
        ) {
            let count = raw_positions.len();
            let r = r_idx % count;
            let mut l = l_idx % count;
            if l == r {
                l = (r + 1) % count;
            }

            let mut entries = vec![PositionEntry {
                key: "module:Clock".to_string(),
                position: 0.0,
            }];
            for (i, pos) in raw_positions.iter().enumerate() {
                entries.push(PositionEntry {
                    key: format!("status:com.app{i}::Item-0"),
                    position: (*pos * 2.0).round() / 2.0, // encourage realistic 0.5 ties!
                });
            }

            let r_key = format!("status:com.app{r}::Item-0");
            let l_key = format!("status:com.app{l}::Item-0");
            let moved_key = "status:com.moved::Item-0";

            let res = solve_midpoint_reorder_ref(
                &entries,
                moved_key,
                Some(&r_key),
                Some(&l_key),
                DEFAULT_MOVE_BUDGET,
            ).expect("solver should succeed within budget 16");

            prop_assert!(res.patches.len() as u32 <= DEFAULT_MOVE_BUDGET);
            prop_assert!(res.patches.iter().all(|p| p.key != "module:Clock"));
            prop_assert!(res.patches.iter().all(|p| p.position.is_finite() && p.position >= 0.0));

            let mut final_map: BTreeMap<String, f64> =
                entries.into_iter().map(|e| (e.key, e.position)).collect();
            for p in &res.patches {
                final_map.insert(p.key.clone(), p.position);
            }

            let r_final = *final_map.get(&r_key).expect("r");
            let m_final = *final_map.get(moved_key).expect("m");
            let l_final = *final_map.get(&l_key).expect("l");

            prop_assert!(r_final < m_final, "expected r ({r_final}) < m ({m_final})");
            prop_assert!(m_final < l_final, "expected m ({m_final}) < l ({l_final})");
            prop_assert_eq!(final_map.get("module:Clock"), Some(&0.0));
        }
    }
}
