#![forbid(unsafe_code)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

//! Phase 0 health/echo API.
//!
//! These functions exist to prove the Rust -> UniFFI -> Swift pipeline
//! before any real domain logic lands in the core.

use crate::error::BarwiseError;

/// Snapshot of core health reported to Swift callers.
#[derive(
    Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize, uniffi::Record,
)]
pub struct CoreHealth {
    /// Version of the `barwise-core` package (from `CARGO_PKG_VERSION`).
    pub version: String,
    /// Target architecture of the running binary (for example `aarch64`).
    pub target_arch: String,
    /// Coarse health status; `"ok"` when the core is operational.
    pub status: String,
}

/// Returns the `barwise-core` package version.
#[uniffi::export]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

/// Returns a populated [`CoreHealth`] snapshot.
#[uniffi::export]
pub fn core_health() -> CoreHealth {
    CoreHealth {
        version: core_version(),
        target_arch: std::env::consts::ARCH.to_string(),
        status: "ok".to_string(),
    }
}

/// Trims `message` and returns it, rejecting empty input.
///
/// Returns [`BarwiseError::InvalidInput`] when `message` is empty or
/// contains only whitespace; otherwise returns the trimmed message.
#[uniffi::export]
pub fn echo_checked(message: String) -> Result<String, BarwiseError> {
    let trimmed = message.trim();
    if trimmed.is_empty() {
        return Err(BarwiseError::InvalidInput {
            message: "message must not be empty or whitespace-only".to_string(),
        });
    }
    Ok(trimmed.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    #[test]
    fn core_version_matches_package_version() {
        assert_eq!(core_version(), env!("CARGO_PKG_VERSION"));
        assert!(!core_version().trim().is_empty());
    }

    #[test]
    fn core_health_is_ok_and_populated() {
        let health = core_health();
        assert_eq!(health.version, env!("CARGO_PKG_VERSION"));
        assert_eq!(health.version, core_version());
        assert_eq!(health.target_arch, std::env::consts::ARCH);
        assert!(!health.target_arch.trim().is_empty());
        assert_eq!(health.status, "ok");
    }

    #[test]
    fn echo_checked_trims_non_empty_input() {
        assert_eq!(
            echo_checked("  hello barwise  ".to_string()),
            Ok("hello barwise".to_string())
        );
        assert_eq!(echo_checked("x".to_string()), Ok("x".to_string()));
    }

    #[test]
    fn echo_checked_rejects_empty_input() {
        assert_eq!(
            echo_checked(String::new()),
            Err(BarwiseError::InvalidInput {
                message: "message must not be empty or whitespace-only".to_string(),
            })
        );
    }

    #[test]
    fn echo_checked_rejects_whitespace_only_input() {
        for input in [" ", "   ", "\t", "\n", " \t\n\r "] {
            let result = echo_checked(input.to_string());
            assert!(
                matches!(result, Err(BarwiseError::InvalidInput { .. })),
                "expected InvalidInput for {input:?}, got {result:?}"
            );
        }
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(64))]

        #[test]
        fn echo_checked_returns_trimmed_message(
            (prefix, core, suffix) in ("[ \\t]*", "[!-~]+", "[ \\t]*")
        ) {
            let input = format!("{prefix}{core}{suffix}");
            prop_assert_eq!(echo_checked(input), Ok(core));
        }

        #[test]
        fn echo_checked_rejects_whitespace_only_messages(s in "[ \\t\\n\\r]*") {
            let result = echo_checked(s);
            prop_assert!(
                matches!(result, Err(BarwiseError::InvalidInput { .. })),
                "expected InvalidInput, got {result:?}"
            );
        }

        #[test]
        fn core_health_is_always_ok(_unused in 0..1u8) {
            let health = core_health();
            prop_assert_eq!(&health.status, "ok");
            prop_assert_eq!(&health.version, &core_version());
            prop_assert!(!health.target_arch.trim().is_empty());
        }
    }
}
