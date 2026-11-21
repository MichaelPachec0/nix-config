import unittest

import wifi_ethernet_auto as w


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


if __name__ == "__main__":
    unittest.main()
