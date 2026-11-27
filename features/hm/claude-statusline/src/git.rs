//! Branch name from .git metadata, without running git.

use std::fs;
use std::path::{Component, Path, PathBuf};

/// (in_repo, branch). Walks up to the first .git entry; a .git file
/// (worktree, submodule) holds a `gitdir:` pointer. HEAD is
/// `ref: refs/heads/<name>` on a branch; a detached hash gives "".
pub fn git_branch(path: &Path) -> (bool, String) {
    let start = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir().unwrap_or_default().join(path)
    };
    let mut cur = normalize(&start);
    let gitdir = loop {
        let dot = cur.join(".git");
        if dot.is_dir() {
            break dot;
        }
        if dot.is_file() {
            let Some(line) = first_line(&dot) else {
                return (false, String::new());
            };
            let Some(rest) = line.strip_prefix("gitdir:") else {
                return (false, String::new());
            };
            break normalize(&cur.join(rest.trim()));
        }
        if !cur.pop() {
            return (false, String::new());
        }
    };
    match first_line(&gitdir.join("HEAD")) {
        None => (false, String::new()),
        Some(head) => {
            let branch = head.strip_prefix("ref: refs/heads/").unwrap_or("");
            (true, branch.to_string())
        }
    }
}

/// First line, whitespace-trimmed, decoded lossily (Python errors="replace").
fn first_line(p: &Path) -> Option<String> {
    let bytes = fs::read(p).ok()?;
    let text = String::from_utf8_lossy(&bytes);
    Some(text.lines().next().unwrap_or("").trim().to_string())
}

/// Lexical `.`/`..` resolution, like os.path.normpath on an absolute path.
fn normalize(p: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for c in p.components() {
        match c {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            other => out.push(other),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn repo_with_head(head: &str) -> tempfile::TempDir {
        let t = tempfile::tempdir().unwrap();
        fs::create_dir_all(t.path().join(".git")).unwrap();
        fs::write(t.path().join(".git/HEAD"), head).unwrap();
        t
    }

    #[test]
    fn branch_from_dir() {
        let t = repo_with_head("ref: refs/heads/main\n");
        let sub = t.path().join("a/b");
        fs::create_dir_all(&sub).unwrap();
        assert_eq!(git_branch(&sub), (true, "main".to_string()));
    }

    #[test]
    fn detached_head() {
        let t = repo_with_head("0123456789abcdef0123456789abcdef01234567\n");
        assert_eq!(git_branch(t.path()), (true, String::new()));
    }

    #[test]
    fn worktree_file() {
        let t = tempfile::tempdir().unwrap();
        let wt_git = t.path().join("real/.git/worktrees/wt");
        fs::create_dir_all(&wt_git).unwrap();
        fs::write(wt_git.join("HEAD"), "ref: refs/heads/feat/x\n").unwrap();
        let wt = t.path().join("wt");
        fs::create_dir_all(&wt).unwrap();
        fs::write(wt.join(".git"), "gitdir: ../real/.git/worktrees/wt\n").unwrap();
        assert_eq!(git_branch(&wt), (true, "feat/x".to_string()));
    }

    #[test]
    fn bad_pointer() {
        let t = tempfile::tempdir().unwrap();
        fs::write(t.path().join(".git"), "not a pointer\n").unwrap();
        assert_eq!(git_branch(t.path()), (false, String::new()));
    }

    #[test]
    fn missing_head() {
        let t = tempfile::tempdir().unwrap();
        fs::create_dir_all(t.path().join(".git")).unwrap();
        assert_eq!(git_branch(t.path()), (false, String::new()));
    }

    #[test]
    fn no_repo() {
        let t = tempfile::tempdir().unwrap();
        // Only meaningful when no ancestor of the temp dir is a repo.
        let has_ancestor_repo = t
            .path()
            .ancestors()
            .skip(1)
            .any(|a| a.join(".git").exists());
        if !has_ancestor_repo {
            assert_eq!(git_branch(t.path()), (false, String::new()));
        }
    }

    #[test]
    fn normalize_is_lexical() {
        assert_eq!(
            normalize(Path::new("/a/b/../c/./d")),
            PathBuf::from("/a/c/d")
        );
        assert_eq!(normalize(Path::new("/../a")), PathBuf::from("/a"));
    }
}
