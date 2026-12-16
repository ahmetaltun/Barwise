#![forbid(unsafe_code)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

//! Surgical binary property list codec for macOS 27 menu bar preferences.
//!
//! Handles two Apple preference schemas verified on macOS 27.2.1 (Build 26B131):
//! 1. `group.com.apple.controlcenter.plist` -> `trackedApplications` (nested binary
//!    plist `Data` containing a flat alternating `[key, entry, ...]` array).
//! 2. `com.apple.MenuBar.plist` -> `TrailingItemPreferredPositions` (dictionary mapping
//!    `"status:<bundle>::<autosave>"` / `"module:<key>"` to finite `f64` distances from
//!    the right edge of the menu bar).
//!
//! # Invariants
//! - **Never synthesize entries** in `trackedApplications` (`MenuBarAgent` owns creation).
//! - **Surgical mutation only:** only `isAllowed` is modified on matched entries; all
//!   unknown fields, unknown key shapes, and unrelated entries are preserved verbatim.
//! - **LoginItem helper resolution:** patches match the outer entry key first, then fall
//!   back to scanning `menuItemLocations` when no direct outer match exists.

use std::collections::BTreeSet;
use std::io::Cursor;

use plist::{Dictionary, Value};
use serde::{Deserialize, Serialize};

use crate::error::BarwiseError;

/// Top-level key in `group.com.apple.controlcenter.plist`.
pub const TRACKED_APPLICATIONS_KEY: &str = "trackedApplications";
/// Top-level key in `com.apple.MenuBar.plist`.
pub const PREFERRED_POSITIONS_KEY: &str = "TrailingItemPreferredPositions";

/// Identity discriminator used inside `trackedApplications` keys, `location`,
/// and `menuItemLocations`.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
pub enum AppKeyKind {
    /// Standard app or helper bundle identifier (`{ bundle: { _0: "com.example.app" } }`).
    Bundle { bundle_id: String },
    /// Unregistered or non-`/Applications` binary (`{ adhocBinary: { _0: { relative: "file://..." } } }`).
    AdhocBinary { relative_url: String },
    /// Forward-compatibility fallback for any future Apple key variant.
    Unknown { description: String },
}

impl AppKeyKind {
    /// Returns the canonical string identifier used for lookup and matching.
    pub fn canonical_id(&self) -> Option<&str> {
        match self {
            Self::Bundle { bundle_id } => Some(bundle_id.as_str()),
            Self::AdhocBinary { relative_url } => Some(relative_url.as_str()),
            Self::Unknown { .. } => None,
        }
    }
}

/// Decoded representation of a single `[key, entry]` pair in `trackedApplications`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TrackedAppEntry {
    /// Canonical outer key from the `[key, entry]` pair.
    pub key: AppKeyKind,
    /// Current `isAllowed` toggle value.
    pub is_allowed: bool,
    /// Optional `location` descriptor.
    pub location: Option<AppKeyKind>,
    /// All status-item owner locations (including LoginItem helpers and adhoc binaries).
    pub menu_item_locations: Vec<AppKeyKind>,
}

/// Requested surgical `isAllowed` change for a single app or helper identifier.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TrackedAppPatch {
    /// Outer bundle ID, adhoc binary relative URL, or LoginItem helper bundle ID.
    pub target_id: String,
    /// Desired `isAllowed` flag (`true` = visible, `false` = hidden).
    pub is_allowed: bool,
}

/// Result of surgically patching `trackedApplications` or `group.com.apple.controlcenter.plist`.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TrackedPatchResult {
    /// Re-encoded binary plist bytes with only matched `isAllowed` booleans modified.
    pub patched_bytes: Vec<u8>,
    /// Canonical outer entry keys whose `isAllowed` value actually changed.
    pub changed_keys: Vec<String>,
    /// Canonical outer entry keys that matched a patch but already had the requested value.
    pub unchanged_keys: Vec<String>,
    /// Patch targets that did not match any existing entry (never synthesized).
    pub not_found_targets: Vec<String>,
}

/// A single slot entry in `TrailingItemPreferredPositions`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct PositionEntry {
    /// Key such as `"status:com.example.app::Item-0"` or `"module:Clock"`.
    pub key: String,
    /// Distance in points from the right edge of the menu bar (`>= 0.0`).
    pub position: f64,
}

/// Decodes a `trackedApplications` nested binary plist `Data` blob.
#[uniffi::export]
pub fn parse_tracked_applications_blob(blob: Vec<u8>) -> Result<Vec<TrackedAppEntry>, BarwiseError> {
    parse_tracked_applications_blob_ref(&blob)
}

/// Borrowed helper for decoding a `trackedApplications` nested binary plist blob.
pub fn parse_tracked_applications_blob_ref(
    blob: &[u8],
) -> Result<Vec<TrackedAppEntry>, BarwiseError> {
    let value = decode_plist_value(blob, "trackedApplications blob")?;
    let items = value
        .as_array()
        .ok_or_else(|| BarwiseError::PlistParse {
            message: "expected trackedApplications root to be a plist array".to_string(),
        })?;

    if items.len() % 2 != 0 {
        return Err(BarwiseError::PlistParse {
            message: format!(
                "expected trackedApplications array to have even length ([key, entry] pairs), found {}",
                items.len()
            ),
        });
    }

    let mut entries = Vec::with_capacity(items.len() / 2);
    for (pair_index, pair) in items.as_chunks::<2>().0.iter().enumerate() {
        let key_dict = pair[0]
            .as_dictionary()
            .ok_or_else(|| BarwiseError::PlistParse {
                message: format!(
                    "trackedApplications key at pair index {pair_index} is not a dictionary"
                ),
            })?;
        let entry_dict = pair[1]
            .as_dictionary()
            .ok_or_else(|| BarwiseError::PlistParse {
                message: format!(
                    "trackedApplications entry at pair index {pair_index} is not a dictionary"
                ),
            })?;

        let key = decode_app_key_kind(key_dict);
        let is_allowed = entry_dict
            .get("isAllowed")
            .and_then(Value::as_boolean)
            .ok_or_else(|| BarwiseError::PlistParse {
                message: format!(
                    "trackedApplications entry at pair index {pair_index} is missing boolean 'isAllowed'"
                ),
            })?;
        let location = entry_dict
            .get("location")
            .and_then(Value::as_dictionary)
            .map(decode_app_key_kind);
        let menu_item_locations = entry_dict
            .get("menuItemLocations")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(Value::as_dictionary)
                    .map(decode_app_key_kind)
                    .collect()
            })
            .unwrap_or_default();

        entries.push(TrackedAppEntry {
            key,
            is_allowed,
            location,
            menu_item_locations,
        });
    }

    Ok(entries)
}

/// Surgically patches `isAllowed` booleans inside a `trackedApplications` nested binary plist blob.
#[uniffi::export]
pub fn patch_tracked_applications_blob(
    blob: Vec<u8>,
    patches: Vec<TrackedAppPatch>,
) -> Result<TrackedPatchResult, BarwiseError> {
    patch_tracked_applications_blob_ref(&blob, &patches)
}

/// Borrowed helper for surgically patching a `trackedApplications` nested binary plist blob.
pub fn patch_tracked_applications_blob_ref(
    blob: &[u8],
    patches: &[TrackedAppPatch],
) -> Result<TrackedPatchResult, BarwiseError> {
    validate_tracked_patches(patches)?;

    let mut value = decode_plist_value(blob, "trackedApplications blob")?;
    let items = value
        .as_array_mut()
        .ok_or_else(|| BarwiseError::PlistParse {
            message: "expected trackedApplications root to be a plist array".to_string(),
        })?;

    if items.len() % 2 != 0 {
        return Err(BarwiseError::PlistParse {
            message: format!(
                "expected trackedApplications array to have even length ([key, entry] pairs), found {}",
                items.len()
            ),
        });
    }

    // Pre-index outer keys and helper menuItemLocations without cloning full entries.
    let pair_count = items.len() / 2;
    let mut pair_meta: Vec<(Option<String>, Vec<String>)> = Vec::with_capacity(pair_count);
    for (pair_index, pair) in items.as_chunks::<2>().0.iter().enumerate() {
        let key_dict = pair[0]
            .as_dictionary()
            .ok_or_else(|| BarwiseError::PlistParse {
                message: format!(
                    "trackedApplications key at pair index {pair_index} is not a dictionary"
                ),
            })?;
        let entry_dict = pair[1]
            .as_dictionary()
            .ok_or_else(|| BarwiseError::PlistParse {
                message: format!(
                    "trackedApplications entry at pair index {pair_index} is not a dictionary"
                ),
            })?;
        if entry_dict.get("isAllowed").and_then(Value::as_boolean).is_none() {
            return Err(BarwiseError::PlistParse {
                message: format!(
                    "trackedApplications entry at pair index {pair_index} is missing boolean 'isAllowed'"
                ),
            });
        }

        let outer_id = decode_app_key_kind(key_dict).canonical_id().map(ToOwned::to_owned);
        let helper_ids = entry_dict
            .get("menuItemLocations")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(Value::as_dictionary)
                    .filter_map(|dict| decode_app_key_kind(dict).canonical_id().map(ToOwned::to_owned))
                    .collect()
            })
            .unwrap_or_default();

        pair_meta.push((outer_id, helper_ids));
    }

    let mut changed_keys = BTreeSet::new();
    let mut unchanged_keys = BTreeSet::new();
    let mut not_found_targets = Vec::new();

    for patch in patches {
        // Pass 1: exact match on outer entry key.
        let mut matched_pair_index = pair_meta
            .iter()
            .position(|(outer_id, _)| outer_id.as_deref() == Some(patch.target_id.as_str()));

        // Pass 2: LoginItem / helper fallback via menuItemLocations.
        if matched_pair_index.is_none() {
            matched_pair_index = pair_meta.iter().position(|(_, helpers)| {
                helpers.iter().any(|helper| helper == &patch.target_id)
            });
        }

        match matched_pair_index {
            Some(pair_index) => {
                let entry_slot = pair_index * 2 + 1;
                let entry_dict = items[entry_slot]
                    .as_dictionary_mut()
                    .ok_or_else(|| BarwiseError::Internal {
                        message: format!(
                            "validated entry dictionary at index {entry_slot} disappeared during patch"
                        ),
                    })?;

                let current = entry_dict
                    .get("isAllowed")
                    .and_then(Value::as_boolean)
                    .ok_or_else(|| BarwiseError::Internal {
                        message: format!(
                            "validated boolean 'isAllowed' at index {entry_slot} disappeared during patch"
                        ),
                    })?;

                let canonical = pair_meta[pair_index]
                    .0
                    .clone()
                    .unwrap_or_else(|| patch.target_id.clone());

                if current != patch.is_allowed {
                    entry_dict.insert("isAllowed".to_string(), Value::Boolean(patch.is_allowed));
                    unchanged_keys.remove(&canonical);
                    changed_keys.insert(canonical);
                } else if !changed_keys.contains(&canonical) {
                    unchanged_keys.insert(canonical);
                }
            }
            None => {
                not_found_targets.push(patch.target_id.clone());
            }
        }
    }

    let patched_bytes = encode_binary_plist(&value, "trackedApplications blob")?;

    Ok(TrackedPatchResult {
        patched_bytes,
        changed_keys: changed_keys.into_iter().collect(),
        unchanged_keys: unchanged_keys.into_iter().collect(),
        not_found_targets,
    })
}

/// Decodes `trackedApplications` from a complete `group.com.apple.controlcenter.plist` file.
#[uniffi::export]
pub fn parse_control_center_plist(plist_bytes: Vec<u8>) -> Result<Vec<TrackedAppEntry>, BarwiseError> {
    parse_control_center_plist_ref(&plist_bytes)
}

/// Borrowed helper for decoding `trackedApplications` from full Control Center plist bytes.
pub fn parse_control_center_plist_ref(
    plist_bytes: &[u8],
) -> Result<Vec<TrackedAppEntry>, BarwiseError> {
    let root = decode_plist_value(plist_bytes, "group.com.apple.controlcenter.plist")?;
    let dict = root
        .as_dictionary()
        .ok_or_else(|| BarwiseError::PlistParse {
            message: "expected group.com.apple.controlcenter.plist root to be a dictionary"
                .to_string(),
        })?;

    let Some(blob_val) = dict.get(TRACKED_APPLICATIONS_KEY) else {
        return Ok(Vec::new());
    };

    let blob = blob_val
        .as_data()
        .ok_or_else(|| BarwiseError::PlistParse {
            message: format!(
                "expected '{TRACKED_APPLICATIONS_KEY}' in group.com.apple.controlcenter.plist to be Data"
            ),
        })?;

    parse_tracked_applications_blob_ref(blob)
}

/// Surgically patches `trackedApplications` inside a complete `group.com.apple.controlcenter.plist`,
/// preserving every other top-level key verbatim.
#[uniffi::export]
pub fn patch_control_center_plist(
    plist_bytes: Vec<u8>,
    patches: Vec<TrackedAppPatch>,
) -> Result<TrackedPatchResult, BarwiseError> {
    patch_control_center_plist_ref(&plist_bytes, &patches)
}

/// Borrowed helper for surgically patching full Control Center plist bytes.
pub fn patch_control_center_plist_ref(
    plist_bytes: &[u8],
    patches: &[TrackedAppPatch],
) -> Result<TrackedPatchResult, BarwiseError> {
    validate_tracked_patches(patches)?;

    let mut root = decode_plist_value(plist_bytes, "group.com.apple.controlcenter.plist")?;
    let dict = root
        .as_dictionary_mut()
        .ok_or_else(|| BarwiseError::PlistParse {
            message: "expected group.com.apple.controlcenter.plist root to be a dictionary"
                .to_string(),
        })?;

    let blob = dict
        .get(TRACKED_APPLICATIONS_KEY)
        .and_then(Value::as_data)
        .ok_or_else(|| BarwiseError::PlistParse {
            message: format!(
                "missing or non-Data '{TRACKED_APPLICATIONS_KEY}' key in group.com.apple.controlcenter.plist"
            ),
        })?;

    let nested_result = patch_tracked_applications_blob_ref(blob, patches)?;
    dict.insert(
        TRACKED_APPLICATIONS_KEY.to_string(),
        Value::Data(nested_result.patched_bytes),
    );

    let outer_bytes = encode_binary_plist(&root, "group.com.apple.controlcenter.plist")?;
    Ok(TrackedPatchResult {
        patched_bytes: outer_bytes,
        changed_keys: nested_result.changed_keys,
        unchanged_keys: nested_result.unchanged_keys,
        not_found_targets: nested_result.not_found_targets,
    })
}

/// Decodes `TrailingItemPreferredPositions` from a complete `com.apple.MenuBar.plist`.
/// Returns an empty list if the key is absent (for example on a brand-new macOS user profile).
#[uniffi::export]
pub fn parse_preferred_positions_plist(
    plist_bytes: Vec<u8>,
) -> Result<Vec<PositionEntry>, BarwiseError> {
    parse_preferred_positions_plist_ref(&plist_bytes)
}

/// Borrowed helper for decoding `TrailingItemPreferredPositions` from full `com.apple.MenuBar.plist`.
pub fn parse_preferred_positions_plist_ref(
    plist_bytes: &[u8],
) -> Result<Vec<PositionEntry>, BarwiseError> {
    let root = decode_plist_value(plist_bytes, "com.apple.MenuBar.plist")?;
    let dict = root
        .as_dictionary()
        .ok_or_else(|| BarwiseError::PlistParse {
            message: "expected com.apple.MenuBar.plist root to be a dictionary".to_string(),
        })?;

    let Some(positions_val) = dict.get(PREFERRED_POSITIONS_KEY) else {
        return Ok(Vec::new());
    };

    let positions_dict = positions_val
        .as_dictionary()
        .ok_or_else(|| BarwiseError::PlistParse {
            message: format!(
                "expected '{PREFERRED_POSITIONS_KEY}' in com.apple.MenuBar.plist to be a dictionary"
            ),
        })?;

    decode_positions_dictionary(positions_dict)
}

/// Decodes a standalone `TrailingItemPreferredPositions` dictionary plist blob
/// (as extracted from `CFPreferencesCopyAppValue`).
#[uniffi::export]
pub fn parse_preferred_positions_dict_blob(
    blob: Vec<u8>,
) -> Result<Vec<PositionEntry>, BarwiseError> {
    let root = decode_plist_value(&blob, "TrailingItemPreferredPositions dictionary")?;
    let dict = root
        .as_dictionary()
        .ok_or_else(|| BarwiseError::PlistParse {
            message: "expected TrailingItemPreferredPositions blob to be a dictionary".to_string(),
        })?;
    decode_positions_dictionary(dict)
}

/// Surgically updates `TrailingItemPreferredPositions` entries inside `com.apple.MenuBar.plist`,
/// preserving all unrelated position keys and all other top-level plist keys verbatim.
#[uniffi::export]
pub fn patch_preferred_positions_plist(
    plist_bytes: Vec<u8>,
    patches: Vec<PositionEntry>,
) -> Result<Vec<u8>, BarwiseError> {
    patch_preferred_positions_plist_ref(&plist_bytes, &patches)
}

/// Borrowed helper for surgically patching `TrailingItemPreferredPositions` in full plist bytes.
pub fn patch_preferred_positions_plist_ref(
    plist_bytes: &[u8],
    patches: &[PositionEntry],
) -> Result<Vec<u8>, BarwiseError> {
    validate_position_patches(patches)?;

    let mut root = decode_plist_value(plist_bytes, "com.apple.MenuBar.plist")?;
    let dict = root
        .as_dictionary_mut()
        .ok_or_else(|| BarwiseError::PlistParse {
            message: "expected com.apple.MenuBar.plist root to be a dictionary".to_string(),
        })?;

    if !dict.contains_key(PREFERRED_POSITIONS_KEY) {
        dict.insert(
            PREFERRED_POSITIONS_KEY.to_string(),
            Value::Dictionary(Dictionary::new()),
        );
    }

    let positions_dict = dict
        .get_mut(PREFERRED_POSITIONS_KEY)
        .and_then(Value::as_dictionary_mut)
        .ok_or_else(|| BarwiseError::PlistParse {
            message: format!(
                "expected '{PREFERRED_POSITIONS_KEY}' in com.apple.MenuBar.plist to be a dictionary"
            ),
        })?;

    for patch in patches {
        positions_dict.insert(patch.key.clone(), Value::Real(patch.position));
    }

    encode_binary_plist(&root, "com.apple.MenuBar.plist")
}

/// Surgically updates a standalone `TrailingItemPreferredPositions` dictionary plist blob
/// (for writing back via `CFPreferencesSetAppValue`). If `blob` is empty, creates a new
/// dictionary containing only `patches`.
#[uniffi::export]
pub fn patch_preferred_positions_dict_blob(
    blob: Vec<u8>,
    patches: Vec<PositionEntry>,
) -> Result<Vec<u8>, BarwiseError> {
    validate_position_patches(&patches)?;

    let mut root = if blob.is_empty() {
        Value::Dictionary(Dictionary::new())
    } else {
        decode_plist_value(&blob, "TrailingItemPreferredPositions dictionary")?
    };

    let dict = root
        .as_dictionary_mut()
        .ok_or_else(|| BarwiseError::PlistParse {
            message: "expected TrailingItemPreferredPositions blob to be a dictionary".to_string(),
        })?;

    for patch in &patches {
        dict.insert(patch.key.clone(), Value::Real(patch.position));
    }

    encode_binary_plist(&root, "TrailingItemPreferredPositions dictionary")
}

// MARK: - Internal helpers

fn decode_plist_value(bytes: &[u8], context: &str) -> Result<Value, BarwiseError> {
    if bytes.is_empty() {
        return Err(BarwiseError::PlistParse {
            message: format!("{context} is empty"),
        });
    }
    Value::from_reader(Cursor::new(bytes)).map_err(|err| BarwiseError::PlistParse {
        message: format!("failed to decode {context}: {err}"),
    })
}

fn encode_binary_plist(value: &Value, context: &str) -> Result<Vec<u8>, BarwiseError> {
    let mut out = Vec::new();
    value
        .to_writer_binary(&mut out)
        .map_err(|err| BarwiseError::PlistPatch {
            message: format!("failed to encode {context} as binary plist: {err}"),
        })?;
    Ok(out)
}

fn decode_app_key_kind(dict: &Dictionary) -> AppKeyKind {
    if let Some(bundle_val) = dict.get("bundle") {
        if let Some(bundle_id) = bundle_val
            .as_dictionary()
            .and_then(|inner| inner.get("_0"))
            .and_then(Value::as_string)
            .or_else(|| bundle_val.as_string())
        {
            return AppKeyKind::Bundle {
                bundle_id: bundle_id.to_string(),
            };
        }
    }

    if let Some(adhoc_val) = dict.get("adhocBinary") {
        if let Some(relative_url) = adhoc_val
            .as_dictionary()
            .and_then(|inner| inner.get("_0"))
            .and_then(|v| {
                v.as_dictionary()
                    .and_then(|d| d.get("relative"))
                    .and_then(Value::as_string)
                    .or_else(|| v.as_string())
            })
            .or_else(|| adhoc_val.as_string())
        {
            return AppKeyKind::AdhocBinary {
                relative_url: relative_url.to_string(),
            };
        }
    }

    // Forward-compatibility fallback for alternative Apple key wrapper names (e.g. macOS 27.3+
    // signedBinary / bundleIdentifier / identifier / url nested under `_0` or directly).
    for candidate_key in ["bundleIdentifier", "identifier", "signedBinary", "url"] {
        if let Some(val) = dict.get(candidate_key) {
            if let Some(extracted) = val
                .as_string()
                .or_else(|| {
                    val.as_dictionary()
                        .and_then(|inner| inner.get("_0"))
                        .and_then(|v| {
                            v.as_string().or_else(|| {
                                v.as_dictionary()
                                    .and_then(|d| d.get("relative"))
                                    .and_then(Value::as_string)
                            })
                        })
                })
                .filter(|s| !s.trim().is_empty())
            {
                if extracted.starts_with("file://") || extracted.contains('/') {
                    return AppKeyKind::AdhocBinary {
                        relative_url: extracted.to_string(),
                    };
                }
                return AppKeyKind::Bundle {
                    bundle_id: extracted.to_string(),
                };
            }
        }
    }

    let keys: Vec<&str> = dict.keys().map(String::as_str).collect();
    AppKeyKind::Unknown {
        description: keys.join(","),
    }
}

fn decode_positions_dictionary(dict: &Dictionary) -> Result<Vec<PositionEntry>, BarwiseError> {
    let mut entries = Vec::with_capacity(dict.len());
    for (key, value) in dict {
        let position = match value {
            Value::Real(v) => *v,
            Value::Integer(int) => {
                if let Some(signed) = int.as_signed() {
                    signed as f64
                } else if let Some(unsigned) = int.as_unsigned() {
                    unsigned as f64
                } else {
                    return Err(BarwiseError::PlistParse {
                        message: format!(
                            "preferred position for '{key}' could not be converted to f64"
                        ),
                    });
                }
            }
            other => {
                return Err(BarwiseError::PlistParse {
                    message: format!(
                        "preferred position for '{key}' expected Real/Integer, found {other:?}"
                    ),
                });
            }
        };

        if !position.is_finite() {
            return Err(BarwiseError::PlistParse {
                message: format!("preferred position for '{key}' is not finite ({position})"),
            });
        }

        entries.push(PositionEntry {
            key: key.clone(),
            position,
        });
    }

    entries.sort_by(|a, b| a.key.cmp(&b.key));
    Ok(entries)
}

fn validate_tracked_patches(patches: &[TrackedAppPatch]) -> Result<(), BarwiseError> {
    for patch in patches {
        if patch.target_id.trim().is_empty() {
            return Err(BarwiseError::InvalidInput {
                message: "tracked application patch target_id must not be empty".to_string(),
            });
        }
    }
    Ok(())
}

fn validate_position_patches(patches: &[PositionEntry]) -> Result<(), BarwiseError> {
    for patch in patches {
        if patch.key.trim().is_empty() {
            return Err(BarwiseError::InvalidInput {
                message: "preferred position patch key must not be empty".to_string(),
            });
        }
        if !patch.position.is_finite() || patch.position < 0.0 {
            return Err(BarwiseError::InvalidInput {
                message: format!(
                    "preferred position for '{}' must be finite and >= 0.0, got {}",
                    patch.key, patch.position
                ),
            });
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn bundle_key_value(bundle_id: &str) -> Value {
        let mut inner = Dictionary::new();
        inner.insert("_0".to_string(), Value::String(bundle_id.to_string()));
        let mut outer = Dictionary::new();
        outer.insert("bundle".to_string(), Value::Dictionary(inner));
        Value::Dictionary(outer)
    }

    fn adhoc_key_value(relative_url: &str) -> Value {
        let mut rel = Dictionary::new();
        rel.insert("relative".to_string(), Value::String(relative_url.to_string()));
        let mut zero = Dictionary::new();
        zero.insert("_0".to_string(), Value::Dictionary(rel));
        let mut outer = Dictionary::new();
        outer.insert("adhocBinary".to_string(), Value::Dictionary(zero));
        Value::Dictionary(outer)
    }

    fn tracked_entry_value(
        is_allowed: bool,
        location: Value,
        menu_item_locations: Vec<Value>,
        extra_field: Option<(&str, Value)>,
    ) -> Value {
        let mut entry = Dictionary::new();
        entry.insert("isAllowed".to_string(), Value::Boolean(is_allowed));
        entry.insert("location".to_string(), location);
        entry.insert(
            "menuItemLocations".to_string(),
            Value::Array(menu_item_locations),
        );
        if let Some((k, v)) = extra_field {
            entry.insert(k.to_string(), v);
        }
        Value::Dictionary(entry)
    }

    /// Mirrors the exact real macOS 27.2.1 (26B131) fixture captured in
    /// `docs/fixtures/macos27_2_1_26B131_sanitized_plists.json`, plus a
    /// LoginItem helper app and unknown extra keys to verify lossless patching.
    fn build_realistic_control_center_plist() -> Vec<u8> {
        let tracked = Value::Array(vec![
            bundle_key_value("com.thirdparty.app-01"),
            tracked_entry_value(
                true,
                bundle_key_value("com.thirdparty.app-01"),
                vec![bundle_key_value("com.thirdparty.app-01")],
                Some(("appleFutureFlag", Value::Integer(42.into()))),
            ),
            bundle_key_value("com.thirdparty.outer-app"),
            tracked_entry_value(
                true,
                bundle_key_value("com.thirdparty.outer-app"),
                vec![bundle_key_value("com.thirdparty.outer-app.StatusHelper")],
                Some(("customMetadata", Value::String("preserve-me".to_string()))),
            ),
            bundle_key_value("com.barwise.app"),
            tracked_entry_value(
                true,
                bundle_key_value("com.barwise.app"),
                vec![adhoc_key_value(
                    "file:///Applications/Barwise.app/Contents/MacOS/Barwise",
                )],
                None,
            ),
        ]);

        let mut nested_bytes = Vec::new();
        tracked
            .to_writer_binary(&mut nested_bytes)
            .expect("encode nested trackedApplications");

        let mut root = Dictionary::new();
        root.insert(
            TRACKED_APPLICATIONS_KEY.to_string(),
            Value::Data(nested_bytes),
        );
        root.insert(
            "unrelatedAppleControlCenterKey".to_string(),
            Value::String("keep-intact".to_string()),
        );

        let mut outer_bytes = Vec::new();
        Value::Dictionary(root)
            .to_writer_binary(&mut outer_bytes)
            .expect("encode outer plist");
        outer_bytes
    }

    fn build_realistic_menubar_plist() -> Vec<u8> {
        let mut positions = Dictionary::new();
        positions.insert("module:Clock".to_string(), Value::Real(0.0));
        positions.insert("module:BentoBox-0".to_string(), Value::Real(117.5));
        positions.insert(
            "status:com.thirdparty.app-02::Item-0".to_string(),
            Value::Real(210.5),
        );
        positions.insert(
            "status:com.thirdparty.app-03::Network_speed".to_string(),
            Value::Real(210.5),
        );
        positions.insert(
            "status:com.thirdparty.app-03::CPU_mini".to_string(),
            Value::Real(469.5),
        );

        let mut root = Dictionary::new();
        root.insert(
            PREFERRED_POSITIONS_KEY.to_string(),
            Value::Dictionary(positions),
        );
        root.insert("otherMenuBarSetting".to_string(), Value::Boolean(true));

        let mut bytes = Vec::new();
        Value::Dictionary(root)
            .to_writer_binary(&mut bytes)
            .expect("encode menu bar plist");
        bytes
    }

    #[test]
    fn parses_realistic_macos27_control_center_plist() {
        let bytes = build_realistic_control_center_plist();
        let entries = parse_control_center_plist_ref(&bytes).expect("parse should succeed");

        assert_eq!(entries.len(), 3);
        assert_eq!(
            entries[0].key,
            AppKeyKind::Bundle {
                bundle_id: "com.thirdparty.app-01".to_string()
            }
        );
        assert!(entries[0].is_allowed);

        assert_eq!(
            entries[1].menu_item_locations,
            vec![AppKeyKind::Bundle {
                bundle_id: "com.thirdparty.outer-app.StatusHelper".to_string()
            }]
        );

        assert_eq!(
            entries[2].menu_item_locations,
            vec![AppKeyKind::AdhocBinary {
                relative_url: "file:///Applications/Barwise.app/Contents/MacOS/Barwise".to_string()
            }]
        );
    }

    #[test]
    fn patches_direct_bundle_and_login_item_helper_while_preserving_unknown_fields() {
        let bytes = build_realistic_control_center_plist();
        let result = patch_control_center_plist_ref(
            &bytes,
            &[
                TrackedAppPatch {
                    target_id: "com.thirdparty.app-01".to_string(),
                    is_allowed: false,
                },
                // Matched via menuItemLocations (LoginItem helper)
                TrackedAppPatch {
                    target_id: "com.thirdparty.outer-app.StatusHelper".to_string(),
                    is_allowed: false,
                },
                // Unknown app must NEVER be synthesized
                TrackedAppPatch {
                    target_id: "com.does.not.exist".to_string(),
                    is_allowed: false,
                },
            ],
        )
        .expect("patch should succeed");

        assert_eq!(
            result.changed_keys,
            vec![
                "com.thirdparty.app-01".to_string(),
                "com.thirdparty.outer-app".to_string()
            ]
        );
        assert!(result.unchanged_keys.is_empty());
        assert_eq!(
            result.not_found_targets,
            vec!["com.does.not.exist".to_string()]
        );

        // Verify outer unknown key & nested unknown fields survived verbatim
        let patched_root =
            Value::from_reader(Cursor::new(&result.patched_bytes)).expect("decode patched outer");
        let root_dict = patched_root.as_dictionary().expect("outer dict");
        assert_eq!(
            root_dict.get("unrelatedAppleControlCenterKey"),
            Some(&Value::String("keep-intact".to_string()))
        );

        let nested_blob = root_dict
            .get(TRACKED_APPLICATIONS_KEY)
            .and_then(Value::as_data)
            .expect("nested data");
        let nested_val = Value::from_reader(Cursor::new(nested_blob)).expect("decode nested");
        let nested_arr = nested_val.as_array().expect("nested array");
        assert_eq!(nested_arr.len(), 6); // Never synthesized a 4th entry

        let entry0 = nested_arr[1].as_dictionary().expect("entry0");
        assert_eq!(entry0.get("isAllowed"), Some(&Value::Boolean(false)));
        assert_eq!(
            entry0.get("appleFutureFlag"),
            Some(&Value::Integer(42.into()))
        );

        let entry1 = nested_arr[3].as_dictionary().expect("entry1");
        assert_eq!(entry1.get("isAllowed"), Some(&Value::Boolean(false)));
        assert_eq!(
            entry1.get("customMetadata"),
            Some(&Value::String("preserve-me".to_string()))
        );

        // Untouched entry 2 remains allowed
        let entry2 = nested_arr[5].as_dictionary().expect("entry2");
        assert_eq!(entry2.get("isAllowed"), Some(&Value::Boolean(true)));
    }

    #[test]
    fn parses_and_patches_preferred_positions_losslessly() {
        let bytes = build_realistic_menubar_plist();
        let parsed = parse_preferred_positions_plist_ref(&bytes).expect("parse positions");
        assert_eq!(parsed.len(), 5);
        assert!(parsed
            .iter()
            .any(|p| p.key == "status:com.thirdparty.app-02::Item-0" && p.position == 210.5));

        let patched = patch_preferred_positions_plist_ref(
            &bytes,
            &[PositionEntry {
                key: "status:com.thirdparty.app-02::Item-0".to_string(),
                position: 225.0,
            }],
        )
        .expect("patch positions");

        let root = Value::from_reader(Cursor::new(&patched)).expect("decode patched");
        let root_dict = root.as_dictionary().expect("root dict");
        assert_eq!(
            root_dict.get("otherMenuBarSetting"),
            Some(&Value::Boolean(true))
        );

        let reparsed = parse_preferred_positions_plist_ref(&patched).expect("reparse positions");
        assert_eq!(reparsed.len(), 5);
        assert!(reparsed
            .iter()
            .any(|p| p.key == "status:com.thirdparty.app-02::Item-0" && p.position == 225.0));
        assert!(reparsed
            .iter()
            .any(|p| p.key == "status:com.thirdparty.app-03::Network_speed" && p.position == 210.5));
    }

    #[test]
    fn rejects_odd_tracked_array_and_non_finite_positions() {
        let mut bad_nested = Vec::new();
        Value::Array(vec![bundle_key_value("com.orphan.only")])
            .to_writer_binary(&mut bad_nested)
            .expect("encode bad");
        let err = parse_tracked_applications_blob_ref(&bad_nested)
            .expect_err("odd array must fail cleanly");
        assert!(matches!(err, BarwiseError::PlistParse { .. }));

        let bytes = build_realistic_menubar_plist();
        let nan_err = patch_preferred_positions_plist_ref(
            &bytes,
            &[PositionEntry {
                key: "status:foo::Item-0".to_string(),
                position: f64::NAN,
            }],
        )
        .expect_err("NaN must fail");
        assert!(matches!(nan_err, BarwiseError::InvalidInput { .. }));

        let neg_err = patch_preferred_positions_plist_ref(
            &bytes,
            &[PositionEntry {
                key: "status:foo::Item-0".to_string(),
                position: -1.0,
            }],
        )
        .expect_err("negative position must fail");
        assert!(matches!(neg_err, BarwiseError::InvalidInput { .. }));
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]

        #[test]
        fn prop_tracked_patch_preserves_all_unrelated_entries_and_unknown_fields(
            initial_flags in proptest::collection::vec(any::<bool>(), 2..8),
            target_idx in 0usize..8,
            new_flag in any::<bool>(),
            extra_token in "[a-zA-Z0-9_-]{1,16}"
        ) {
            let count = initial_flags.len();
            let chosen = target_idx % count;

            let mut arr = Vec::with_capacity(count * 2);
            for (i, allowed) in initial_flags.iter().enumerate() {
                let id = format!("com.prop.app{i}");
                arr.push(bundle_key_value(&id));
                arr.push(tracked_entry_value(
                    *allowed,
                    bundle_key_value(&id),
                    vec![bundle_key_value(&id)],
                    Some(("opaqueTag", Value::String(format!("{extra_token}-{i}")))),
                ));
            }

            let mut blob = Vec::new();
            Value::Array(arr).to_writer_binary(&mut blob).expect("encode");

            let patch_id = format!("com.prop.app{chosen}");
            let res = patch_tracked_applications_blob_ref(
                &blob,
                &[TrackedAppPatch {
                    target_id: patch_id,
                    is_allowed: new_flag,
                }],
            ).expect("patch must succeed");

            let decoded = Value::from_reader(Cursor::new(&res.patched_bytes)).expect("decode");
            let items = decoded.as_array().expect("array");
            prop_assert_eq!(items.len(), count * 2);

            for (i, orig) in initial_flags.iter().enumerate() {
                let entry = items[i * 2 + 1].as_dictionary().expect("entry dict");
                let expected = if i == chosen { new_flag } else { *orig };
                prop_assert_eq!(entry.get("isAllowed"), Some(&Value::Boolean(expected)));
                prop_assert_eq!(
                    entry.get("opaqueTag"),
                    Some(&Value::String(format!("{extra_token}-{i}")))
                );
            }
        }

        #[test]
        fn prop_preferred_positions_patch_preserves_unrelated_keys(
            base_positions in proptest::collection::vec(0.0f64..2000.0, 2..10),
            patch_idx in 0usize..10,
            new_pos in 0.0f64..2000.0,
        ) {
            let count = base_positions.len();
            let chosen = patch_idx % count;

            let mut pos_dict = Dictionary::new();
            for (i, pos) in base_positions.iter().enumerate() {
                pos_dict.insert(format!("status:com.prop.app{i}::Item-0"), Value::Real(*pos));
            }
            let mut root = Dictionary::new();
            root.insert(PREFERRED_POSITIONS_KEY.to_string(), Value::Dictionary(pos_dict));
            root.insert("preserveTop".to_string(), Value::Integer(99.into()));

            let mut bytes = Vec::new();
            Value::Dictionary(root).to_writer_binary(&mut bytes).expect("encode");

            let patched = patch_preferred_positions_plist_ref(
                &bytes,
                &[PositionEntry {
                    key: format!("status:com.prop.app{chosen}::Item-0"),
                    position: new_pos,
                }],
            ).expect("patch");

            let reparsed = parse_preferred_positions_plist_ref(&patched).expect("reparse");
            prop_assert_eq!(reparsed.len(), count);
            for (i, orig) in base_positions.iter().enumerate() {
                let key = format!("status:com.prop.app{i}::Item-0");
                let found = reparsed.iter().find(|e| e.key == key).expect("key exists");
                let expected = if i == chosen { new_pos } else { *orig };
                prop_assert!((found.position - expected).abs() < 1e-9);
            }
        }
    }
}
