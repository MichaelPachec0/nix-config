//! Golden tests: every tests/fixtures/<case>/ is rendered and compared with
//! the stdout and session state captured from the reference Python script
//! (scripts/diff-vs-python.sh --write). No Python is needed here.

use chrono::DateTime;
use claude_statusline::{render, Ctx};
use std::collections::HashMap;
use std::fs;
use std::path::Path;

fn meta(dir: &Path) -> HashMap<String, String> {
    fs::read_to_string(dir.join("meta"))
        .unwrap()
        .lines()
        .filter_map(|l| l.split_once('='))
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect()
}

fn replace_bytes(hay: &[u8], needle: &[u8], with: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < hay.len() {
        if hay[i..].starts_with(needle) {
            out.extend_from_slice(with);
            i += needle.len();
        } else {
            out.push(hay[i]);
            i += 1;
        }
    }
    out
}

/// Seed files are stored without their leading dot (the repo ignores
/// dotfiles); it is added back on copy.
fn copy_seeds(from: &Path, to: &Path) {
    for e in fs::read_dir(from).unwrap() {
        let e = e.unwrap();
        let name = format!(".{}", e.file_name().to_str().unwrap());
        fs::copy(e.path(), to.join(name)).unwrap();
    }
}

/// Session state files as the harness records them: "name\tcontent\n", sorted.
fn state_lines(claude: &Path) -> String {
    let mut names: Vec<String> = fs::read_dir(claude)
        .unwrap()
        .map(|e| e.unwrap().file_name().into_string().unwrap())
        .filter(|n| n.starts_with(".statusline-state-"))
        .collect();
    names.sort();
    names
        .iter()
        .map(|n| format!("{n}\t{}\n", fs::read_to_string(claude.join(n)).unwrap()))
        .collect()
}

fn run_case(dir: &Path) -> Result<(), String> {
    let m = meta(dir);
    let t = tempfile::tempdir().unwrap();
    let claude = t.path().join("home/.claude");
    let proj = t.path().join("proj");
    fs::create_dir_all(&claude).unwrap();
    fs::create_dir_all(&proj).unwrap();
    if dir.join("claude").is_dir() {
        copy_seeds(&dir.join("claude"), &claude);
    }
    let head = match m["REPO"].as_str() {
        "branch" => Some("ref: refs/heads/main\n"),
        "detached" => Some("0123456789abcdef0123456789abcdef01234567\n"),
        _ => None,
    };
    if let Some(head) = head {
        fs::create_dir_all(proj.join(".git")).unwrap();
        fs::write(proj.join(".git/HEAD"), head).unwrap();
    }
    let raw = fs::read(dir.join("input.json")).unwrap();
    let raw = replace_bytes(&raw, b"@PROJ@", proj.to_str().unwrap().as_bytes());
    let now_ms: u64 = m["NOW_MS"].parse().unwrap();
    let ctx = Ctx {
        claude_dir: claude.clone(),
        now_ms,
        // The harness runs both programs with TZ=UTC.
        today: DateTime::from_timestamp_millis(now_ms as i64)
            .unwrap()
            .date_naive(),
        emoji: m["EMOJI"] == "1",
        columns: m["COLUMNS"].parse().unwrap(),
    };
    let got = render(&raw, &ctx);
    let want = fs::read_to_string(dir.join("expected.out")).unwrap();
    if got != want {
        return Err(format!("stdout\n  got:  {got:?}\n  want: {want:?}"));
    }
    let want_state = fs::read_to_string(dir.join("expected.state")).unwrap_or_default();
    let got_state = state_lines(&claude);
    if got_state != want_state {
        return Err(format!(
            "state\n  got:  {got_state:?}\n  want: {want_state:?}"
        ));
    }
    Ok(())
}

#[test]
fn golden_fixtures() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures");
    let mut dirs: Vec<_> = fs::read_dir(&root)
        .unwrap()
        .map(|e| e.unwrap().path())
        .collect();
    dirs.sort();
    assert!(dirs.len() >= 20, "fixtures missing: {}", dirs.len());
    let failures: Vec<String> = dirs
        .iter()
        .filter_map(|d| run_case(d).err().map(|e| format!("{}: {e}", d.display())))
        .collect();
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}
