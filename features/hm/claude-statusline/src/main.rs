//! claude-statusline: Claude Code statusLine command.
//!
//! Reads the session JSON on stdin and prints one status line (several rows
//! when $COLUMNS is narrow), with no trailing newline. CCSTATUS_EMOJI=0
//! switches to text labels. State lives in ~/.claude.

use claude_statusline::{render, Ctx};
use std::io::{Read, Write};
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

fn home() -> PathBuf {
    match std::env::var_os("HOME") {
        Some(h) if !h.is_empty() => PathBuf::from(h),
        _ => std::env::home_dir().unwrap_or_else(|| PathBuf::from(".")),
    }
}

fn main() {
    let mut raw = Vec::new();
    let _ = std::io::stdin().read_to_end(&mut raw);
    let now_ms = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as u64);
    let columns = std::env::var("COLUMNS")
        .ok()
        .and_then(|c| c.trim().parse::<i64>().ok())
        .filter(|c| *c > 0)
        .map_or(0, |c| c as usize);
    let ctx = Ctx {
        claude_dir: home().join(".claude"),
        now_ms,
        today: chrono::Local::now().date_naive(),
        emoji: std::env::var("CCSTATUS_EMOJI").map_or(true, |v| v == "1"),
        columns,
    };
    let out = render(&raw, &ctx);
    let _ = std::io::stdout().lock().write_all(out.as_bytes());
}
