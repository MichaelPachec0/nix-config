# kitty global watcher: publishes this kitty process's tab state to
# $XDG_RUNTIME_DIR/kitty-tabs/<pid>.json (tmpfs, mode 0700 directory) so an
# external window switcher can list every tab, not just each OS window.
#
# Writes are debounced (150 ms, trailing): Claude Code spinner titles change
# the tab title many times a second, and the file only needs the last state
# in each burst. An unchanged snapshot is not rewritten.
#
# kitty imports (add_timer, current_focused_os_window_id) happen lazily inside
# the hooks so the pure helpers can be imported and tested without kitty.
#
# The watcher also keeps kitty's own working directory valid (heal_cwd): it
# is the one hook that runs in every kitty and on every focus change.
#
# on_tab_bar_dirty and on_quit are dispatched only from GLOBAL watchers, so
# this module must be loaded with the `watcher` option in kitty.conf, not
# attached per window.
import atexit
import json
import os
import traceback
from typing import Any, Callable, Dict, Optional

DEBOUNCE_S = 0.15

_last: Optional[Dict[str, Any]] = None
_debouncer: Optional['Debouncer'] = None
_boss: Any = None
_atexit_done = False
_warned = False


def parse_stat_start(line: str) -> int:
    # comm (field 2) may contain spaces and parens; fields resume after the
    # last ')'. starttime is field 22, i.e. index 19 of what follows (state
    # is field 3).
    rest = line[line.rindex(')') + 2:].split()
    return int(rest[19])


def proc_start_time(pid: int) -> int:
    with open('/proc/%d/stat' % pid) as f:
        return parse_stat_start(f.read())


def state_dir() -> str:
    base = os.environ.get('XDG_RUNTIME_DIR') or '/run/user/%d' % os.getuid()
    return os.path.join(base, 'kitty-tabs')


def snapshot(boss: Any, focused_os_window_id: int) -> Dict[str, Any]:
    pid = os.getpid()
    wins = []
    for wid, tm in boss.os_window_map.items():
        active = tm.active_tab
        wins.append({
            'id': wid,
            'focused': wid == focused_os_window_id,
            'tabs': [{'id': t.id, 'title': t.title, 'active': t is active}
                     for t in tm.tabs],
        })
    return {'v': 1, 'pid': pid, 'start': proc_start_time(pid),
            'os_windows': wins}


def write_state(dirpath: str, state: Dict[str, Any]) -> None:
    os.makedirs(dirpath, mode=0o700, exist_ok=True)
    final = os.path.join(dirpath, '%d.json' % state['pid'])
    tmp = final + '.tmp'
    with open(tmp, 'w') as f:
        json.dump(state, f)
    os.replace(tmp, final)


def remove_state(dirpath: str, pid: int) -> None:
    try:
        os.unlink(os.path.join(dirpath, '%d.json' % pid))
    except FileNotFoundError:
        pass


class Debouncer:
    def __init__(self, delay: float, fire: Callable[[], None],
                 add_timer: Callable[..., Any]) -> None:
        self.delay = delay
        self.fire = fire
        self.add_timer = add_timer
        self.pending = False

    def poke(self) -> None:
        if self.pending:
            return
        self.add_timer(self._on_timer, self.delay, False)
        self.pending = True

    def _on_timer(self, timer_id: Any = None) -> None:
        self.pending = False
        self.fire()


def _reset_for_tests() -> None:
    global _last, _debouncer, _boss, _atexit_done, _warned
    _last = _debouncer = _boss = None
    _atexit_done = _warned = False


def _cleanup() -> None:
    remove_state(state_dir(), os.getpid())


def _ensure_atexit() -> None:
    global _atexit_done
    if not _atexit_done:
        _atexit_done = True
        atexit.register(_cleanup)


def flush(boss: Any, focused_os_window_id: int) -> None:
    global _last
    state = snapshot(boss, focused_os_window_id)
    d = state_dir()
    if state == _last and os.path.exists(
            os.path.join(d, '%d.json' % state['pid'])):
        return
    write_state(d, state)
    _last = state


def _fire() -> None:
    from kitty.fast_data_types import current_focused_os_window_id
    flush(_boss, current_focused_os_window_id())


def _guard(fn: Callable[[], None]) -> None:
    global _warned
    try:
        fn()
    except Exception:
        if not _warned:
            _warned = True
            traceback.print_exc()


def _poke(boss: Any) -> None:
    global _debouncer, _boss
    _boss = boss
    if _debouncer is None:
        from kitty.fast_data_types import add_timer
        _debouncer = Debouncer(DEBOUNCE_S, lambda: _guard(_fire), add_timer)
    _ensure_atexit()
    _debouncer.poke()


def heal_cwd() -> bool:
    # kitty starts a window that has no explicit directory in its own
    # working directory (os.getcwd() in kitty/child.py). If that directory
    # was removed after kitty started, getcwd fails and so does every such
    # launch, the kitty-scrollback.nvim loading window among them. Move
    # kitty to the home directory, as kitty itself does at startup when its
    # directory is not valid. Returns True if it had to move.
    try:
        os.getcwd()
        return False
    except OSError:
        os.chdir(os.path.expanduser('~'))
        return True


def on_load(boss: Any, data: Dict[str, Any]) -> None:
    _guard(lambda: _poke(boss))


def on_tab_bar_dirty(boss: Any, window: Any, data: Dict[str, Any]) -> None:
    _guard(lambda: _poke(boss))


def on_focus_change(boss: Any, window: Any, data: Dict[str, Any]) -> None:
    _guard(heal_cwd)
    _guard(lambda: _poke(boss))


def on_quit(boss: Any, window: Any, data: Dict[str, Any]) -> None:
    global _last
    _last = None
    if data.get('confirmed') and not data.get('aborted'):
        _guard(_cleanup)
