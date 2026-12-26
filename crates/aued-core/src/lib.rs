//! Core editing engine for aued.
//!
//! Text buffer, cursor, selection, undo/redo, search and file I/O live here.
//! The TUI and GUI front ends depend on this crate only.

pub mod browser;
mod buffer;
pub mod crypt;
pub mod encoding;
pub mod export;
pub mod files;
pub mod i18n;
pub mod images;
pub mod recent;
pub mod settings;
pub mod strength;
pub mod unsaved;
mod workspace;

pub use buffer::{Block, BlockMove, Buffer, Caret, PreparedSave, SaveHow};
pub use workspace::{
    GroupSide, TabMatch, TabMatches, Workspace, MAX_COLUMNS, MAX_ROWS, MAX_TAB_MATCHES,
};

pub const NAME: &str = "aued-core";
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
