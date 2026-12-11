//! Colours, labels and the small formatters of the status line.

pub const RESET: &str = "\x1b[0m";
pub const DIM: &str = "\x1b[2m";
pub const CYAN: &str = "\x1b[36m";
pub const MAGENTA: &str = "\x1b[35m";
pub const GREEN: &str = "\x1b[32m";
pub const YELLOW: &str = "\x1b[33m";
pub const RED: &str = "\x1b[31m";

/// Segment prefixes; one set with emoji, one with text labels.
pub struct Labels {
    pub model: &'static str,
    pub dir: &'static str,
    pub git: &'static str,
    pub br: &'static str,
    pub ctx: &'static str,
    pub plan: &'static str,
    pub took: &'static str,
    pub since: &'static str,
    pub cost: &'static str,
    pub effort: &'static str,
    pub think: &'static str,
    pub fast: &'static str,
    pub style: &'static str,
    pub add: &'static str,
    pub diff: &'static str,
    pub total: &'static str,
}

pub fn labels(emoji: bool) -> Labels {
    if emoji {
        Labels {
            model: "\u{1f916} ",
            dir: "\u{1f4c1} ",
            git: "\u{1f333} ",
            br: "\u{1f33f} ",
            ctx: "\u{1f9e0} ",
            plan: "\u{1f4ca} ",
            took: "\u{23f1}\u{fe0f}  ",
            since: "\u{1f4a4} ",
            cost: "\u{1f4b0} ",
            effort: "\u{1f39a}\u{fe0f}  ",
            think: "\u{1f4ad}",
            fast: "\u{26a1}",
            style: "\u{1f3a8} ",
            add: "\u{2795} ",
            diff: "\u{1f4dd} ",
            total: "\u{1f552} ",
        }
    } else {
        Labels {
            model: "",
            dir: "",
            git: "",
            br: "",
            ctx: "ctx ",
            plan: "plan ",
            took: "took ",
            since: "idle ",
            cost: "",
            effort: "effort ",
            think: "think",
            fast: "fast",
            style: "style:",
            add: "+dirs ",
            diff: "diff ",
            total: "total ",
        }
    }
}

pub fn pct_color(pct: u64) -> &'static str {
    if pct < 50 {
        GREEN
    } else if pct < 80 {
        YELLOW
    } else {
        RED
    }
}

/// Token counts: 50000 -> 50k, 1000000 -> 1.0M.
pub fn human(n: u64) -> String {
    if n >= 1_000_000 {
        format!("{:.1}M", n as f64 / 1_000_000.0)
    } else if n >= 1000 {
        format!("{}k", n / 1000)
    } else {
        n.to_string()
    }
}

/// Milliseconds -> 843ms / 12.3s / 1m04s / 1h02m.
pub fn fmt_ms(ms: u64) -> String {
    let s = ms / 1000;
    if ms < 1000 {
        format!("{ms}ms")
    } else if s < 60 {
        format!("{:.1}s", ms as f64 / 1000.0)
    } else if s < 3600 {
        format!("{}m{:02}s", s / 60, s % 60)
    } else {
        format!("{}h{:02}m", s / 3600, (s % 3600) / 60)
    }
}

/// Time left until an epoch timestamp: 3d4h / 2h13m / 45m.
pub fn until_ts(ts: u64, now_s: u64) -> String {
    let diff = ts.saturating_sub(now_s);
    let (d, h, m) = (diff / 86400, (diff % 86400) / 3600, (diff % 3600) / 60);
    if d > 0 {
        format!("{d}d{h}h")
    } else if h > 0 {
        format!("{h}h{m}m")
    } else {
        format!("{m}m")
    }
}

pub fn limit_label(key: &str) -> String {
    match key {
        "hour" | "one_hour" | "1h" => "1h".into(),
        "five_hour" | "5h" => "5h".into(),
        "seven_day" | "7d" | "week" | "weekly" => "7d".into(),
        k if k.contains("opus") => "opus".into(),
        k => k.replace('_', " "),
    }
}

/// Python "%.2f", including its nan / inf / -inf spelling.
pub fn fmt_cost(x: f64) -> String {
    if x.is_nan() {
        "nan".into()
    } else if x.is_infinite() {
        if x > 0.0 { "inf" } else { "-inf" }.into()
    } else {
        format!("{x:.2}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn human_counts() {
        assert_eq!(human(999), "999");
        assert_eq!(human(50_000), "50k");
        assert_eq!(human(1_000_000), "1.0M");
        assert_eq!(human(1_250_000), "1.2M");
    }

    #[test]
    fn fmt_ms_ranges() {
        assert_eq!(fmt_ms(843), "843ms");
        assert_eq!(fmt_ms(12_300), "12.3s");
        assert_eq!(fmt_ms(64_000), "1m04s");
        assert_eq!(fmt_ms(3_720_000), "1h02m");
    }

    #[test]
    fn until_ts_ranges() {
        assert_eq!(until_ts(1000 + 3 * 86400 + 4 * 3600, 1000), "3d4h");
        assert_eq!(until_ts(1000 + 2 * 3600 + 13 * 60, 1000), "2h13m");
        assert_eq!(until_ts(500, 1000), "0m");
    }

    #[test]
    fn limit_labels() {
        assert_eq!(limit_label("five_hour"), "5h");
        assert_eq!(limit_label("seven_day_opus"), "opus");
        assert_eq!(limit_label("weekly"), "7d");
        assert_eq!(limit_label("one_hour"), "1h");
        assert_eq!(limit_label("foo_bar"), "foo bar");
    }

    #[test]
    fn colours_and_cost() {
        assert_eq!(pct_color(49), GREEN);
        assert_eq!(pct_color(50), YELLOW);
        assert_eq!(pct_color(80), RED);
        assert_eq!(fmt_cost(1.234), "1.23");
        assert_eq!(fmt_cost(f64::NAN), "nan");
        assert_eq!(fmt_cost(f64::INFINITY), "inf");
        assert_eq!(fmt_cost(f64::NEG_INFINITY), "-inf");
    }

    #[test]
    fn label_sets() {
        assert_eq!(labels(false).ctx, "ctx ");
        assert_eq!(labels(false).since, "idle ");
        assert_eq!(labels(true).since, "\u{1f4a4} ");
        assert_eq!(labels(true).took, "\u{23f1}\u{fe0f}  ");
    }
}
