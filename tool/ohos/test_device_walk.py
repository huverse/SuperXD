import json
import unittest
from unittest.mock import ANY, Mock, call, patch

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
        row = measure(self.events, dict.fromkeys(stamps), 0, 200000)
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
            self.assertIsNone(measure(events, dict.fromkeys([15000, 30000, 110000]), 0, 160000)["animation"])
        for stamps in [[], [1000, 9000], [15000, 30000], [15000, 150000]]:
            self.assertIsNone(measure(self.events, dict.fromkeys(stamps), 0, 160000)["animation"])
        self.assertIsNone(distribution([]))

    def test_render_service_uses_second_field_in_nanoseconds(self):
        raw = "surface [oh_flutter_1Surface]:\n2000:317000\n2000:317000\n1000:311000\n4000:0\n0\n"
        self.assertEqual(surface_times(raw), {311: 1, 317: 2})

    def test_queued_buffer_and_nested_costs_use_one_clock_without_event_arguments(self):
        raw = "7600000:15000000\n48000000:55000000\n60000000:63340000\n107000000:112000000"
        events = self.events + [
            event("PAINT", 11900, "X", dur=7200),
            event("CreateGlyphAtlas", 27000, "B", 2, args={"text": "private"}),
            event("UpdateAtlasBitmap::ParallelPath", 28000, "X", 2, dur=3),
            event("UpdateAtlasBitmap::AddCopies", 31000, "B", 2, args={"GlyphCount": "73", "other": "private"}),
            event("UpdateAtlasBitmap::AddCopies", 32000, "E", 2),
            event("UpdateAtlasBitmap::AddCopies", 35000, "X", 2, dur=9, args={"GlyphCount": "private"}),
            event("CreateGlyphAtlas", 39800, "E", 2),
            event("CollectNewGeneration", 37000, "X", 3, dur=1000),
            event("private", 10000, "X", dur=30000),
        ]
        metrics = measure(events, surface_times(raw), 8000, 150000)
        self.assertEqual(metrics["presented_us"], [7000, 47000, 55340, 104000])
        self.assertEqual(metrics["flushed_us"], [-400, 40000, 52000, 99000])
        self.assertEqual(metrics["animation"]["first_flush_ms"], -2.4)
        self.assertEqual(metrics["animation"]["gaps_us"], [40000, 8340, 48660])
        self.assertEqual(metrics["starts_us"]["atlas"], [19000])
        self.assertEqual(metrics["durations_us"]["atlas"], [12800])
        self.assertEqual(metrics["durations_us"]["paint"], [7200])
        self.assertEqual(metrics["durations_us"]["gc_new"], [1000])
        self.assertEqual(metrics["raster"]["max_ms"], 18.5)
        self.assertEqual(metrics["parallel_batches"], 1)
        self.assertEqual(metrics["glyph_batches"], [[23000, 73]])
        self.assertNotIn("private", json.dumps(metrics))

    def test_unknown_flush_and_conflicts_keep_the_presentation(self):
        frames = surface_times("0:15000000\n18000000:17000000\n12000000:30000000\n16000000:30000000\n91000000:111000000")
        metrics = measure(self.events, frames, 0, 150000)
        self.assertEqual(metrics["flushed_us"], [None, None, None, 91000])
        self.assertIsNone(metrics["animation"]["first_flush_ms"])
        self.assertEqual(metrics["animation"]["gaps_us"], [2000, 13000, 81000])

    def test_frames_outside_motion_do_not_fill_missing_costs(self):
        for index in (2, 3):
            events = [dict(e) for e in self.events]
            events[index].update(ts=1000, dur=1000)
            self.assertIsNone(measure(events, dict.fromkeys([15000, 30000, 115000]), 0, 150000)["animation"])

    def test_report_separates_first_interval_and_keeps_old_reports_readable(self):
        one = measure(self.events, {15000: 7000, 65000: 55000, 90000: 81000, 110000: 97000}, 0, 150000)
        old = measure(self.events, dict.fromkeys([15000, 25000, 80000, 110000]), 0, 150000)
        old["animation"].pop("first_flush_ms", None)
        rows = [{"step": "about", "status": "visited", "metrics": m} for m in (one, old)]
        summary, = summarize(rows)
        self.assertEqual(summary["first_gap_max_ms"], 50)
        self.assertEqual(summary["later_gap_max_ms"], 55)
        self.assertEqual(summary["first_flush_known"], 1)
        self.assertEqual(summary["flushed_before_start"], 1)
        self.assertEqual(summary["over_25_ms"], 3)
        self.assertIsNone(summary["atlas_max_ms"])

    def test_summary_keeps_missing_entries_and_incomplete_visits(self):
        data = [{"step": "catalog", "status": "inventory", "entries": {
            "pages": {"/legal/:kind": "legal", "/boot": "boot"}, "sections": {"cinema.parse": "parse"},
        }}, {"step": "/legal/privacy", "status": "visited", "metrics": measure(self.events, {}, 0, 160000)}]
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
    @patch("device_walk.layout", return_value=[])
    def test_focus_groups_use_only_the_requested_path_and_return(self, layout):
        path = "/playground/cipher"
        walk = Walk({"games": {"/playground/other": "甲", path: "乙"}}, "3", None, None)
        actions = Mock()
        walk.tab, walk.enter, walk.game, walk.back = actions.tab, actions.enter, actions.game, actions.back
        walk.terms()
        walk.cipher()
        self.assertEqual(actions.mock_calls, [
            call.tab("/mine"), call.enter("about", "关于"), call.enter("/legal/service", "用户协议"),
            call.back("/legal/service", ANY), call.back("about", ANY),
            call.tab("/service"), call.enter("/playground", "游乐场"), call.game(path, "乙"),
            call.back("/playground", ANY),
        ])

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

    @patch("device_walk.layout", return_value=[])
    def test_academic_requires_core_entries_and_skips_only_optional_evaluation(self, layout):
        from io import StringIO
        entries = {
            "tabs": {"/service": "服务"},
            "academic": {"/schedule": "课表", "/grades": "成绩", "/evaluation": "教学评价"},
        }

        def make_walk(academic_nodes):
            report = StringIO()
            walk = Walk(entries, "3", None, report)
            walk.screen = list(academic_nodes)
            visited = []
            walk.tab = lambda route: visited.append(("tab", route))

            def fake_enter(step, label, expected=None):
                if step not in ("/academic", "/academic/records", "manage"):
                    button(walk.screen, label, first_line=True)
                visited.append(("enter", step))

            walk.enter = fake_enter
            walk.back = lambda step, expected: visited.append(("back", step))
            return walk, visited, report

        # 缺课表或成绩必须抛 StopWalk，不得静默跳过。
        for broken in [
            [Node("成绩", True, False, (0, 0, 20, 30))],
            [Node("课表", True, False, (0, 0, 20, 30))],
            [Node("课表", True, False, (0, 0, 20, 30)), Node("课表", True, False, (0, 40, 20, 70)), Node("成绩", True, False, (0, 80, 20, 110))],
        ]:
            walk, _, _ = make_walk(broken)
            with self.assertRaises(StopWalk):
                walk.academic()

        # 成绩带换行副文案正常匹配；无教学评价入口时仅记录 not_visible 并继续。
        walk, visited, report = make_walk([
            Node("课表", True, False, (0, 0, 20, 30)),
            Node("成绩\n2026-2027学年", True, False, (0, 40, 20, 70)),
        ])
        walk.academic()
        self.assertIn(("enter", "/schedule"), visited)
        self.assertIn(("enter", "manage"), visited)
        self.assertIn(("enter", "/grades"), visited)
        self.assertNotIn(("enter", "/evaluation"), visited)
        self.assertIn('"/evaluation", "status": "not_visible"', report.getvalue())

        # 有教学评价入口时正常进入并立即返回（不触发写入）。
        walk2, visited2, _ = make_walk([
            Node("课表", True, False, (0, 0, 20, 30)),
            Node("成绩\n2026-2027学年", True, False, (0, 40, 20, 70)),
            Node("教学评价\n快捷提交", True, False, (0, 80, 20, 110)),
        ])
        walk2.academic()
        self.assertIn(("enter", "/evaluation"), visited2)
        self.assertIn(("back", "/evaluation"), visited2)


if __name__ == "__main__":
    unittest.main()
