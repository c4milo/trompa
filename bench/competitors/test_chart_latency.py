"""The tests of the histograms in the chart of the latency: python3 -m unittest discover -s bench/competitors"""

import unittest

import chart_latency
from measures import BINS_PER_DECADE, Answers, shares_of


class HistogramTest(unittest.TestCase):
    def test_the_shares_are_those_of_all_runs(self):
        self.assertEqual([0.25, 0.75, 0], shares_of([[1, 1, 0], [0, 2, 0]]))

    def test_each_tenth_of_the_answers_is_one_step_lower(self):
        step = chart_latency.SHAPE_HEIGHT / chart_latency.SHARE_DECADES
        for share, steps in [(1, 5), (0.1, 4), (0.001, 2), (0.00001, 0), (0, 0)]:
            self.assertAlmostEqual(steps * step, chart_latency.height_of(share))

    def test_a_decade_has_the_bins_of_the_load_generator(self):
        self.assertEqual([1, 10, 1000], [chart_latency.start_of(decades * BINS_PER_DECADE) for decades in (0, 1, 3)])

    def test_the_axis_has_each_answer_and_each_number_of_the_release_before(self):
        run = {"p50_ns": 1, "p99_ns": 1, "p999_ns": 1, "answered": 1, "cpu_seconds": 1, "wall_ns": 1, "bins": [0] * BINS_PER_DECADE + [1] + [0] * BINS_PER_DECADE}
        for before, low, high in [([], 10, chart_latency.start_of(BINS_PER_DECADE + 1)), ([5, 100], 5, 100)]:
            scale = chart_latency.Scale([{"a": Answers([run])}], before)
            self.assertEqual((low, high), (scale.low, scale.high))


if __name__ == "__main__":
    unittest.main()
