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
#   map <key> kitten cc_scrollback.py [--marker=STYLE] <viewer> <mode> <fallback action ...>
#
# --marker picks how the overlay title marks the view (see MARKERS); the
# default is "arrows". Home Manager can pass it later from an option.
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
# The overlay title is "<Claude window title> <marker>", so the tab title
# (and the window switcher that reads it) keeps the session metadata.
# cc_title.py keeps it up to date through this user var on the overlay,
# which holds the marker.
VAR_VIEW = "cc_view"
# Marker per style and mode ("all" = full transcript, "last" = newest turn).
# "arrows": "<" looks back, the reverse of the ">" running glyph.
MARKERS = {
    "arrows": {"all": "<<", "last": "<"},
    "letters": {"all": "[T]", "last": "[L]"},
}
DEFAULT_MARKER = "arrows"
MARKER_FLAG = "--marker="


def _marker(style: str, mode: str) -> str:
    styles = MARKERS.get(style, MARKERS[DEFAULT_MARKER])
    return styles.get(mode, styles["all"])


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
    if window is None:
        return
    args = args[1:]
    style = DEFAULT_MARKER
    if args and args[0].startswith(MARKER_FLAG):
        style = args.pop(0)[len(MARKER_FLAG) :]
    if len(args) < 2:
        return
    viewer, mode, fallback = args[0], args[1], " ".join(args[2:])
    # The user var outlives a crashed claude (no SessionEnd hook), so also
    # require a live claude process in the window.
    path = window.user_vars.get(VAR_TRANSCRIPT, "")
    if path and os.path.isfile(path) and _claude_runs(window):
        marker = _marker(style, mode)
        boss.call_remote_control(
            window,
            (
                "launch",
                "--type=overlay",
                "--cwd=current",
                f"--source-window=id:{window.id}",
                f"--title={window.title} {marker}",
                f"--var={VAR_VIEW}={marker}",
                viewer,
                path,
                str(window.id),
                mode,
            ),
        )
    elif fallback:
        boss.combine(fallback, window)
