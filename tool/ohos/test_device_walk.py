import unittest
from unittest.mock import patch

from device_walk import Node, StopWalk, Walk, button, guard, locate_game, selected_tab
from frame_metrics import distribution, measure, spans, surface_times
from walk_report import summarize


def event(name, ts, phase="i", tid=1, **kwargs):
    return {"name": name, "ts": ts, "ph": phase, "pid": 8, "tid": tid, **kwargs}


class MetricsTest(unittest.TestCase):
    def setUp(self):
        self.events = [
            event("SuperXD.motion.start", 10000),
            event("SuperXD.motion.end", 110000),
            event("Animator::BeginFrame", 9700, "X", dur=16000),
            event("GPURasterizer::Draw", 26000, "X", 2, dur=18500),
        ]

    def test_slow_and_final_presentation_are_included(self):
        stamps = [20, 5000, 18500, 26840, 76840, 85180, 93520, 140000, 190000]
        row = measure(self.events, stamps, 0, 200000)
        motion = row["animation"]
        self.assertEqual(motion["first_present_ms"], 8.5)
        self.assertEqual(motion["gaps_us"], [8340, 50000, 8340, 8340, 46480])
        self.assertEqual(motion["max_ms"], 50)
        self.assertEqual(motion["p95_ms"], 50)
        self.assertEqual(motion["over_25_ms"], 2)
        self.assertEqual(row["ui"]["max_ms"], 16)
        self.assertEqual(row["raster"]["max_ms"], 18.5)

    def test_missing_or_disjoint_windows_never_claim_success(self):
        for events in [self.events[1:], self.events + self.events, self.events[:-1]]:
            self.assertIsNone(measure(events, [15000, 30000, 110000], 0, 160000)["animation"])
        for stamps in [[], [1000, 9000], [15000, 30000], [15000, 150000]]:
            self.assertIsNone(measure(self.events, stamps, 0, 160000)["animation"])
        self.assertIsNone(distribution([]))

    def test_render_service_uses_second_field_in_nanoseconds(self):
        raw = "surface [oh_flutter_1Surface]:\n2000:317000\n2000:317000\n1000:311000\n4000:0\n0\n"
        self.assertEqual(surface_times(raw), [311, 317])

    def test_summary_keeps_missing_entries_and_incomplete_visits(self):
        data = [{"step": "catalog", "status": "inventory", "entries": {
            "pages": {"/legal/:kind": "legal", "/boot": "boot"}, "sections": {"cinema.parse": "parse"},
        }}, {"step": "/legal/privacy", "status": "visited", "metrics": measure(self.events, [], 0, 160000)}]
        table = {item["step"]: item for item in summarize(data)}
        self.assertEqual(table["/boot"]["results"], "not_run")
        self.assertEqual(table["cinema.parse"]["results"], "not_run")
        self.assertEqual(table["/legal/service"]["visits"], 0)
        self.assertEqual(table["/legal/privacy"]["measured"], 0)
        self.assertIsNone(table["/legal/privacy"]["gap_max_ms"])

    def test_sort_and_pair_per_thread(self):
        events = [event("A", 1, "B"), event("B", 3, "B"), event("A", 11, "E"),
                  event("B", 6, "E"), event("A", 5, "B", 2), event("A", 12, "E", 2)]
        self.assertEqual(list(spans(events)), [("B", 3, 3), ("A", 1, 10), ("A", 5, 7)])


class NavigationTest(unittest.TestCase):
    def test_game_lookup_scrolls_back_after_overshoot_and_skips_chips(self):
        names = ["甲", "乙", "丙", "丁"]
        screen = [
            Node("游乐场", False, False, (0, 10, 1200, 160)),
            Node("甲", True, False, (50, 200, 520, 320)),
            Node("乙", True, False, (40, 550, 1160, 900)),
            Node("丙", True, False, (40, 900, 1160, 1250)),
            Node("丁", True, False, (40, 2340, 1160, 2400)),
        ]
        back = locate_game(screen, names, "甲")
        self.assertEqual(back[0], "swipe")
        self.assertGreater(back[4], back[2])
        self.assertEqual(locate_game(screen, names, "乙"), ("click", 600, 725))
        forward = locate_game(screen, names, "丁")
        self.assertEqual(forward[0], "swipe")
        self.assertLess(forward[4], forward[2])

    @patch("device_walk.shell")
    def test_focus_requires_expected_pid_and_window(self, shell):
        shell.return_value = "superxd0 0 410 710 1\nsystem 0 22 90 0\nFocus window: 710"
        guard("410")
        with self.assertRaises(StopWalk):
            guard("41")
        shell.return_value = shell.return_value.replace("window: 710", "window: 90")
        with self.assertRaises(StopWalk):
            guard("410")

    def test_labels_do_not_match_similar_or_ambiguous_actions(self):
        node = Node("课表", True, False, (0, 0, 20, 30))
        self.assertEqual(button([node], "课表"), (10, 15))
        self.assertFalse(selected_tab([node], "课表"))
        for screen in [[node, node], [Node("课表同步", True, False, node.bounds)]]:
            with self.assertRaises(StopWalk):
                button(screen, "课表", first_line=True)

    @patch("device_walk.time.sleep")
    @patch("device_walk.layout", side_effect=[[], [], [Node("目的页", False, False, (0, 0, 20, 30))]])
    @patch("device_walk.record", return_value={})
    def test_slow_page_is_not_tapped_twice(self, record, layout, sleep):
        from io import StringIO
        walk = Walk({}, "3", None, StringIO())
        walk.visit("test", ("keyEvent", "Back"), lambda screen: bool(screen))
        self.assertEqual(record.call_count, 1)
        self.assertEqual(layout.call_count, 3)


if __name__ == "__main__":
    unittest.main()
