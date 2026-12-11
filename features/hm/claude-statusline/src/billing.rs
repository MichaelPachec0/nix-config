//! Next subscription renewal from ~/.claude/.statusline-billing.
//!
//! The file holds KEY=VALUE lines: BILLING_DATE (YYYY-MM-DD anchor) and
//! BILLING_CYCLE (monthly by default, or yearly/annual/year). The anchor is
//! rolled forward to the first date that is not in the past; a day missing
//! from the target month spills into the next one, as GNU date does.

use crate::fmt::{DIM, RESET};
use chrono::{Datelike, NaiveDate};
use std::collections::HashMap;
use std::path::Path;

const MONTHS: [&str; 12] = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
];

/// Python datetime only spans years 1..=9999; outside that it raises.
fn date(y: i64, m: u32, d: u32) -> Option<NaiveDate> {
    if !(1..=9999).contains(&y) {
        return None;
    }
    NaiveDate::from_ymd_opt(y as i32, m, d)
}

fn parse_conf(text: &str) -> HashMap<String, String> {
    let mut conf = HashMap::new();
    for line in text.lines() {
        let mut line = line.trim();
        if let Some(rest) = line.strip_prefix("export ") {
            line = rest.trim_start();
        }
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let Some((key, val)) = line.split_once('=') else {
            continue;
        };
        let val = val.split('#').next().unwrap_or("").trim();
        let val = val.trim_matches(|c| c == '\'' || c == '"');
        conf.insert(key.trim().to_string(), val.to_string());
    }
    conf
}

pub fn billing_segment(claude_dir: &Path, today: NaiveDate, emoji: bool) -> Option<String> {
    let text = std::fs::read_to_string(claude_dir.join(".statusline-billing")).ok()?;
    let conf = parse_conf(&text);
    let anchor = conf.get("BILLING_DATE").map(String::as_str).unwrap_or("");
    let parts: Vec<&str> = anchor.split('-').collect();
    let [y, m, d] = parts.as_slice() else {
        return None;
    };
    let y: i64 = y.trim().parse().ok()?;
    let m: u32 = m.trim().parse().ok()?;
    let d: u32 = d.trim().parse().ok()?;
    date(y, m, d)?;
    let yearly = matches!(
        conf.get("BILLING_CYCLE").map(String::as_str),
        Some("yearly" | "annual" | "year")
    );
    let step: i64 = if yearly { 12 } else { 1 };
    for n in 0..600 {
        let months = (m as i64 - 1) + n * step;
        let first = date(y + months / 12, (months % 12 + 1) as u32, 1)?;
        let cand = first.checked_add_days(chrono::Days::new(u64::from(d) - 1))?;
        if cand.year() > 9999 {
            return None;
        }
        if cand >= today {
            let pretty = format!("{} {}", MONTHS[cand.month0() as usize], cand.day());
            let days = (cand - today).num_days();
            let label = if emoji { "\u{1f4c5} " } else { "bills " };
            return Some(format!("{DIM}{label}{pretty} ({days}d){RESET}"));
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn seg(conf: Option<&str>, today: (i32, u32, u32), emoji: bool) -> Option<String> {
        let t = tempfile::tempdir().unwrap();
        if let Some(c) = conf {
            std::fs::write(t.path().join(".statusline-billing"), c).unwrap();
        }
        let today = NaiveDate::from_ymd_opt(today.0, today.1, today.2).unwrap();
        billing_segment(t.path(), today, emoji)
    }

    #[test]
    fn monthly_rollover() {
        assert_eq!(
            seg(Some("BILLING_DATE=2026-01-15\n"), (2026, 11, 27), false).as_deref(),
            Some("\x1b[2mbills Dec 15 (18d)\x1b[0m")
        );
    }

    #[test]
    fn same_day_counts() {
        assert_eq!(
            seg(Some("BILLING_DATE=2026-01-15\n"), (2026, 12, 15), false).as_deref(),
            Some("\x1b[2mbills Dec 15 (0d)\x1b[0m")
        );
    }

    #[test]
    fn day31_spills() {
        assert_eq!(
            seg(Some("BILLING_DATE=2026-01-31\n"), (2026, 2, 2), false).as_deref(),
            Some("\x1b[2mbills Mar 3 (29d)\x1b[0m")
        );
    }

    #[test]
    fn yearly() {
        let conf = "BILLING_DATE=2025-03-01\nBILLING_CYCLE=annual\n";
        assert_eq!(
            seg(Some(conf), (2026, 11, 27), false).as_deref(),
            Some("\x1b[2mbills Mar 1 (94d)\x1b[0m")
        );
    }

    #[test]
    fn export_quotes_comments() {
        let conf = "# billing\n\nexport BILLING_DATE=\"2026-01-15\" # renew\nnoequals\n";
        assert_eq!(
            seg(Some(conf), (2026, 11, 27), false).as_deref(),
            Some("\x1b[2mbills Dec 15 (18d)\x1b[0m")
        );
        // Python strip("'\"") removes any run of either quote character.
        assert!(seg(Some("BILLING_DATE='\"2026-01-15'\n"), (2026, 11, 27), false).is_some());
    }

    #[test]
    fn invalid_or_missing() {
        assert_eq!(
            seg(Some("BILLING_DATE=2026-02-30\n"), (2026, 11, 27), false),
            None
        );
        assert_eq!(seg(Some("BILLING_DATE=\n"), (2026, 11, 27), false), None);
        assert_eq!(
            seg(Some("BILLING_DATE=2026-01\n"), (2026, 11, 27), false),
            None
        );
        assert_eq!(
            seg(Some("BILLING_DATE=0000-01-01\n"), (2026, 11, 27), false),
            None
        );
        assert_eq!(seg(None, (2026, 11, 27), false), None);
    }

    #[test]
    fn past_year_9999_is_none() {
        assert!(seg(Some("BILLING_DATE=9999-12-31\n"), (9999, 12, 31), false).is_some());
        // Python: the next candidate leaves datetime's range and the segment is dropped.
        assert_eq!(
            seg(Some("BILLING_DATE=9999-11-30\n"), (9999, 12, 31), false),
            None
        );
    }

    #[test]
    fn emoji_form() {
        let s = seg(Some("BILLING_DATE=2026-01-15\n"), (2026, 11, 27), true).unwrap();
        assert_eq!(s, "\x1b[2m\u{1f4c5} Dec 15 (18d)\x1b[0m");
    }
}
