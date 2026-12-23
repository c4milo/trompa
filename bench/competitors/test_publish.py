"""The tests of what the charts of a release say about the release before: python3 -m unittest discover -s bench/competitors"""

import unittest

import publish
from changes import Change, Changes
from libraries import TROMPA


class Side:
    """The results of machines that each measured one kind of work once. `costs` has the CPU time of each machine."""

    def __init__(self, costs, processor="N2", cpu_us=1000, method=1):
        self.machines = [{"processor": processor, "versions": {TROMPA: "0.1.0, commit 1"}, "method": {"throughput": method},
                          "throughput": {"one": {TROMPA: [{"cpu_us": cpu_us, "statements": cpu_us / cost, "wall_ns": 1_000_000}]}}} for cost in costs]
        self.first = self.machines[0]


class ChangesTest(unittest.TestCase):
    def test_a_change_is_sure_when_each_machine_moved_past_each_one_before(self):
        for before, now, arrow in [([10, 11], [9.6, 9], ""), ([10, 11], [9.5, 9.4], "↓"), ([10, 11], [11.5, 12], ""), ([10, 11], [11.55, 12], "↑"), ([10], [10], "")]:
            self.assertEqual(arrow, Change([[cost] for cost in before], [[cost] for cost in now], is_less_better=True).arrow())
        self.assertTrue(Change([[10]], [[9]], is_less_better=True).is_better)
        self.assertFalse(Change([[10]], [[9]], is_less_better=False).is_better)

    def test_a_number_is_the_median_of_all_runs_as_in_the_chart(self):
        change = Change([[10, 10, 10], [20]], [[5, 7, 9], [11]], is_less_better=True)
        self.assertEqual((10, 8), (change.before, change.now))

    def test_only_one_processor_and_one_way_of_measuring_compare(self):
        self.assertEqual("10%", Changes(Side([9]), Side([10])).cost("one").share())
        self.assertIsNone(Changes(Side([9]), Side([10], processor="N1")).cost("one"))
        self.assertIsNone(Changes(Side([9], method=2), Side([10])).cost("one"))
        self.assertIsNone(Changes(Side([9]), None).cost("one"))
        self.assertIsNone(Changes(Side([9]), Side([10])).cost("copy"))

    def test_results_that_do_not_name_their_method_compare_in_throughput_alone(self):
        now, before = Side([9]), Side([10])
        for machine in now.machines + before.machines:
            del machine["method"]
        self.assertTrue(Changes(now, before).compares("throughput"))
        self.assertFalse(Changes(now, before).compares("latency"))

    def test_a_rate_that_the_server_set_says_nothing_of_trompa(self):
        self.assertIsNotNone(Changes(Side([9]), Side([10])).rate("one"))
        self.assertIsNone(Changes(Side([9], cpu_us=500), Side([10])).rate("one"))
        self.assertIsNone(Changes(Side([9]), Side([10], cpu_us=500)).rate("one"))


class PublishTest(unittest.TestCase):
    def test_the_release_before_has_the_next_lower_version(self):
        tags = ["v0.1.0", "v0.9.0", "v0.10.0", "v1.0.0", "nightly", "v2.0.0-rc1"]
        self.assertEqual("v0.9.0", publish.tag_before("v0.10.0", tags))
        self.assertEqual("v1.0.0", publish.tag_before(None, tags))
        self.assertIsNone(publish.tag_before("v0.1.0", tags))

    def test_the_section_takes_the_place_of_the_old_one(self):
        section = publish.section_of("# Title\n\n## Changes since trompa 0.1.0\n\nless\n\n## One row\n\nmore\n", "7", "abc")
        self.assertIn("### Changes since trompa 0.1.0\n\nless\n", section)
        self.assertNotIn("One row", section)
        once = publish.with_section("What is new.", section)
        self.assertEqual(once, publish.with_section(once, section))
        between = publish.with_section("Start.\n\n## Performance\n\nold\n\n## Thanks\n", section)
        self.assertTrue(between.startswith("Start.\n\n" + section) and between.endswith("\n## Thanks\n") and "old" not in between)


if __name__ == "__main__":
    unittest.main()
