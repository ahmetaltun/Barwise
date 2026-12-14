#![deny(unsafe_code)]

//! Barwise Rust core.
//!
//! Platform-independent domain logic exposed to Swift via UniFFI.
//! Phase 0 exposes only a minimal health/echo API so the Swift FFI
//! pipeline (staticlib + generated bindings) can be verified end to end
//! before any layout, journal, or theme logic is added.

uniffi::setup_scaffolding!();

pub mod error;
pub mod health;

pub use error::BarwiseError;
pub use health::{CoreHealth, core_health, core_version, echo_checked};
