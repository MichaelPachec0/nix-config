//! Claude Code status line: a native port of ~/.claude/statusline.py.
pub mod billing;
pub mod fmt;
pub mod git;
pub mod render;
pub mod timing;
pub mod value;
pub use render::{render, Ctx};
