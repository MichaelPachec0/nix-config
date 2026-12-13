# Claude Code window titles in kitty: "<glyph> [+N] CC:<repo>:<session>",
# where +N counts the subagents still running in that session.
#
# This file is a kitty kitten that runs inside the kitty process. Claude Code
# hooks call it through cc-kitty-state:
#
#   kitten @ kitten --match id:<window> cc_title.py <state> <claude pid> [transcript]
#   kitten @ kitten --match id:<window> cc_title.py agent+|agent- <claude pid> <agent id>
#
# Each call stores the session state on the window (user var cc_state),
# attaches the title watcher below to that window if it does not have it yet,
# and sets the title. Because the watcher is attached on the first hook call,
# Claude sessions that were already open when this was installed get titles
# too, with no kitty restart and no new window.
#
# Claude Code sets the window title (OSC 2) to its session name. kitty calls
# on_title_change with from_child=True for every OSC title, also while an
# override is set, so a renamed session keeps updating. Our own set_title()
# calls come back with from_child=False and are ignored, so there is no loop.
#
# No hook fires when the user interrupts a turn with Esc. While a window is
# "running" or "question", a 1 s kitty timer reads the end of the session
# transcript, and a "[Request interrupted by user" entry written after the
# state was set marks the window "interrupted".
#
# A turn cancelled before the first reply leaves no trace at all: Claude Code
# takes the prompt back, writes no interrupt entry and fires no hook. So the
# same tick also reads the bottom of a "running" window: once the footer hint
# "esc to interrupt" has been seen in this state and then stays gone for
# IDLE_TICKS ticks, the window is marked "interrupted". If the hint is never
# seen (a Claude Code version that words it differently), this check does
# nothing.
import json
import os
from typing import Any

from kittens.tui.handler import result_handler

# Glyph per state, plain ASCII. Edit here; an empty string means no glyph.
# Avoid "+": the subagent count already uses it ("+2").
GLYPHS = {
    "idle": "",
    "running": ">",
    "question": "?",
    "interrupted": "x",
    "stopped": "!",  # turn ended on an API error
    "completed": "v",
}
POLL_STATES = frozenset({"running", "question"})
CLAUDE_NAMES = frozenset({"claude", ".claude-wrapped"})
PREFIX = "CC:"
VAR_STATE = "cc_state"
VAR_TRANSCRIPT = "cc_transcript"
VAR_OFFSET = "cc_offset"
VAR_AGENTS = "cc_agents"  # comma-separated ids of running subagents
# Set by cc_scrollback.py on its transcript overlay: the view marker
# ("<<" / "<" or "[T]" / "[L]"). A kitty tab shows the title of its active
# window, so while that overlay is open it must carry the Claude title too.
VAR_VIEW = "cc_view"
TIMER_ATTR = "_cc_title_timer"
INTERRUPT = "[Request interrupted by user"
BUSY_HINT = "esc to interrupt"
FOOTER_LINES = 6  # non-empty lines at the bottom of the screen to search
IDLE_TICKS = 5
VAR_SEEN = "cc_busy_seen"
VAR_IDLE = "cc_idle_ticks"


def _repo_name(cwd: str) -> str:
    # Walk up from cwd to the first .git. A linked worktree has a .git file
    # that points into <main>/.git/worktrees/<name>; name it after <main> so
    # all worktrees of one repo share a prefix.
    name = os.path.basename(cwd.rstrip("/")) or "/"
    d = cwd
    while True:
        dot = os.path.join(d, ".git")
        if os.path.isdir(dot):
            return os.path.basename(d) or name
        if os.path.isfile(dot):
            name = os.path.basename(d) or name
            try:
                with open(dot) as f:
                    line = f.readline().strip()
            except OSError:
                return name
            marker = "/.git/worktrees/"
            if line.startswith("gitdir:") and marker in line:
                return os.path.basename(line[7:].strip().split(marker, 1)[0]) or name
            return name
        parent = os.path.dirname(d)
        if parent == d:
            return name
        d = parent


def _claude_cwd(window: Any) -> str | None:
    try:
        procs = window.child.foreground_processes
    except Exception:
        return None
    for p in procs:
        cmd = p.get("cmdline") or []
        if cmd and os.path.basename(cmd[0]) in CLAUDE_NAMES:
            return p.get("cwd") or ""
    return None


def _ours(window: Any) -> bool:
    # "CC:...", "<glyph> CC:...", "+N CC:..." or "<glyph> +N CC:...": a
    # title we set, not one set by hand.
    t = window.override_title or ""
    return any(p.startswith(PREFIX) for p in t.split(" ", 2))


def _clear(window: Any) -> None:
    for k in (VAR_STATE, VAR_TRANSCRIPT, VAR_OFFSET, VAR_AGENTS, VAR_SEEN, VAR_IDLE):
        window.user_vars.pop(k, None)
    if window.override_title is not None and _ours(window):
        window.set_title(None)
    _sync_overlays(window)


def _sync_overlays(window: Any) -> None:
    # Title each transcript overlay over this window "<window title> <marker>",
    # so the tab title (and the window switcher that reads it) keeps the
    # glyph, subagent count and CC:<repo>:<session> while the overlay is open.
    tab = window.tabref()
    if tab is None:
        return
    for w in tab:
        marker = w.user_vars.get(VAR_VIEW)
        if w is window or not marker or w.overlay_parent is not window:
            continue
        title = f"{window.title} {marker}"
        if w.override_title != title:
            w.set_title(title)


def _agents(window: Any) -> set[str]:
    return {a for a in window.user_vars.get(VAR_AGENTS, "").split(",") if a}


def _refresh(window: Any) -> None:
    cwd = _claude_cwd(window)
    if cwd is None:
        _clear(window)
        return
    state = window.user_vars.get(VAR_STATE, "")
    agents = len(_agents(window))
    # The main turn may be done while subagents still work: the session is
    # still in progress, so show it as running. The stored state stays
    # "completed", and the title turns back once the last agent stops.
    if agents and state in ("completed", "idle"):
        state = "running"
    glyph = GLYPHS.get(state, "")
    name = window.child_title or "Claude Code"
    parts = [glyph, f"+{agents}" if agents else "", f"{PREFIX}{_repo_name(cwd)}:{name}"]
    title = " ".join(p for p in parts if p)
    if window.override_title != title:
        window.set_title(title)
    _sync_overlays(window)


def on_title_change(boss: Any, window: Any, data: dict[str, Any]) -> None:
    if data.get("from_child"):
        _refresh(window)


on_title_change._cc_title = True  # type: ignore[attr-defined]


def _attach(window: Any) -> None:
    # Swap in this version of the watcher, dropping any older copy, so a
    # window always runs the current code after an update.
    lst = window.watchers.on_title_change
    lst[:] = [f for f in lst if not getattr(f, "_cc_title", False)]
    lst.append(on_title_change)


def _interrupted(path: str, offset: int) -> bool:
    try:
        size = os.path.getsize(path)
        if size <= offset:
            return False
        with open(path, "rb") as f:
            f.seek(max(offset, size - 65536))
            data = f.read()
    except OSError:
        return False
    for raw in data.splitlines():
        if INTERRUPT.encode() not in raw:
            continue
        try:
            entry = json.loads(raw)
        except ValueError:
            continue
        if entry.get("type") != "user":
            continue
        content = (entry.get("message") or {}).get("content")
        texts = (
            [content]
            if isinstance(content, str)
            else [c.get("text", "") for c in content or [] if isinstance(c, dict)]
        )
        if any(t.startswith(INTERRUPT) for t in texts):
            return True
    return False


def _busy(window: Any) -> bool:
    # Only the footer: the conversation above it can quote the hint.
    try:
        lines = [ln for ln in window.as_text().splitlines() if ln.strip()]
    except Exception:
        return True
    return any(BUSY_HINT in ln for ln in lines[-FOOTER_LINES:])


def _reset_idle(window: Any) -> None:
    window.user_vars.pop(VAR_SEEN, None)
    window.user_vars.pop(VAR_IDLE, None)


def _check_idle(window: Any) -> None:
    if _busy(window):
        window.user_vars[VAR_SEEN] = "1"
        window.user_vars.pop(VAR_IDLE, None)
        return
    if not window.user_vars.get(VAR_SEEN):
        return
    try:
        n = int(window.user_vars.get(VAR_IDLE, "0")) + 1
    except ValueError:
        n = 1
    if n < IDLE_TICKS:
        window.user_vars[VAR_IDLE] = str(n)
        return
    _reset_idle(window)
    window.user_vars[VAR_STATE] = "interrupted"
    _refresh(window)


def _tick(boss: Any) -> None:
    polling = False
    for w in list(boss.all_windows):
        if w.user_vars.get(VAR_STATE) not in POLL_STATES:
            continue
        polling = True
        if w.user_vars.get(VAR_STATE) == "running":
            _check_idle(w)
            if w.user_vars.get(VAR_STATE) != "running":
                continue
        path = w.user_vars.get(VAR_TRANSCRIPT)
        try:
            offset = int(w.user_vars.get(VAR_OFFSET, "0"))
        except ValueError:
            offset = 0
        if path and _interrupted(path, offset):
            w.user_vars[VAR_STATE] = "interrupted"
            _refresh(w)
    if not polling:
        _stop_timer(boss)


def _stop_timer(boss: Any) -> None:
    from kitty.fast_data_types import remove_timer

    tid = getattr(boss, TIMER_ATTR, None)
    if tid is not None:
        remove_timer(tid)
        setattr(boss, TIMER_ATTR, None)


def _start_timer(boss: Any) -> None:
    from kitty.fast_data_types import add_timer

    # Replace any timer an older copy of this file started.
    _stop_timer(boss)
    setattr(boss, TIMER_ATTR, add_timer(lambda _tid: _tick(boss), 1.0, True))


def main(args: list[str]) -> None:
    pass


@result_handler(no_ui=True)
def handle_result(
    args: list[str], answer: Any, target_window_id: int, boss: Any
) -> None:
    window = boss.window_id_map.get(target_window_id)
    if window is None or len(args) < 3:
        return
    state, caller = args[1], args[2]
    # Act only for a claude that really runs in this window. A process that
    # merely inherited KITTY_WINDOW_ID (Claude Desktop, the background-session
    # daemon) is not among the window's foreground processes.
    try:
        pids = {str(p.get("pid")) for p in window.child.foreground_processes}
    except Exception:
        return
    if caller not in pids:
        return
    if state == "end":
        _clear(window)
        return
    if state in ("agent+", "agent-"):
        if len(args) < 4:
            return
        ids = _agents(window)
        if state == "agent+":
            ids.add(args[3])
        else:
            ids.discard(args[3])
        if ids:
            window.user_vars[VAR_AGENTS] = ",".join(sorted(ids))
        else:
            window.user_vars.pop(VAR_AGENTS, None)
        _attach(window)
        _refresh(window)
        return
    transcript = args[3] if len(args) > 3 else ""
    _attach(window)
    # Each call is a new state or a new prompt: start the footer check over.
    _reset_idle(window)
    window.user_vars[VAR_STATE] = state
    if transcript:
        window.user_vars[VAR_TRANSCRIPT] = transcript
        try:
            window.user_vars[VAR_OFFSET] = str(os.path.getsize(transcript))
        except OSError:
            window.user_vars[VAR_OFFSET] = "0"
    _refresh(window)
    if state in POLL_STATES:
        _start_timer(boss)
