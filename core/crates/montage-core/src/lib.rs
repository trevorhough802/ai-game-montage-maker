//! # montage-core
//!
//! Platform-neutral engine for the AI Game Montage Maker.
//!
//! The crate is deliberately UI-agnostic. The Flutter app talks to it through
//! the `montage-ffi` crate (JSON over a C ABI) and the `gmm` CLI uses it
//! directly. Everything that touches the platform (decoding, encoding, GPU
//! selection) goes through [`media::MediaBackend`] and [`hw`] so Android and
//! Windows can plug in different implementations.
//!
//! Module map:
//! - [`geometry`]  normalized rectangles shared by presets, blur and UI
//! - [`preset`]    editable, updatable per-game detection presets
//! - [`detect`]    signal extraction, event detection, multi-kill combos
//! - [`montage`]   turning scored moments into a clip timeline
//! - [`project`]   the cross-platform `.gmmproj` project format
//! - [`blur`]      region blur model
//! - [`hw`]        hardware acceleration probing and encoder choice
//! - [`export`]    render planning (FFmpeg filter graph + encoder args)
//! - [`media`]     media probing / frame + audio sources (FFmpeg backend)
//! - [`engine`]    high-level analyze / export operations
//! - [`ai`]        natural-language edit command schema for AI providers
//! - [`plugin`]    registry so new signal kinds and detectors can be added

pub mod ai;
pub mod blur;
pub mod detect;
pub mod engine;
pub mod error;
pub mod export;
pub mod geometry;
pub mod hw;
pub mod media;
pub mod montage;
pub mod plugin;
pub mod preset;
pub mod project;
pub mod version;

pub use error::{Error, Result};

/// Version of the engine, reported to the UI and written into projects.
pub const ENGINE_VERSION: &str = match option_env!("GMM_ENGINE_VERSION") {
    // Release builds stamp the tag version; local builds use Cargo.toml.
    Some(v) => v,
    None => env!("CARGO_PKG_VERSION"),
};

/// Version of the app <-> engine protocol (the JSON methods in `montage-ffi`).
/// The app only loads a downloaded engine whose ABI matches its own, so an
/// engine can be hot-updated without reinstalling the app as long as this
/// number does not change. Bump it on any breaking change to the methods.
pub const ENGINE_ABI: u32 = 1;
