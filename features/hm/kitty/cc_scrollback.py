# Scrollback key for Claude Code windows.
#
# Claude Code in fullscreen mode draws on the alternate screen and writes no
# shell prompt marks, so kitty has no scrollback and no "last command output"
# for that window, and kitty-scrollback.nvim opens empty. The conversation
# is in the session transcript instead, and cc_title.py stores its path on
# the window (user var cc_transcript).
#
# This file is a kitty kitten that runs inside the kitty process:
#
#   map <key> kitten cc_scrollback.py <viewer> <mode> <fallback action ...>
#
# If Claude Code runs in the active window, <viewer> starts in an overlay
# with the transcript path, the window id and <mode> as arguments (mode
# "all" = full conversation, "last" = newest turn). In any other
# window the fallback action runs unchanged, so the key keeps its
# kitty-scrollback.nvim behaviour there.
import os
from typing import Any

from kittens.tui.handler import result_handler

CLAUDE_NAMES = frozenset({"claude", ".claude-wrapped"})
VAR_TRANSCRIPT = "cc_transcript"


def _claude_runs(window: Any) -> bool:
    try:
        procs = window.child.foreground_processes
    except Exception:
        return False
    for p in procs:
        cmd = p.get("cmdline") or []
        if cmd and os.path.basename(cmd[0]) in CLAUDE_NAMES:
            return True
    return False


def _heal_cwd() -> None:
    # If the directory kitty was started in was removed, kitty cannot start
    # a window that has no explicit directory: os.getcwd() fails in
    # kitty/child.py. The kitty-scrollback.nvim loading window is such a
    # launch. Move kitty to the home directory first, as kitty does at
    # startup. kitty_tabs_watcher.py does the same on focus changes; this
    # copy covers a kitty that started before that watcher had it.
    try:
        os.getcwd()
    except OSError:
        os.chdir(os.path.expanduser("~"))


def main(args: list[str]) -> None:
    pass


@result_handler(no_ui=True)
def handle_result(
    args: list[str], answer: Any, target_window_id: int, boss: Any
) -> None:
    _heal_cwd()
    window = boss.window_id_map.get(target_window_id)
    if window is None or len(args) < 3:
        return
    viewer, mode, fallback = args[1], args[2], " ".join(args[3:])
    # The user var outlives a crashed claude (no SessionEnd hook), so also
    # require a live claude process in the window.
    path = window.user_vars.get(VAR_TRANSCRIPT, "")
    if path and os.path.isfile(path) and _claude_runs(window):
        boss.call_remote_control(
            window,
            (
                "launch",
                "--type=overlay",
                "--cwd=current",
                f"--source-window=id:{window.id}",
                "--title=Claude transcript",
                viewer,
                path,
                str(window.id),
                mode,
            ),
        )
    elif fallback:
        boss.combine(fallback, window)
