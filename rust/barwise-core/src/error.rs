#![forbid(unsafe_code)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

//! Error types for the Barwise core.
//!
//! Every fallible operation exposed over UniFFI returns [`BarwiseError`]
//! so Swift callers receive a typed, explanatory error instead of a
//! panic or an opaque failure.

/// Errors returned by Barwise core operations.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum BarwiseError {
    /// The caller supplied invalid input (for example empty text or non-finite coordinates).
    ///
    /// The operation was not attempted; fixing the input and retrying
    /// with valid data is safe.
    #[error("invalid input: {message}")]
    InvalidInput {
        /// Explanatory message describing what was invalid.
        message: String,
    },
    /// A macOS property list could not be decoded or did not match the expected schema.
    #[error("plist parse error: {message}")]
    PlistParse {
        /// Explanatory message describing the plist decoding or schema problem.
        message: String,
    },
    /// A surgical plist patch could not be encoded or applied safely.
    #[error("plist patch error: {message}")]
    PlistPatch {
        /// Explanatory message describing why the patch failed.
        message: String,
    },
    /// The requested target was not found in the existing plist entries.
    #[error("entry not found for '{target}': {message}")]
    EntryNotFound {
        /// Identifier that was searched.
        target: String,
        /// Explanatory message describing how to resolve the missing entry.
        message: String,
    },
    /// An operation tried to hide or mutate a protected system/Barwise target.
    #[error("protected target '{target}': {message}")]
    ProtectedTarget {
        /// Canonical identifier of the protected target.
        target: String,
        /// Explanatory message describing why this target cannot be hidden or moved.
        message: String,
    },
    /// Reordering required modifying more plist keys than the anti-thrashing move budget allows.
    #[error("move budget exceeded (needed {required}, budget {budget}): {message}")]
    MoveBudgetExceeded {
        /// Number of keys that would need to change.
        required: u32,
        /// Maximum allowed key mutations for a single reorder operation.
        budget: u32,
        /// Explanatory message describing the conflict.
        message: String,
    },
    /// Reading or atomically writing the crash-recovery journal failed.
    #[error("recovery journal I/O error: {message}")]
    JournalIo {
        /// Explanatory message describing the filesystem failure.
        message: String,
    },
    /// The on-disk crash-recovery journal is truncated, malformed, or incompatible.
    #[error("recovery journal corrupt: {message}")]
    JournalCorrupt {
        /// Explanatory message describing the corruption and safe recovery step.
        message: String,
    },
    /// Reading or atomically persisting Barwise layout/engine configuration failed.
    #[error("state persistence error: {message}")]
    StatePersistence {
        /// Explanatory message describing what failed during config load/save.
        message: String,
    },
    /// A persisted or imported file uses an unsupported schema version.
    #[error("unsupported schema version {found} (supported: {supported}): {message}")]
    SchemaVersionUnsupported {
        /// Schema version found in the file.
        found: u32,
        /// Highest schema version supported by this build of Barwise.
        supported: u32,
        /// Explanatory message guiding the user.
        message: String,
    },
    /// Importing or validating a `.barwise.json` configuration bundle failed.
    #[error("config import error: {message}")]
    ConfigImport {
        /// Explanatory message describing why the import was rejected.
        message: String,
    },
    /// An internal error occurred inside the core.
    ///
    /// The input may have been valid; this indicates a bug or an
    /// inconsistent internal state rather than a caller mistake.
    #[error("internal error: {message}")]
    Internal {
        /// Explanatory message describing the internal failure.
        message: String,
    },
}

#[cfg(test)]
mod tests {
    use super::BarwiseError;

    #[test]
    fn invalid_input_display_is_explanatory() {
        let error = BarwiseError::InvalidInput {
            message: "message must not be empty".to_string(),
        };
        assert_eq!(
            error.to_string(),
            "invalid input: message must not be empty"
        );
    }

    #[test]
    fn protected_target_display_is_explanatory() {
        let error = BarwiseError::ProtectedTarget {
            target: "com.barwise.app".to_string(),
            message: "Barwise cannot hide its own menu bar anchor".to_string(),
        };
        assert_eq!(
            error.to_string(),
            "protected target 'com.barwise.app': Barwise cannot hide its own menu bar anchor"
        );
    }

    #[test]
    fn move_budget_exceeded_display_is_explanatory() {
        let error = BarwiseError::MoveBudgetExceeded {
            required: 20,
            budget: 16,
            message: "too many tied neighbors to re-space safely".to_string(),
        };
        assert_eq!(
            error.to_string(),
            "move budget exceeded (needed 20, budget 16): too many tied neighbors to re-space safely"
        );
    }

    #[test]
    fn internal_display_is_explanatory() {
        let error = BarwiseError::Internal {
            message: "journal write failed".to_string(),
        };
        assert_eq!(error.to_string(), "internal error: journal write failed");
    }
}
