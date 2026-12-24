"""What changed in trompa since the release before.

Both ran in turns on the same machines, so a slow machine or a slow minute meets both. A change is sure only when each
machine shows it: every one is better by `CHANGE_MIN` or more, or every one is worse by that much.
"""

import statistics

from libraries import TROMPA
from measures import FULL_CORE, core_of, cost_of, rate_of

CHANGE_MIN = 0.05


class Change:
    """How one number of trompa moved. `before` and `now` have a list for each machine, with the number of each run. The
    machines are the same on both sides.

    Two processors can be twice as fast as each other, so no number of one machine meets one of another. Each machine has
    its own ratio, and the change is the middle one.

    Two builds of one source can differ by a few percent on each machine, because their code lies at other addresses."""

    def __init__(self, before, now, is_less_better):
        self.ratios = [statistics.median(after) / statistics.median(first) for first, after in zip(before, now, strict=True)]
        self.ratio = statistics.median(self.ratios)
        self.is_sure = min(self.ratios) >= 1 + CHANGE_MIN or max(self.ratios) <= 1 - CHANGE_MIN
        self.is_none = all(abs(ratio - 1) < CHANGE_MIN for ratio in self.ratios)
        self.is_better = (self.ratio < 1) == is_less_better

    def arrow(self):
        """Up when the number went up, or down. Empty when the change is not sure."""
        return ("↑" if self.ratio > 1 else "↓") if self.is_sure else ""

    def share(self):
        return f"{abs(self.ratio - 1):.0%}"


class Changes:
    """`machines` has the results of each machine. `tag` is None when no release before ran on them."""

    def __init__(self, machines):
        self.machines = machines
        version = found(machines[0], "before", "version")
        self.tag = version.split(",")[0] if version else None

    def cost(self, panel):
        return self.of_runs(("throughput", panel), cost_of, is_less_better=True)

    def rate(self, panel):
        """None when trompa waited for the server on a machine, before or now. The rate is then that of the server."""
        sides = self.sides(("throughput", panel), core_of)
        if sides is None or min(statistics.median(runs) for side in sides for runs in side) < FULL_CORE:
            return None
        return self.of_runs(("throughput", panel), rate_of, is_less_better=False)

    def percentile(self, panel, rate, name):
        """`name` is that of a field, such as `p50_ns`. A run that did not answer all has none."""
        return self.of_runs(("latency", panel, rate), lambda run: run.get(name), is_less_better=True)

    def of_runs(self, path, number, is_less_better):
        sides = self.sides(path, number)
        return Change(*sides, is_less_better) if sides else None

    def sides(self, path, number):
        """The numbers of the release before, and those of now. None when one of them did not run this on each machine.
        `path` has the part, the panel, and the rate of a latency."""
        part, panel, *rate = path
        before = [[number(run) for run in found(machine, "before", *path) or []] for machine in self.machines]
        now = [[number(run) for run in found(machine, part, panel, TROMPA, *rate) or []] for machine in self.machines]
        if not all(runs and None not in runs for runs in before + now):
            return None
        return before, now


def found(tree, *path):
    """What lies in a tree of dictionaries under these names, or None."""
    for name in path:
        tree = tree.get(name, {})
    return tree or None
