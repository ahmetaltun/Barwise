#![forbid(unsafe_code)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

//! Ultra-fast fuzzy item search powered by `nucleo-matcher` (`2.5` / `D1`).
//!
//! Ranks manageable items across `Visible`, `Hidden`, and `AlwaysHidden` sections
//! with deterministic tie-breaking, `Hidden`-first empty-query listing, and exact
//! title match indices for live UI character highlighting.

use nucleo_matcher::pattern::{AtomKind, CaseMatching, Normalization, Pattern};
use nucleo_matcher::{Config, Matcher, Utf32Str};
use serde::{Deserialize, Serialize};

use crate::layout::{Section, VisibilityTarget};

/// Input item indexed by Quick Keyboard Search (`D1`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct SearchableItem {
    /// Stable UI identifier (e.g., `"app:com.barwise.fakeitems::FakeStatic"` or `"sys:WiFi"`).
    pub id: String,
    pub target: VisibilityTarget,
    /// Primary display title shown in the search palette (e.g., `"FakeItems — Static Menu"`).
    pub title: String,
    /// Secondary subtitle (e.g., bundle ID or system control description).
    pub subtitle: String,
    pub section: Section,
    /// Additional searchable aliases/tags (e.g., `"hidden"`, `"wifi"`, `"audio"`).
    pub keywords: Vec<String>,
}

/// Ranked fuzzy search hit with matched UTF-32 character indices in `title`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct SearchMatch {
    pub id: String,
    pub target: VisibilityTarget,
    pub title: String,
    pub subtitle: String,
    pub section: Section,
    pub score: u32,
    /// Zero-based character indices in `title` that matched the query (for UI highlights).
    pub title_match_indices: Vec<u32>,
}

/// Priority bucket when `query` is empty or scores tie: `Hidden` first, then `AlwaysHidden`, then `Visible`.
fn section_priority(section: Section) -> u8 {
    match section {
        Section::Hidden => 0,
        Section::AlwaysHidden => 1,
        Section::Visible => 2,
    }
}

/// Fuzzy-searches `items` against `query` using `nucleo-matcher`.
///
/// - When `query` is blank, returns items ordered with `Hidden` first, then `AlwaysHidden`,
///   then `Visible`, sorted alphabetically within each section.
/// - When `query` is non-empty, scores `title` (with exact match indices), `subtitle`,
///   and `keywords`, returning highest-scoring matches first.
/// - If `limit > 0`, caps the returned list at `limit`.
#[uniffi::export]
pub fn fuzzy_search_items(
    query: String,
    items: Vec<SearchableItem>,
    limit: u32,
) -> Vec<SearchMatch> {
    let trimmed = query.trim();

    if trimmed.is_empty() {
        let mut results: Vec<SearchMatch> = items
            .into_iter()
            .map(|item| SearchMatch {
                id: item.id,
                target: item.target,
                title: item.title,
                subtitle: item.subtitle,
                section: item.section,
                score: 0,
                title_match_indices: Vec::new(),
            })
            .collect();

        results.sort_by(|a, b| {
            section_priority(a.section)
                .cmp(&section_priority(b.section))
                .then_with(|| a.title.to_lowercase().cmp(&b.title.to_lowercase()))
                .then_with(|| a.id.cmp(&b.id))
        });

        if limit > 0 {
            results.truncate(limit as usize);
        }
        return results;
    }

    let mut matcher = Matcher::new(Config::DEFAULT);
    let pattern = Pattern::new(
        trimmed,
        CaseMatching::Ignore,
        Normalization::Smart,
        AtomKind::Fuzzy,
    );

    let mut haystack_buf: Vec<char> = Vec::new();
    let mut indices_buf: Vec<u32> = Vec::new();
    let mut matches: Vec<SearchMatch> = Vec::new();

    for item in items {
        indices_buf.clear();
        let title_haystack = Utf32Str::new(&item.title, &mut haystack_buf);
        let title_score = pattern.indices(title_haystack, &mut matcher, &mut indices_buf);

        let subtitle_haystack = Utf32Str::new(&item.subtitle, &mut haystack_buf);
        let subtitle_score = pattern.score(subtitle_haystack, &mut matcher);

        let mut best_keyword_score: Option<u32> = None;
        for kw in &item.keywords {
            let kw_haystack = Utf32Str::new(kw, &mut haystack_buf);
            if let Some(score) = pattern.score(kw_haystack, &mut matcher) {
                best_keyword_score = Some(best_keyword_score.map_or(score, |prev| prev.max(score)));
            }
        }

        // Combine weighted field scores: title matches take priority over subtitle/keyword matches.
        let combined_score = match (title_score, subtitle_score, best_keyword_score) {
            (Some(t), s, k) => {
                // Boost direct title hits cleanly above pure subtitle/keyword hits.
                let bonus = s.unwrap_or(0) / 8 + k.unwrap_or(0) / 10;
                Some(t.saturating_mul(2).saturating_add(bonus).saturating_add(100))
            }
            (None, Some(s), k) => Some(s.saturating_add(k.unwrap_or(0) / 4)),
            (None, None, Some(k)) => Some(k),
            (None, None, None) => None,
        };

        if let Some(score) = combined_score {
            let title_indices = if title_score.is_some() {
                let mut sorted = indices_buf.clone();
                sorted.sort_unstable();
                sorted.dedup();
                sorted
            } else {
                Vec::new()
            };

            matches.push(SearchMatch {
                id: item.id,
                target: item.target,
                title: item.title,
                subtitle: item.subtitle,
                section: item.section,
                score,
                title_match_indices: title_indices,
            });
        }
    }

    matches.sort_by(|a, b| {
        b.score
            .cmp(&a.score)
            .then_with(|| section_priority(a.section).cmp(&section_priority(b.section)))
            .then_with(|| a.title.to_lowercase().cmp(&b.title.to_lowercase()))
            .then_with(|| a.id.cmp(&b.id))
    });

    if limit > 0 {
        matches.truncate(limit as usize);
    }

    matches
}

#[cfg(test)]
mod tests {
    use std::time::Instant;

    use proptest::prelude::*;

    use super::*;
    use crate::layout::SystemControlId;

    fn sample_items() -> Vec<SearchableItem> {
        vec![
            SearchableItem {
                id: "app:com.visible.one".to_string(),
                target: VisibilityTarget::App {
                    id: "com.visible.one".to_string(),
                },
                title: "Alpha Visible".to_string(),
                subtitle: "com.visible.one".to_string(),
                section: Section::Visible,
                keywords: vec!["visible".to_string()],
            },
            SearchableItem {
                id: "app:com.barwise.fakeitems::FakeStatic".to_string(),
                target: VisibilityTarget::App {
                    id: "com.barwise.fakeitems".to_string(),
                },
                title: "FakeItems — Static Menu".to_string(),
                subtitle: "com.barwise.fakeitems".to_string(),
                section: Section::Hidden,
                keywords: vec!["hidden".to_string(), "static".to_string()],
            },
            SearchableItem {
                id: "sys:WiFi".to_string(),
                target: VisibilityTarget::SystemControl {
                    control: SystemControlId::Wifi,
                },
                title: "Wi-Fi".to_string(),
                subtitle: "System Control".to_string(),
                section: Section::AlwaysHidden,
                keywords: vec!["network".to_string(), "wireless".to_string()],
            },
        ]
    }

    #[test]
    fn empty_query_orders_hidden_then_always_hidden_then_visible() {
        let results = fuzzy_search_items("   ".to_string(), sample_items(), 0);
        assert_eq!(results.len(), 3);
        assert_eq!(results[0].section, Section::Hidden);
        assert_eq!(results[1].section, Section::AlwaysHidden);
        assert_eq!(results[2].section, Section::Visible);
        assert!(results[0].title_match_indices.is_empty());
    }

    #[test]
    fn fuzzy_query_ranks_title_hits_and_returns_valid_match_indices() {
        let results = fuzzy_search_items("fkst".to_string(), sample_items(), 10);
        assert_eq!(results.len(), 1);
        assert_eq!(results[0].id, "app:com.barwise.fakeitems::FakeStatic");
        assert!(!results[0].title_match_indices.is_empty());
        let title_len = results[0].title.chars().count() as u32;
        assert!(results[0].title_match_indices.iter().all(|&i| i < title_len));
    }

    #[test]
    fn keyword_match_finds_wifi_by_wireless_alias() {
        let results = fuzzy_search_items("wireless".to_string(), sample_items(), 10);
        assert_eq!(results.len(), 1);
        assert_eq!(results[0].id, "sys:WiFi");
    }

    #[test]
    fn mixed_case_rec_matches_rectangle_and_not_fakeitems() {
        let mut items = sample_items();
        items.push(SearchableItem {
            id: "app:com.knollsoft.Rectangle::0".to_string(),
            target: VisibilityTarget::App {
                id: "com.knollsoft.Rectangle".to_string(),
            },
            title: "Rectangle".to_string(),
            subtitle: "com.knollsoft.Rectangle".to_string(),
            section: Section::Hidden,
            keywords: vec!["hidden".to_string()],
        });

        let results = fuzzy_search_items("Rec".to_string(), items, 10);
        assert_eq!(results.len(), 1);
        assert_eq!(results[0].title, "Rectangle");
        assert_eq!(results[0].title_match_indices, vec![0, 1, 2]);
    }

    #[test]
    fn search_500_items_completes_well_under_latency_budget() {
        let items: Vec<SearchableItem> = (0..500)
            .map(|i| SearchableItem {
                id: format!("app:com.bench.item{i}"),
                target: VisibilityTarget::App {
                    id: format!("com.bench.item{i}"),
                },
                title: format!("Benchmark Utility App {i}"),
                subtitle: format!("com.bench.item{i}"),
                section: if i % 3 == 0 {
                    Section::Hidden
                } else if i % 3 == 1 {
                    Section::AlwaysHidden
                } else {
                    Section::Visible
                },
                keywords: vec!["utility".to_string(), format!("tag{i}")],
            })
            .collect();

        let start = Instant::now();
        let results = fuzzy_search_items("bua42".to_string(), items, 20);
        let elapsed_ms = start.elapsed().as_millis();

        assert!(!results.is_empty());
        assert!(results.len() <= 20);
        assert!(
            elapsed_ms < 50,
            "500-item fuzzy search took {elapsed_ms}ms (expected < 50ms even in debug)"
        );
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]

        #[test]
        fn prop_fuzzy_search_indices_always_in_bounds_and_limit_respected(
            query in "[a-zA-Z0-9 ]{0,12}",
            limit in 0u32..10,
        ) {
            let items = sample_items();
            let results = fuzzy_search_items(query, items, limit);
            if limit > 0 {
                prop_assert!(results.len() <= limit as usize);
            }
            for hit in &results {
                let char_count = hit.title.chars().count() as u32;
                for &idx in &hit.title_match_indices {
                    prop_assert!(idx < char_count);
                }
            }
        }
    }
}
