//! Per-session state: duration of the last assistant message and idle time.
//!
//! `<claude>/.statusline-state-<sid>` holds `api|anchor|took`: the session's
//! cumulative API time, the wall-clock ms of the last new message and that
//! message's duration. A change in cumulative API time marks a new message.

use crate::value::to_int_str;
use std::fs;
use std::path::{Path, PathBuf};

/// Session id reduced to ASCII alphanumerics, '_' and '-'; never empty, so it
/// cannot name a path outside the claude dir.
pub fn sanitize_sid(raw: &str) -> String {
    let sid: String = raw
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-')
        .collect();
    if sid.is_empty() {
        "default".into()
    } else {
        sid
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct Timing {
    /// A message was seen in this session (state file exists or just written).
    pub have_msg: bool,
    /// Duration of the last message, ms.
    pub took: u64,
    /// Time since the last message, ms.
    pub since: u64,
}

fn state_path(claude_dir: &Path, sid: &str) -> PathBuf {
    claude_dir.join(format!(".statusline-state-{sid}"))
}

/// Read, and on a new message rewrite, the session state. Also keeps the
/// raw payload of the latest message in statusline-last-input.json. Write
/// errors are ignored: the status line still prints.
pub fn update_state(claude_dir: &Path, sid: &str, cur_api: u64, now_ms: u64, raw: &[u8]) -> Timing {
    let path = state_path(claude_dir, sid);
    let (mut prev_api, mut anchor, mut took, mut have_msg) = (0, now_ms, 0, false);
    if let Ok(bytes) = fs::read(&path) {
        let text = String::from_utf8_lossy(&bytes);
        let line = text.lines().next().unwrap_or("").trim();
        let mut parts = line.split('|').map(to_int_str);
        prev_api = parts.next().unwrap_or(0);
        anchor = parts.next().unwrap_or(0);
        took = parts.next().unwrap_or(0);
        have_msg = true;
    }
    if cur_api != prev_api {
        took = cur_api.saturating_sub(prev_api);
        anchor = now_ms;
        have_msg = true;
        let _ = fs::write(&path, format!("{cur_api}|{anchor}|{took}"));
        let _ = fs::write(claude_dir.join("statusline-last-input.json"), raw);
    }
    Timing {
        have_msg,
        took,
        since: now_ms.saturating_sub(anchor),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn state(dir: &Path, sid: &str) -> PathBuf {
        dir.join(format!(".statusline-state-{sid}"))
    }

    #[test]
    fn sid_filter() {
        assert_eq!(sanitize_sid("a/b..c"), "abc");
        assert_eq!(sanitize_sid(""), "default");
        assert_eq!(sanitize_sid("../.."), "default");
        assert_eq!(sanitize_sid("x\u{e9}y_-1"), "xy_-1");
    }

    #[test]
    fn first_call_no_api() {
        let t = tempfile::tempdir().unwrap();
        let got = update_state(t.path(), "s", 0, 5000, b"{}");
        assert_eq!(
            got,
            Timing {
                have_msg: false,
                took: 0,
                since: 0
            }
        );
        assert!(!state(t.path(), "s").exists());
        assert!(!t.path().join("statusline-last-input.json").exists());
    }

    #[test]
    fn new_message() {
        let t = tempfile::tempdir().unwrap();
        fs::write(state(t.path(), "s"), "1000|5000|0").unwrap();
        let got = update_state(t.path(), "s", 4000, 9000, b"{\"x\":1}");
        assert_eq!(
            got,
            Timing {
                have_msg: true,
                took: 3000,
                since: 0
            }
        );
        assert_eq!(
            fs::read_to_string(state(t.path(), "s")).unwrap(),
            "4000|9000|3000"
        );
        assert_eq!(
            fs::read(t.path().join("statusline-last-input.json")).unwrap(),
            b"{\"x\":1}"
        );
    }

    #[test]
    fn first_message_without_state() {
        let t = tempfile::tempdir().unwrap();
        let got = update_state(t.path(), "s", 700, 9000, b"{}");
        assert_eq!(
            got,
            Timing {
                have_msg: true,
                took: 700,
                since: 0
            }
        );
        assert_eq!(
            fs::read_to_string(state(t.path(), "s")).unwrap(),
            "700|9000|700"
        );
    }

    #[test]
    fn idle_tick() {
        let t = tempfile::tempdir().unwrap();
        fs::write(state(t.path(), "s"), "4000|9000|3000").unwrap();
        let got = update_state(t.path(), "s", 4000, 21000, b"{}");
        assert_eq!(
            got,
            Timing {
                have_msg: true,
                took: 3000,
                since: 12000
            }
        );
        assert_eq!(
            fs::read_to_string(state(t.path(), "s")).unwrap(),
            "4000|9000|3000"
        );
    }

    #[test]
    fn api_went_down() {
        let t = tempfile::tempdir().unwrap();
        fs::write(state(t.path(), "s"), "4000|9000|3000").unwrap();
        let got = update_state(t.path(), "s", 100, 21000, b"{}");
        assert_eq!(
            got,
            Timing {
                have_msg: true,
                took: 0,
                since: 0
            }
        );
    }

    #[test]
    fn corrupt_state() {
        let t = tempfile::tempdir().unwrap();
        fs::write(state(t.path(), "s"), "12|x").unwrap();
        let got = update_state(t.path(), "s", 12, 50, b"{}");
        assert_eq!(
            got,
            Timing {
                have_msg: true,
                took: 0,
                since: 50
            }
        );
    }

    #[test]
    fn empty_state_file() {
        let t = tempfile::tempdir().unwrap();
        fs::write(state(t.path(), "s"), "").unwrap();
        let got = update_state(t.path(), "s", 0, 777, b"{}");
        assert_eq!(
            got,
            Timing {
                have_msg: true,
                took: 0,
                since: 777
            }
        );
    }

    #[test]
    fn unwritable_dir_still_reports() {
        let got = update_state(Path::new("/nonexistent/claude"), "s", 10, 99, b"{}");
        assert_eq!(
            got,
            Timing {
                have_msg: true,
                took: 10,
                since: 0
            }
        );
    }
}
