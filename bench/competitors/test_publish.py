"""The tests of what the charts say about the release before: python3 -m unittest discover -s bench/competitors"""

import unittest

import chart
import compare
import publish
import release_before
from changes import Change, Changes
from libraries import TROMPA


def run_of(cost, cpu_us=1000):
    return {"cpu_us": cpu_us, "statements": cpu_us / cost, "wall_ns": 1_000_000}


def machine_of(now, before, panel="one"):
    """The results of a machine that ran both versions once."""
    return {"before": {"version": "0.1.0, commit 1", "throughput": {panel: [before]}}, "throughput": {"one": {TROMPA: [now]}}}


class ChangesTest(unittest.TestCase):
    def test_a_change_is_sure_when_each_machine_shows_it(self):
        for before, now, arrow in [([10, 20], [9.5, 18], "↓"), ([10, 20], [9.6, 18], ""), ([10, 20], [10.5, 22], "↑"), ([10, 20], [10.4, 22], ""), ([10, 20], [9, 22], ""), ([10], [10], "")]:
            self.assertEqual(arrow, Change([[cost] for cost in before], [[cost] for cost in now], is_less_better=True).arrow())
        self.assertTrue(Change([[10]], [[9]], is_less_better=True).is_better)
        self.assertFalse(Change([[10]], [[9]], is_less_better=False).is_better)

    def test_the_change_is_that_of_the_middle_machine(self):
        change = Change([[1, 10, 100], [20], [40]], [[9, 9, 1], [40], [20]], is_less_better=True)
        self.assertEqual(([0.9, 2, 0.5], 0.9), (change.ratios, change.ratio))

    def test_each_machine_has_its_change_in_the_table(self):
        for costs, row in [((10.4, 9.2, 10.01), "not sure | +4%, -8%, 0%"), ((10.4, 9.6, 10), "none | +4%, -4%, 0%"), ((9, 8.8, 9.2), "**10% less** | -10%, -12%, -8%")]:
            machines = [machine_of(run_of(now), run_of(10)) for now in costs]
            self.assertIn(f"| CPU time: One row | {row} |", chart.write_changes(Changes(machines), ["one"], {}))

    def test_a_work_compares_when_both_versions_ran_it_on_each_machine(self):
        both, other = machine_of(run_of(9), run_of(10)), machine_of(run_of(9), run_of(10), panel="copy")
        changes = Changes([both, both])
        self.assertEqual(("0.1.0", "10%"), (changes.tag, changes.cost("one").share()))
        self.assertIsNone(changes.cost("copy"))
        self.assertIsNone(Changes([both, other]).cost("one"))
        self.assertIsNone(changes.percentile("one", "1000", "p50_ns"))

    def test_nothing_compares_without_a_release_before(self):
        machine = machine_of(run_of(9), run_of(10))
        del machine["before"]
        changes = Changes([machine])
        self.assertEqual((None, None), (changes.tag, changes.cost("one")))

    def test_a_percentile_that_a_run_does_not_have_says_nothing(self):
        for before, share in [({"p50_ns": 10}, "10%"), ({}, None)]:
            machine = {"before": {"version": "0.1.0", "latency": {"one": {"1000": [before]}}}, "latency": {"one": {TROMPA: {"1000": [{"p50_ns": 9}]}}}}
            change = Changes([machine]).percentile("one", "1000", "p50_ns")
            self.assertEqual(share, change and change.share())

    def test_a_rate_that_the_server_set_says_nothing_of_trompa(self):
        self.assertIsNotNone(Changes([machine_of(run_of(9), run_of(10))]).rate("one"))
        self.assertIsNone(Changes([machine_of(run_of(9, cpu_us=500), run_of(10))]).rate("one"))
        self.assertIsNone(Changes([machine_of(run_of(9), run_of(10, cpu_us=500))]).rate("one"))
        self.assertIsNone(Changes([machine_of(run_of(9), run_of(10)), machine_of(run_of(9, cpu_us=500), run_of(10))]).rate("one"))


class ReleaseBeforeTest(unittest.TestCase):
    def test_the_newest_release_has_the_highest_version(self):
        self.assertEqual("v0.10.0", release_before.newest(["v0.1.0", "v0.10.0", "v0.9.0", "nightly", "v2.0.0-rc1"]))
        self.assertIsNone(release_before.newest(["nightly"]))

    def test_the_older_program_lacks_a_new_work_and_one_that_it_does_in_another_way(self):
        self.assertEqual(["many", "copy"], release_before.lacks_of({"one": 1, "many": 1, "throughput": 2}, {"one": 1, "many": 2, "copy": 1}))

    def test_its_numbers_are_apart_from_those_of_the_libraries(self):
        name = release_before.NAME
        results = {"versions": {name: "0.1.0", TROMPA: "0.2.0"}, "throughput": {"one": {name: [1], TROMPA: [2]}, "copy": {TROMPA: [3]}}}
        compare.set_apart(results)
        self.assertEqual({"versions": {TROMPA: "0.2.0"}, "throughput": {"one": {TROMPA: [2]}, "copy": {TROMPA: [3]}},
                          "before": {"version": "0.1.0", "throughput": {"one": [1]}}}, results)


class PublishTest(unittest.TestCase):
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
