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
    /// The caller supplied invalid input (for example empty text).
    ///
    /// The operation was not attempted; fixing the input and retrying
    /// with valid data is safe.
    #[error("invalid input: {message}")]
    InvalidInput {
        /// Explanatory message describing what was invalid.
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
    fn internal_display_is_explanatory() {
        let error = BarwiseError::Internal {
            message: "journal write failed".to_string(),
        };
        assert_eq!(error.to_string(), "internal error: journal write failed");
    }
}
