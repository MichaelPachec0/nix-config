//! Builds the status line from the payload and an explicit context.
//!
//! Segments, in order: model, effort, flags, dir or repo + branch, added
//! dirs, context use, plan windows, billing, diff, took, idle, total, cost.
//! Rules follow the original Python script: a field that is missing, null or
//! false is skipped; Python truthiness gates the text fields.

use crate::billing::billing_segment;
use crate::fmt::{
    fmt_cost, fmt_ms, human, labels, limit_label, pct_color, until_ts, CYAN, DIM, GREEN, MAGENTA,
    RED, RESET,
};
use crate::git::git_branch;
use crate::timing::{sanitize_sid, update_state};
use crate::value::{get, py_float, py_str, to_int, truthy};
use chrono::NaiveDate;
use serde_json::Value;
use std::path::{Path, PathBuf};
use unicode_width::UnicodeWidthStr;

/// Everything render() needs from the environment.
pub struct Ctx {
    /// Holds the state, last-input and billing files (normally ~/.claude).
    pub claude_dir: PathBuf,
    pub now_ms: u64,
    /// Local date, for the billing countdown.
    pub today: NaiveDate,
    pub emoji: bool,
    /// Terminal width; 0 means unknown, which gives one line.
    pub columns: usize,
}

/// Last path component after trimming trailing slashes ("" for "/").
fn basename(p: &str) -> &str {
    let t = p.trim_end_matches('/');
    t.rsplit('/').next().unwrap_or("")
}

/// Display width, ignoring ANSI SGR sequences.
pub fn vwidth(text: &str) -> usize {
    let b = text.as_bytes();
    let (mut w, mut start, mut i) = (0, 0, 0);
    while i < b.len() {
        if b[i] == 0x1b && b.get(i + 1) == Some(&b'[') {
            let mut j = i + 2;
            while j < b.len() && (b[j].is_ascii_digit() || b[j] == b';') {
                j += 1;
            }
            if b.get(j) == Some(&b'm') {
                w += text[start..i].width();
                i = j + 1;
                start = i;
                continue;
            }
        }
        i += 1;
    }
    w + text[start..].width()
}

/// Parse the payload. Python's json accepts lone UTF-16 surrogate escapes
/// (a JS string cut inside an emoji); serde_json rejects the whole document.
/// On failure, retry once with unpaired surrogates replaced by U+FFFD.
fn parse(raw: &[u8]) -> Option<Value> {
    match serde_json::from_slice(raw) {
        Ok(v) => Some(v),
        Err(_) => serde_json::from_slice(&repair_surrogates(raw)?).ok(),
    }
}

/// Hex value of a `\uXXXX` escape whose backslash is at `i`.
fn escape_at(b: &[u8], i: usize) -> Option<u16> {
    if b.get(i) != Some(&b'\\') || b.get(i + 1) != Some(&b'u') {
        return None;
    }
    let hex = std::str::from_utf8(b.get(i + 2..i + 6)?).ok()?;
    u16::from_str_radix(hex, 16).ok()
}

/// Copy of `raw` with unpaired surrogate escapes replaced by `\ufffd`, or
/// None when there are none (the parse error has another cause).
fn repair_surrogates(raw: &[u8]) -> Option<Vec<u8>> {
    let (mut out, mut i, mut changed) = (Vec::with_capacity(raw.len()), 0, false);
    while i < raw.len() {
        if raw[i] != b'\\' {
            out.push(raw[i]);
            i += 1;
            continue;
        }
        match escape_at(raw, i) {
            Some(0xD800..=0xDBFF) if matches!(escape_at(raw, i + 6), Some(0xDC00..=0xDFFF)) => {
                out.extend_from_slice(&raw[i..i + 12]);
                i += 12;
            }
            Some(0xD800..=0xDFFF) => {
                out.extend_from_slice(b"\\ufffd");
                i += 6;
                changed = true;
            }
            _ => {
                // Any other escape: copy the backslash and the escaped byte.
                out.extend_from_slice(&raw[i..(i + 2).min(raw.len())]);
                i += 2;
            }
        }
    }
    changed.then_some(out)
}

pub fn render(raw: &[u8], ctx: &Ctx) -> String {
    let data = match parse(raw) {
        Some(v @ Value::Object(_)) => v,
        _ => Value::Object(Default::default()),
    };
    let l = labels(ctx.emoji);
    let now_s = ctx.now_ms / 1000;

    let cur_api = to_int(get(&data, &["cost", "total_api_duration_ms"]));
    let sid_raw = get(&data, &["session_id"])
        .filter(|v| truthy(v))
        .map(py_str)
        .unwrap_or_default();
    let sid = sanitize_sid(&sid_raw);
    let timing = update_state(&ctx.claude_dir, &sid, cur_api, ctx.now_ms, raw);

    let mut segs: Vec<String> = Vec::new();

    if let Some(model) = get(&data, &["model", "display_name"]).filter(|v| truthy(v)) {
        segs.push(format!("{MAGENTA}{}{}{RESET}", l.model, py_str(model)));
    }
    if let Some(effort) = get(&data, &["effort", "level"]).filter(|v| truthy(v)) {
        segs.push(format!("{DIM}{}{}{RESET}", l.effort, py_str(effort)));
    }

    let mut flags: Vec<String> = Vec::new();
    if get(&data, &["thinking", "enabled"]) == Some(&Value::Bool(true)) {
        flags.push(l.think.into());
    }
    if get(&data, &["fast_mode"]) == Some(&Value::Bool(true)) {
        flags.push(l.fast.into());
    }
    if let Some(style) = get(&data, &["output_style", "name"]).filter(|v| truthy(v)) {
        if style.as_str() != Some("default") {
            flags.push(format!("{}{}", l.style, py_str(style)));
        }
    }
    if !flags.is_empty() {
        segs.push(format!("{DIM}{}{RESET}", flags.join(" ")));
    }

    if let Some(cur_dir) = get(&data, &["workspace", "current_dir"]).filter(|v| truthy(v)) {
        let cur_dir = py_str(cur_dir);
        let base = match basename(&cur_dir) {
            "" => cur_dir.as_str(),
            b => b,
        };
        let (in_git, branch) = git_branch(Path::new(&cur_dir));
        if in_git {
            let mut seg = format!("{CYAN}{}{base}{RESET}", l.git);
            if !branch.is_empty() {
                if ctx.emoji {
                    seg += &format!(" {DIM}{}{branch}{RESET}", l.br);
                } else {
                    seg += &format!(" {DIM}({branch}){RESET}");
                }
            }
            segs.push(seg);
        } else {
            segs.push(format!("{CYAN}{}{base}{RESET}", l.dir));
        }
    }

    if let Some(Value::Array(added)) = get(&data, &["workspace", "added_dirs"]) {
        if !added.is_empty() {
            let mut names = added
                .iter()
                .take(2)
                .map(|p| basename(&py_str(p)).to_string())
                .collect::<Vec<_>>()
                .join(",");
            if added.len() > 2 {
                names += &format!(" +{}", added.len() - 2);
            }
            segs.push(format!("{DIM}{}{names}{RESET}", l.add));
        }
    }

    if let Some(cw_pct) = get(&data, &["context_window", "used_percentage"]) {
        let pct = to_int(Some(cw_pct));
        let mut seg = format!("{}{}{pct}%{RESET}", l.ctx, pct_color(pct));
        let cw_in = get(&data, &["context_window", "total_input_tokens"]);
        let cw_size = get(&data, &["context_window", "context_window_size"]);
        if cw_in.is_some() && cw_size.is_some() {
            seg += &format!(
                " {DIM}({}/{}){RESET}",
                human(to_int(cw_in)),
                human(to_int(cw_size))
            );
        }
        segs.push(seg);
    }

    let mut plan: Vec<String> = Vec::new();
    if let Some(Value::Object(limits)) = get(&data, &["rate_limits"]) {
        for (key, win) in limits {
            let Some(used) = get(win, &["used_percentage"]) else {
                continue;
            };
            if key.is_empty() {
                continue;
            }
            let pct = to_int(Some(used));
            let mut item = format!("{} {}{pct}%{RESET}", limit_label(key), pct_color(pct));
            if let Some(resets) = get(win, &["resets_at"]) {
                item += &format!(" {DIM}({}){RESET}", until_ts(to_int(Some(resets)), now_s));
            }
            plan.push(item);
        }
    }
    if !plan.is_empty() {
        segs.push(format!(
            "{}{}",
            l.plan,
            plan.join(&format!(" {DIM}\u{b7}{RESET} "))
        ));
    }

    if let Some(bill) = billing_segment(&ctx.claude_dir, ctx.today, ctx.emoji) {
        segs.push(bill);
    }

    let added_lines = to_int(get(&data, &["cost", "total_lines_added"]));
    let removed_lines = to_int(get(&data, &["cost", "total_lines_removed"]));
    if added_lines > 0 || removed_lines > 0 {
        segs.push(format!(
            "{DIM}{}{RESET}{GREEN}+{added_lines}{RESET}{DIM}/{RESET}{RED}-{removed_lines}{RESET}",
            l.diff
        ));
    }

    if timing.have_msg {
        if timing.took > 0 {
            segs.push(format!("{DIM}{}{}{RESET}", l.took, fmt_ms(timing.took)));
        }
        segs.push(format!("{DIM}{}{}{RESET}", l.since, fmt_ms(timing.since)));
    }

    let total = to_int(get(&data, &["cost", "total_duration_ms"]));
    if total > 0 {
        segs.push(format!("{DIM}{}{}{RESET}", l.total, fmt_ms(total)));
    }

    if let Some(cost) = get(&data, &["cost", "total_cost_usd"]).and_then(py_float) {
        segs.push(format!("{DIM}{}${}{RESET}", l.cost, fmt_cost(cost)));
    }

    join_rows(&segs, ctx.columns)
}

/// Pack whole segments into rows that fit `columns - 2`, so a narrow
/// terminal wraps between segments. columns == 0 gives one line.
fn join_rows(segs: &[String], columns: usize) -> String {
    let sep = format!(" {DIM}\u{2502}{RESET} ");
    if columns == 0 {
        return segs.join(&sep);
    }
    let sepw = vwidth(&sep) as i64;
    let budget = columns as i64 - 2;
    let mut rows: Vec<Vec<&str>> = Vec::new();
    let mut cur: Vec<&str> = Vec::new();
    let mut curw = 0i64;
    for seg in segs {
        let sw = vwidth(seg) as i64;
        if cur.is_empty() {
            cur.push(seg);
            curw = sw;
        } else if curw + sepw + sw <= budget {
            cur.push(seg);
            curw += sepw + sw;
        } else {
            rows.push(std::mem::take(&mut cur));
            cur.push(seg);
            curw = sw;
        }
    }
    if !cur.is_empty() {
        rows.push(cur);
    }
    rows.iter()
        .map(|r| r.join(&sep))
        .collect::<Vec<_>>()
        .join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fmt::{CYAN, DIM, GREEN, MAGENTA, RED, RESET, YELLOW};
    use std::fs;

    const NOW_MS: u64 = 1_795_000_000_000;

    fn ctx(dir: &Path) -> Ctx {
        Ctx {
            claude_dir: dir.to_path_buf(),
            now_ms: NOW_MS,
            today: NaiveDate::from_ymd_opt(2026, 11, 27).unwrap(),
            emoji: false,
            columns: 0,
        }
    }

    fn run(payload: &str) -> String {
        let t = tempfile::tempdir().unwrap();
        render(payload.as_bytes(), &ctx(t.path()))
    }

    fn sep() -> String {
        format!(" {DIM}\u{2502}{RESET} ")
    }

    fn strip_sgr(s: &str) -> String {
        let mut out = String::new();
        let mut it = s.chars().peekable();
        while let Some(c) = it.next() {
            if c == '\x1b' {
                for d in it.by_ref() {
                    if d == 'm' {
                        break;
                    }
                }
            } else {
                out.push(c);
            }
        }
        out
    }

    #[test]
    fn empty_payload() {
        assert_eq!(run("{}"), "");
    }

    #[test]
    fn invalid_bytes_equal_empty() {
        let t = tempfile::tempdir().unwrap();
        let c = ctx(t.path());
        assert_eq!(render(b"\xff\xfe{", &c), render(b"{}", &c));
        assert_eq!(render(b"[1,2]", &c), render(b"{}", &c));
        assert_eq!(render(b"", &c), "");
    }

    #[test]
    fn lone_surrogate_does_not_blank_line() {
        // A JS string cut inside an emoji serialises as a lone surrogate
        // escape; Python's json accepts it, serde_json rejects the document.
        let got = run(r#"{"model":{"display_name":"Opus"},"session_name":"fix \ud83d"}"#);
        assert_eq!(got, format!("{MAGENTA}Opus{RESET}"));
        // A valid pair and an escaped backslash stay untouched.
        assert_eq!(
            run(r#"{"model":{"display_name":"a\ud83d\ude00 \\ud83d"},"x":"\udc00"}"#),
            format!("{MAGENTA}a\u{1f600} \\ud83d{RESET}")
        );
    }

    #[test]
    fn model_and_ctx() {
        let got = run(
            r#"{"model":{"display_name":"Opus"},"context_window":{"used_percentage":42.7,"total_input_tokens":84000,"context_window_size":200000}}"#,
        );
        assert_eq!(
            got,
            format!(
                "{MAGENTA}Opus{RESET}{}ctx {GREEN}42%{RESET} {DIM}(84k/200k){RESET}",
                sep()
            )
        );
    }

    #[test]
    fn odd_types() {
        let got = run(
            r#"{"model":{"display_name":true},"cost":{"total_cost_usd":"0.5"},"context_window":{"used_percentage":"55"}}"#,
        );
        assert!(got.contains(&format!("{MAGENTA}True{RESET}")), "{got:?}");
        assert!(got.contains(&format!("ctx {YELLOW}55%")), "{got:?}");
        assert!(got.contains(&format!("{DIM}$0.50{RESET}")), "{got:?}");
        // Unparseable cost drops only the cost segment.
        assert_eq!(run(r#"{"cost":{"total_cost_usd":{"a":1}}}"#), "");
        assert_eq!(run(r#"{"cost":{"total_cost_usd":"abc"}}"#), "");
    }

    #[test]
    fn falsy_model_skipped() {
        assert_eq!(run(r#"{"model":{"display_name":""}}"#), "");
        assert_eq!(run(r#"{"model":{"display_name":0}}"#), "");
        assert_eq!(run(r#"{"model":"Opus"}"#), "");
    }

    #[test]
    fn effort_and_flags() {
        let got = run(
            r#"{"effort":{"level":"high"},"thinking":{"enabled":true},"fast_mode":1,"output_style":{"name":"Explanatory"}}"#,
        );
        assert_eq!(
            got,
            format!(
                "{DIM}effort high{RESET}{}{DIM}think style:Explanatory{RESET}",
                sep()
            )
        );
        assert_eq!(run(r#"{"output_style":{"name":"default"}}"#), "");
        assert_eq!(run(r#"{"fast_mode":true}"#), format!("{DIM}fast{RESET}"));
    }

    #[test]
    fn plan_order_kept() {
        let got = run(
            r#"{"rate_limits":{"seven_day":{"used_percentage":10},"five_hour":{"used_percentage":90,"resets_at":1795003600},"":{"used_percentage":1},"x":{"used_percentage":null},"y":5}}"#,
        );
        assert_eq!(
            got,
            format!("plan 7d {GREEN}10%{RESET} {DIM}\u{b7}{RESET} 5h {RED}90%{RESET} {DIM}(1h0m){RESET}")
        );
    }

    #[test]
    fn diff_total_and_cost() {
        let got = run(
            r#"{"cost":{"total_lines_added":5,"total_lines_removed":2,"total_duration_ms":64000,"total_cost_usd":1.234}}"#,
        );
        assert_eq!(
            got,
            format!(
                "{DIM}diff {RESET}{GREEN}+5{RESET}{DIM}/{RESET}{RED}-2{RESET}{s}{DIM}total 1m04s{RESET}{s}{DIM}$1.23{RESET}",
                s = sep()
            )
        );
    }

    #[test]
    fn nan_cost() {
        assert_eq!(
            run(r#"{"cost":{"total_cost_usd":"nan"}}"#),
            format!("{DIM}$nan{RESET}")
        );
        assert_eq!(
            run(r#"{"cost":{"total_cost_usd":"-inf"}}"#),
            format!("{DIM}$-inf{RESET}")
        );
    }

    #[test]
    fn timing_segments() {
        let t = tempfile::tempdir().unwrap();
        fs::write(t.path().join(".statusline-state-abc"), "1000|0|0").unwrap();
        let payload = r#"{"session_id":"abc","cost":{"total_api_duration_ms":4000}}"#;
        let got = render(payload.as_bytes(), &ctx(t.path()));
        assert_eq!(
            got,
            format!("{DIM}took 3.0s{RESET}{}{DIM}idle 0ms{RESET}", sep())
        );
        let later = Ctx {
            now_ms: NOW_MS + 12_000,
            ..ctx(t.path())
        };
        assert_eq!(
            render(payload.as_bytes(), &later),
            format!("{DIM}took 3.0s{RESET}{}{DIM}idle 12.0s{RESET}", sep())
        );
    }

    #[test]
    fn falsy_session_id_is_default() {
        let t = tempfile::tempdir().unwrap();
        render(
            br#"{"session_id":0,"cost":{"total_api_duration_ms":5}}"#,
            &ctx(t.path()),
        );
        assert!(t.path().join(".statusline-state-default").exists());
        assert!(!t.path().join(".statusline-state-0").exists());
    }

    #[test]
    fn billing_in_order() {
        let t = tempfile::tempdir().unwrap();
        fs::write(
            t.path().join(".statusline-billing"),
            "BILLING_DATE=2026-01-15\n",
        )
        .unwrap();
        let got = render(br#"{"cost":{"total_cost_usd":0}}"#, &ctx(t.path()));
        assert_eq!(
            got,
            format!("{DIM}bills Dec 15 (18d){RESET}{}{DIM}$0.00{RESET}", sep())
        );
    }

    #[test]
    fn workspace_git_and_added_dirs() {
        let t = tempfile::tempdir().unwrap();
        let proj = t.path().join("proj");
        fs::create_dir_all(proj.join(".git")).unwrap();
        fs::write(proj.join(".git/HEAD"), "ref: refs/heads/main\n").unwrap();
        let payload = format!(
            r#"{{"workspace":{{"current_dir":"{}/","added_dirs":["/a/one/","/b/two","/c/three"]}}}}"#,
            proj.display()
        );
        let mut c = ctx(t.path());
        assert_eq!(
            render(payload.as_bytes(), &c),
            format!(
                "{CYAN}proj{RESET} {DIM}(main){RESET}{}{DIM}+dirs one,two +1{RESET}",
                sep()
            )
        );
        c.emoji = true;
        let got = render(payload.as_bytes(), &c);
        assert!(
            got.starts_with(&format!(
                "{CYAN}\u{1f333} proj{RESET} {DIM}\u{1f33f} main{RESET}"
            )),
            "{got:?}"
        );
    }

    #[test]
    fn workspace_plain_dir() {
        let t = tempfile::tempdir().unwrap();
        let plain = t.path().join("plain");
        fs::create_dir_all(&plain).unwrap();
        let has_repo = plain.ancestors().any(|a| a.join(".git").exists());
        if !has_repo {
            let payload = format!(r#"{{"workspace":{{"current_dir":"{}"}}}}"#, plain.display());
            assert_eq!(
                render(payload.as_bytes(), &ctx(t.path())),
                format!("{CYAN}plain{RESET}")
            );
        }
    }

    #[test]
    fn vwidth_skips_sgr() {
        assert_eq!(vwidth(&format!("{DIM}abc{RESET}")), 3);
        assert_eq!(vwidth("\u{1f9e0} x"), 4);
        assert_eq!(vwidth(&sep()), 3);
    }

    #[test]
    fn packing() {
        let t = tempfile::tempdir().unwrap();
        let payload = r#"{"model":{"display_name":"Opus 4.7"},"effort":{"level":"high"},"cost":{"total_duration_ms":64000}}"#;
        let one = render(payload.as_bytes(), &ctx(t.path()));
        assert!(!one.contains('\n'));
        let narrow = Ctx {
            columns: 24,
            ..ctx(t.path())
        };
        let got = render(payload.as_bytes(), &narrow);
        let rows: Vec<String> = got.split('\n').map(strip_sgr).collect();
        assert_eq!(rows, vec!["Opus 4.7 \u{2502} effort high", "total 1m04s"]);
        let tiny = Ctx {
            columns: 1,
            ..ctx(t.path())
        };
        assert_eq!(render(payload.as_bytes(), &tiny).split('\n').count(), 3);
    }
}
