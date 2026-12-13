import json
import os
import stat
import tempfile
import unittest
from unittest import mock

import kitty_tabs_watcher as w


class Tab:
    def __init__(self, id, title):
        self.id = id
        self.title = title


class TM:
    def __init__(self, tabs, active):
        self.tabs = tabs
        self.active_tab = active


class Boss:
    def __init__(self, m):
        self.os_window_map = m


def make_boss():
    a, b = Tab(1, 'a'), Tab(2, 'b')
    return Boss({7: TM([a, b], b)})


class FakeKitty:
    def __enter__(self):
        import sys
        import types
        self.timers = []
        k = types.ModuleType('kitty')
        f = types.ModuleType('kitty.fast_data_types')

        def add_timer(cb, delay, repeats):
            self.timers.append((cb, delay, repeats))
            return len(self.timers)
        f.add_timer = add_timer
        f.current_focused_os_window_id = lambda: 7
        k.fast_data_types = f
        self.patch = mock.patch.dict(sys.modules, {
            'kitty': k, 'kitty.fast_data_types': f})
        self.patch.start()
        return self

    def __exit__(self, *a):
        self.patch.stop()


class SnapshotTests(unittest.TestCase):
    def test_snapshot_shape(self):
        s = w.snapshot(make_boss(), 7)
        self.assertEqual(s['v'], 1)
        self.assertEqual(s['pid'], os.getpid())
        self.assertIsInstance(s['start'], int)
        self.assertEqual(s['os_windows'], [{
            'id': 7, 'focused': True, 'tabs': [
                {'id': 1, 'title': 'a', 'active': False},
                {'id': 2, 'title': 'b', 'active': True}]}])

    def test_proc_start_time_self(self):
        with open('/proc/self/stat') as f:
            line = f.read()
        want = int(line[line.rindex(')') + 2:].split()[19])
        got = w.proc_start_time(os.getpid())
        self.assertIsInstance(got, int)
        self.assertGreater(got, 0)
        self.assertEqual(got, want)

    def test_parse_stat_start_tricky_comm(self):
        rest = ' '.join(['S'] + [str(i) for i in range(1, 19)] + ['12345', '9'])
        line = '42 (a) (b) c) ' + rest + '\n'
        self.assertEqual(w.parse_stat_start(line), 12345)


class FileTests(unittest.TestCase):
    def test_write_state_atomic_and_mode(self):
        with tempfile.TemporaryDirectory() as t:
            d = os.path.join(t, 'kitty-tabs')
            state = {'v': 1, 'pid': os.getpid(), 'os_windows': []}
            w.write_state(d, state)
            self.assertEqual(os.listdir(d), ['%d.json' % os.getpid()])
            with open(os.path.join(d, '%d.json' % os.getpid())) as f:
                self.assertEqual(json.load(f), state)
            self.assertEqual(stat.S_IMODE(os.stat(d).st_mode), 0o700)

    def test_remove_state_missing_ok(self):
        with tempfile.TemporaryDirectory() as t:
            w.remove_state(t, 99999999)
            open(os.path.join(t, '5.json'), 'w').close()
            w.remove_state(t, 5)
            self.assertEqual(os.listdir(t), [])


class DebouncerTests(unittest.TestCase):
    def test_debouncer_coalesces(self):
        timers = []
        fired = []
        d = w.Debouncer(0.15, lambda: fired.append(1),
                        lambda cb, delay, repeats: timers.append((cb, delay, repeats)))
        for _ in range(50):
            d.poke()
        self.assertEqual(len(timers), 1)
        self.assertEqual(timers[0][1], 0.15)
        self.assertFalse(timers[0][2])
        timers[0][0](1)
        self.assertEqual(fired, [1])
        d.poke()
        self.assertEqual(len(timers), 2)


class DebouncerFailTests(unittest.TestCase):
    def test_add_timer_failure_does_not_stick(self):
        calls = []

        def bad(cb, delay, repeats):
            raise RuntimeError('x')
        d = w.Debouncer(0.15, lambda: None, bad)
        with self.assertRaises(RuntimeError):
            d.poke()
        d.add_timer = lambda cb, delay, repeats: calls.append(cb)
        d.poke()
        self.assertEqual(len(calls), 1)


class HookTests(unittest.TestCase):
    def setUp(self):
        w._reset_for_tests()

    def test_identical_snapshot_skips_write(self):
        with tempfile.TemporaryDirectory() as t, \
                mock.patch.object(w, 'state_dir', return_value=t), \
                mock.patch.object(w, 'write_state',
                                  wraps=w.write_state) as ws:
            w.flush(make_boss(), 7)
            w.flush(make_boss(), 7)
            self.assertEqual(ws.call_count, 1)
            b = make_boss()
            b.os_window_map[7].tabs[0].title = 'changed'
            w.flush(b, 7)
            self.assertEqual(ws.call_count, 2)

    def test_hook_exception_swallowed(self):
        class Bad:
            @property
            def os_window_map(self):
                raise RuntimeError('boom')
        with FakeKitty() as fk, mock.patch.object(w, 'traceback') as tb:
            w.on_tab_bar_dirty(Bad(), None, {})
            self.assertEqual(len(fk.timers), 1)
            fk.timers[0][0](1)
            w.on_tab_bar_dirty(Bad(), None, {})
            fk.timers[-1][0](1)
        self.assertEqual(tb.print_exc.call_count, 1)

    def test_on_quit_cancelled_keeps_file_and_resets_last(self):
        with tempfile.TemporaryDirectory() as t, \
                mock.patch.object(w, 'state_dir', return_value=t):
            p = os.path.join(t, '%d.json' % os.getpid())
            w.flush(make_boss(), 7)
            w.on_quit(None, None, {'confirmed': False})
            self.assertTrue(os.path.exists(p))
            w.on_quit(None, None, {'confirmed': True, 'aborted': True})
            self.assertTrue(os.path.exists(p))
            w.on_quit(None, None, {'confirmed': True})
            self.assertFalse(os.path.exists(p))
            w.flush(make_boss(), 7)
            self.assertTrue(os.path.exists(p))

    def test_flush_rewrites_externally_deleted_file(self):
        with tempfile.TemporaryDirectory() as t, \
                mock.patch.object(w, 'state_dir', return_value=t):
            p = os.path.join(t, '%d.json' % os.getpid())
            w.flush(make_boss(), 7)
            os.unlink(p)
            w.flush(make_boss(), 7)
            self.assertTrue(os.path.exists(p))

    def test_hooks_write_via_timer(self):
        for hook in (w.on_load, w.on_tab_bar_dirty, w.on_focus_change):
            w._reset_for_tests()
            with tempfile.TemporaryDirectory() as t, \
                    mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': t}), \
                    mock.patch.object(w.atexit, 'register'), \
                    FakeKitty() as fk:
                boss = make_boss()
                if hook is w.on_load:
                    hook(boss, {})
                else:
                    hook(boss, None, {})
                self.assertEqual(len(fk.timers), 1)
                cb, delay, repeats = fk.timers[0]
                self.assertEqual(delay, 0.15)
                self.assertFalse(repeats)
                cb(1)
                with open(os.path.join(t, 'kitty-tabs',
                                       '%d.json' % os.getpid())) as f:
                    got = json.load(f)
                self.assertEqual(got['os_windows'][0]['id'], 7)
                self.assertTrue(got['os_windows'][0]['focused'])

    def test_loads_via_runpy(self):
        import runpy
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            'kitty_tabs_watcher.py')
        ns = runpy.run_path(path, run_name='__kitty_watcher__')
        for name in ('on_load', 'on_tab_bar_dirty', 'on_focus_change',
                     'on_quit'):
            self.assertTrue(callable(ns[name]))

    def test_atexit_registered_removes_file(self):
        with tempfile.TemporaryDirectory() as t, \
                mock.patch.object(w, 'state_dir', return_value=t):
            with mock.patch.object(w.atexit, 'register') as reg:
                w._ensure_atexit()
                w._ensure_atexit()
                self.assertEqual(reg.call_count, 1)
                fn = reg.call_args[0][0]
            p = os.path.join(t, '%d.json' % os.getpid())
            open(p, 'w').close()
            fn()
            self.assertFalse(os.path.exists(p))


class HealCwdTest(unittest.TestCase):
    def setUp(self):
        self.start = os.getcwd()
        self.addCleanup(os.chdir, self.start)

    def test_valid_directory_is_left_alone(self):
        self.assertFalse(w.heal_cwd())
        self.assertEqual(os.getcwd(), self.start)

    def test_removed_directory_moves_to_home(self):
        with tempfile.TemporaryDirectory() as home:
            gone = tempfile.mkdtemp()
            os.chdir(gone)
            os.rmdir(gone)
            with self.assertRaises(OSError):
                os.getcwd()
            with mock.patch.dict(os.environ, {'HOME': home}):
                self.assertTrue(w.heal_cwd())
            self.assertEqual(os.getcwd(), os.path.realpath(home))
            os.chdir(self.start)


if __name__ == '__main__':
    unittest.main()
