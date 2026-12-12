//! Core editing engine for aued.
//!
//! Text buffer, cursor, selection, undo/redo, search and file I/O will be
//! implemented here. The TUI and GUI front ends depend on this crate only.

pub const NAME: &str = "aued-core";
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
