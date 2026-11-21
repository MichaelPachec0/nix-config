import os
import shutil
import tempfile
import unittest

import wifi_ethernet_auto as w

# Keep the daemon's journal lines out of the test output.
w.log = lambda msg: None


class ParseMode(unittest.TestCase):
    def test_valid(self):
        for m in ("link", "internet", "off"):
            self.assertEqual(w.parse_mode(m + "\n"), m)

    def test_case_and_whitespace(self):
        self.assertEqual(w.parse_mode("  LINK \n"), "link")

    def test_fallback(self):
        for bad in (None, "", "\n", "garbage", "off extra"):
            self.assertEqual(w.parse_mode(bad), "internet")


class States(unittest.TestCase):
    def test_port_state(self):
        self.assertEqual(w.port_state(False, False, False), "no-carrier")
        self.assertEqual(w.port_state(True, False, False), "no-carrier")
        self.assertEqual(w.port_state(True, True, False), "link")
        self.assertEqual(w.port_state(True, True, True), "internet")
        self.assertEqual(w.port_state(False, True, True), "no-carrier")

    def test_aggregate_best_port_wins(self):
        self.assertEqual(w.aggregate_state([]), "no-carrier")
        self.assertEqual(w.aggregate_state(["link", "no-carrier"]), "link")
        self.assertEqual(w.aggregate_state(["link", "internet"]), "internet")


class Decide(unittest.TestCase):
    def test_wants(self):
        self.assertTrue(w.wants_wifi_off("link", "link"))
        self.assertTrue(w.wants_wifi_off("link", "internet"))
        self.assertFalse(w.wants_wifi_off("link", "no-carrier"))
        self.assertFalse(w.wants_wifi_off("internet", "link"))
        self.assertTrue(w.wants_wifi_off("internet", "internet"))
        for s in ("no-carrier", "link", "internet"):
            self.assertFalse(w.wants_wifi_off("off", s))

    def test_edges_only(self):
        self.assertEqual(w.decide(False, True, False), "off")
        self.assertIsNone(w.decide(True, True, True))
        self.assertIsNone(w.decide(False, False, False))
        self.assertEqual(w.decide(True, False, True), "on")

    def test_manual_off_is_not_undone(self):
        self.assertIsNone(w.decide(True, False, False))


class DebounceTest(unittest.TestCase):
    def test_three_up_two_down(self):
        d = w.Debounce()
        self.assertEqual([d.feed(True) for _ in range(3)], [False, False, True])
        self.assertTrue(d.feed(False))
        self.assertFalse(d.feed(False))

    def test_one_miss_does_not_drop_and_resets_run(self):
        d = w.Debounce()
        for _ in range(3):
            d.feed(True)
        d.feed(False)
        self.assertTrue(d.feed(True))
        self.assertTrue(d.feed(False))

    def test_reset(self):
        d = w.Debounce()
        for _ in range(3):
            d.feed(True)
        d.reset()
        self.assertFalse(d.value)
        self.assertFalse(d.feed(True))


class FakeIo:
    """Stands in for the nmcli/ip/curl layer. ifs maps iface to
    [carrier, has_ipv4, probe_result]."""

    def __init__(self):
        self.ifs = {"eth0": [True, True, True]}
        self.wifi = True
        self.calls = []
        self.set_ok = True
        self.nm_down = False  # nmcli device/radio queries fail
        self.ip_down = False  # ip addr query fails

    def eth_ifaces(self):
        return None if self.nm_down else list(self.ifs)

    def carrier(self, i):
        return self.ifs[i][0]

    def has_ipv4(self, i):
        return None if self.ip_down else self.ifs[i][1]

    def probe(self, i):
        return self.ifs[i][2]

    def wifi_enabled(self):
        return None if self.nm_down else self.wifi

    def set_wifi(self, on):
        if not self.set_ok:
            return False
        self.calls.append(on)
        self.wifi = on
        return True


class Parsers(unittest.TestCase):
    def test_eth_ifaces(self):
        out = "enx38:ethernet\nwlx1:wifi\nbr0:bridge\nlo:loopback\nenp2s0:ethernet\n"
        self.assertEqual(w.parse_eth_ifaces(out), ["enx38", "enp2s0"])

    def test_probe_ok(self):
        self.assertTrue(w.probe_ok(0, "OK\n", "OK"))
        self.assertFalse(w.probe_ok(0, "<html>login</html>", "OK"))
        self.assertFalse(w.probe_ok(28, "", "OK"))
        self.assertTrue(w.probe_ok(0, "anything", ""))

    def test_status(self):
        self.assertEqual(
            w.format_status("internet", True, "link"),
            "state=internet\nwe_disabled=1\nmode=link\n",
        )


class WatcherBase(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.d)
        self.mode = os.path.join(self.d, "mode")
        self.mark = os.path.join(self.d, "mark")
        self.status = os.path.join(self.d, "status")
        self.io = FakeIo()

    def read_status(self):
        with open(self.status) as f:
            return f.read()

    def mk(self):
        return w.Watcher(self.io, self.mode, self.mark, self.status)

    def setmode(self, m):
        with open(self.mode, "w") as f:
            f.write(m)

    def up(self, x):
        for _ in range(3):
            x.step(True)


class WatcherTest(WatcherBase):
    def test_internet_mode_needs_three_probes(self):
        x = self.mk()
        x.step(True)
        x.step(True)
        self.assertEqual(self.io.calls, [])
        x.step(True)
        self.assertEqual(self.io.calls, [False])

    def test_two_failed_probes_turn_wifi_on(self):
        x = self.mk()
        self.up(x)
        self.io.ifs["eth0"][2] = False
        x.step(True)
        self.assertEqual(self.io.calls, [False])
        x.step(True)
        self.assertEqual(self.io.calls, [False, True])

    def test_event_step_does_not_probe(self):
        x = self.mk()
        for _ in range(5):
            x.step(False)
        self.assertEqual(self.io.calls, [])

    def test_cable_pull_is_immediate(self):
        x = self.mk()
        self.up(x)
        self.io.ifs["eth0"][0] = False
        x.step(False)
        self.assertEqual(self.io.calls, [False, True])

    def test_carrier_without_address_is_not_link(self):
        self.setmode("link")
        self.io.ifs["eth0"][1] = False
        x = self.mk()
        x.step(True)
        self.assertEqual(self.io.calls, [])
        self.assertTrue(x.has_carrier)

    def test_link_mode_ignores_probe(self):
        self.setmode("link")
        self.io.ifs["eth0"][2] = False
        x = self.mk()
        x.step(False)
        self.assertEqual(self.io.calls, [False])

    def test_off_mode_restores_wifi_it_disabled(self):
        x = self.mk()
        self.up(x)
        self.setmode("off")
        x.step(False)
        self.assertEqual(self.io.calls, [False, True])

    def test_manual_wifi_on_is_left_alone(self):
        x = self.mk()
        self.up(x)
        self.io.wifi = True
        x.step(True)
        x.step(True)
        self.assertEqual(self.io.calls, [False])

    def test_manual_wifi_off_is_not_undone(self):
        self.io.wifi = False
        x = self.mk()
        self.up(x)
        self.io.ifs["eth0"][0] = False
        x.step(False)
        self.assertEqual(self.io.calls, [])

    def test_restart_keeps_mark(self):
        x = self.mk()
        self.up(x)
        self.io.ifs["eth0"][0] = False
        y = self.mk()
        y.step(False)
        self.assertEqual(self.io.calls, [False, True])

    def test_restart_while_still_wired_does_nothing(self):
        self.setmode("link")
        x = self.mk()
        x.step(False)
        y = self.mk()
        y.step(False)
        self.assertEqual(self.io.calls, [False])
        self.assertIn("we_disabled=1", self.read_status())

    def test_iface_vanishes(self):
        x = self.mk()
        self.up(x)
        self.io.ifs.clear()
        x.step(False)
        self.assertEqual(self.io.calls, [False, True])
        self.assertFalse(x.has_carrier)

    def test_two_ports_best_wins(self):
        self.io.ifs["eth1"] = [True, True, False]
        x = self.mk()
        self.up(x)
        self.assertEqual(self.io.calls, [False])
        self.assertIn("state=internet", self.read_status())

    def test_status_file(self):
        x = self.mk()
        self.up(x)
        self.assertEqual(
            self.read_status(),
            "state=internet\nwe_disabled=1\nmode=internet\n",
        )

    def test_set_wifi_failure_does_not_set_mark(self):
        self.io.set_ok = False
        x = self.mk()
        self.up(x)
        self.assertIn("we_disabled=0", self.read_status())


class IoFailures(unittest.TestCase):
    """A missing or failing tool must give the safe value, never raise."""

    def setUp(self):
        self.io = w.Io("http://127.0.0.1:9/", "OK")
        self.io.run = self.boom

    def boom(self, argv):
        raise OSError("tool missing")

    def test_all_methods_swallow_errors(self):
        # None = "could not tell", so the watcher keeps its last state
        # instead of reading a tool failure as a pulled cable.
        self.assertIsNone(self.io.eth_ifaces())
        self.assertIsNone(self.io.has_ipv4("eth0"))
        self.assertFalse(self.io.probe("eth0"))
        self.assertIsNone(self.io.wifi_enabled())
        self.assertFalse(self.io.set_wifi(True))
        self.assertFalse(self.io.carrier("no-such-iface-xyz"))


class ReviewFixes(WatcherBase):
    """Sequences found in review where WiFi ended up wrong."""

    def test_restart_in_internet_mode_does_not_flap(self):
        x = self.mk()
        self.up(x)
        y = self.mk()
        for _ in range(4):
            y.step(True)
        self.assertEqual(self.io.calls, [False])

    def test_restart_then_internet_gone_turns_wifi_on(self):
        x = self.mk()
        self.up(x)
        self.io.ifs["eth0"][2] = False
        y = self.mk()
        y.step(True)
        self.assertEqual(self.io.calls, [False])
        y.step(True)
        self.assertEqual(self.io.calls, [False, True])

    def test_reboot_away_from_dock_restores_wifi(self):
        x = self.mk()
        self.up(x)
        # Reboot: NetworkManager restores "radio off"; the cable is gone.
        self.io.ifs["eth0"][0] = False
        y = self.mk()
        y.step(True)
        self.assertEqual(self.io.calls, [False, True])

    def test_reboot_docked_then_unplug_restores_wifi(self):
        x = self.mk()
        self.up(x)
        y = self.mk()
        y.step(True)
        self.assertEqual(self.io.calls, [False])
        self.io.ifs["eth0"][0] = False
        y.step(False)
        self.assertEqual(self.io.calls, [False, True])

    def test_boot_docked_waits_for_dhcp_before_deciding(self):
        x = self.mk()
        self.up(x)
        # Reboot on the dock: carrier is there, the DHCP address is not yet.
        self.io.ifs["eth0"][1] = False
        now = [100.0]
        y = w.Watcher(self.io, self.mode, self.mark, self.status, clock=lambda: now[0])
        y.step(True)
        self.assertEqual(self.io.calls, [False])
        self.assertTrue(y.pending)
        self.io.ifs["eth0"][1] = True
        now[0] += 5
        y.step(True)
        y.step(True)
        self.assertEqual(self.io.calls, [False])
        self.assertFalse(y.pending)

    def test_boot_grace_ends_if_no_address_comes(self):
        x = self.mk()
        self.up(x)
        self.io.ifs["eth0"][1] = False
        now = [100.0]
        y = w.Watcher(self.io, self.mode, self.mark, self.status, clock=lambda: now[0])
        y.step(True)
        now[0] += w.START_GRACE_S + 1
        y.step(True)
        self.assertEqual(self.io.calls, [False, True])

    def test_restart_keeps_manual_wifi_on(self):
        x = self.mk()
        self.up(x)
        self.io.wifi = True  # owner turned it back on while wired
        x.step(True)
        y = self.mk()
        for _ in range(4):
            y.step(True)
        self.assertEqual(self.io.calls, [False])
        self.assertTrue(self.io.wifi)

    def test_device_list_failure_keeps_state(self):
        x = self.mk()
        self.up(x)
        self.io.nm_down = True
        x.step(True)
        self.assertEqual(self.io.calls, [False])
        self.assertTrue(x.has_carrier)
        self.assertTrue(x.pending)
        self.io.nm_down = False
        x.step(True)
        self.assertFalse(x.pending)
        self.assertEqual(self.io.calls, [False])

    def test_address_query_failure_keeps_state(self):
        x = self.mk()
        self.up(x)
        self.io.ip_down = True
        x.step(True)
        self.assertEqual(self.io.calls, [False])
        self.assertTrue(x.pending)

    def test_failed_wifi_on_is_retried(self):
        x = self.mk()
        self.up(x)
        self.io.ifs["eth0"][0] = False
        self.io.set_ok = False
        x.step(False)
        self.assertTrue(x.pending)
        self.assertIn("we_disabled=1", self.read_status())
        self.io.set_ok = True
        x.step(False)
        self.assertEqual(self.io.calls, [False, True])
        self.assertFalse(x.pending)

    def test_failed_wifi_off_is_retried(self):
        self.io.set_ok = False
        x = self.mk()
        self.up(x)
        self.assertTrue(x.pending)
        self.io.set_ok = True
        x.step(True)
        self.assertEqual(self.io.calls, [False])
        self.assertIn("we_disabled=1", self.read_status())

    def test_unknown_radio_state_is_retried(self):
        x = self.mk()
        x.step(True)
        x.step(True)
        self.io.nm_down = True
        x.step(True)  # third good probe would be the off edge
        self.assertEqual(self.io.calls, [])
        self.io.nm_down = False
        x.step(True)
        x.step(True)
        self.assertEqual(self.io.calls, [False])

    def test_mark_dropped_when_owner_takes_radio_back(self):
        x = self.mk()
        self.up(x)
        self.io.wifi = True  # owner: on by hand
        x.step(True)
        self.io.wifi = False  # owner: off by hand
        x.step(True)
        self.io.ifs["eth0"][0] = False
        x.step(False)
        self.assertEqual(self.io.calls, [False])
        self.assertFalse(self.io.wifi)


class ModeFileSafety(unittest.TestCase):
    """The mode file sits in a directory a whole group may write."""

    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.d)
        self.p = os.path.join(self.d, "mode")

    def test_binary_content_falls_back(self):
        with open(self.p, "wb") as f:
            f.write(b"\xff\xfe\x00garbage")
        self.assertEqual(w.parse_mode(w.read_small(self.p)), "internet")

    def test_fifo_does_not_block(self):
        os.mkfifo(self.p)
        self.assertIsNone(w.read_small(self.p))

    def test_symlink_is_not_followed(self):
        os.symlink("/dev/zero", self.p)
        self.assertIsNone(w.read_small(self.p))

    def test_directory_falls_back(self):
        os.mkdir(self.p)
        self.assertIsNone(w.read_small(self.p))

    def test_long_file_is_cut(self):
        with open(self.p, "w") as f:
            f.write("x" * 100000)
        self.assertLessEqual(len(w.read_small(self.p)), 64)

    def test_regular_file(self):
        with open(self.p, "w") as f:
            f.write("link\n")
        self.assertEqual(w.read_small(self.p), "link\n")


class Hardening(unittest.TestCase):
    def test_probe_fails_on_http_error_status(self):
        io = w.Io("http://127.0.0.1:9/", "")
        seen = []
        io.run = lambda argv: (seen.append(argv), (0, "x"))[1]
        io.probe("eth0")
        self.assertIn("-f", seen[0])

    def test_state_lives_outside_run(self):
        mode, persist, status = w.state_paths("/var/lib/x", "/run/x")
        self.assertEqual(mode, "/var/lib/x/mode")
        self.assertTrue(persist.startswith("/var/lib/x/daemon/"))
        self.assertTrue(status.startswith("/run/x/"))

    def test_safe_step_survives_exception(self):
        class Boom:
            pending = False

            def step(self, run_probe):
                raise RuntimeError("bug")

        b = Boom()
        w.safe_step(b, True)
        self.assertTrue(b.pending)


if __name__ == "__main__":
    unittest.main()
