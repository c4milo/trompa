"""What changed in trompa since the release before.

Two processors do not compare, so each machine is held only against the machines of that release with the same processor.
Two machines with the same processor still differ by a few percent. So a change is sure only when every machine is
better than every machine of the release before by `CHANGE_MIN` or more, or worse by that much.
"""

import statistics

from libraries import TROMPA
from measures import FULL_CORE, core_of, cost_of, rate_of

CHANGE_MIN = 0.05


class Change:
    """One number of trompa. `before` and `now` have a list for each machine, with the number of each run.

    The median is that of all runs, as in the chart. Whether the change is sure depends on the median of each machine."""

    def __init__(self, before, now, is_less_better):
        self.before, self.now = (statistics.median(value for runs in side for value in runs) for side in (before, now))
        before, now = ([statistics.median(runs) for runs in side] for side in (before, now))
        self.ratio = self.now / self.before
        self.is_sure = min(now) >= max(before) * (1 + CHANGE_MIN) or max(now) <= min(before) * (1 - CHANGE_MIN)
        self.is_better = (self.ratio < 1) == is_less_better

    def arrow(self):
        """Up when the number went up, or down. Empty when the change is not sure."""
        return ("↑" if self.ratio > 1 else "↓") if self.is_sure else ""

    def share(self):
        return f"{abs(self.ratio - 1):.0%}"


class Changes:
    """`previous` has the results of the release before, or it is None when there is none."""

    def __init__(self, results, previous):
        self.previous = previous
        if previous is None:
            return
        self.tag = previous.first["versions"][TROMPA].split(",")[0]
        shared = {machine["processor"] for machine in results.machines} & {machine["processor"] for machine in previous.machines}
        self.now, self.before = ([machine for machine in side.machines if machine["processor"] in shared] for side in (results, previous))

    def compares(self, part):
        """Whether `part` was measured in the same way, on the same processor."""
        if self.previous is None or len(self.now) == 0:
            return False
        methods = {method(machine, part) for machine in self.now + self.before}
        return len(methods) == 1 and None not in methods

    def cost(self, panel):
        return self.of_runs("throughput", lambda machine: machine["throughput"].get(panel, {}).get(TROMPA), cost_of, is_less_better=True)

    def rate(self, panel):
        """Null when trompa waited for the server, before or now. The rate is then that of the server."""
        core = self.of_runs("throughput", lambda machine: machine["throughput"].get(panel, {}).get(TROMPA), core_of, is_less_better=False)
        if core is None or min(core.before, core.now) < FULL_CORE:
            return None
        return self.of_runs("throughput", lambda machine: machine["throughput"][panel][TROMPA], rate_of, is_less_better=False)

    def percentile(self, panel, rate, name):
        """`name` is that of a field, such as `p50_ns`."""
        def runs_of(machine):
            runs = machine["latency"].get(panel, {}).get(TROMPA, {}).get(rate, [])
            return runs if all(name in run for run in runs) else None
        return self.of_runs("latency", runs_of, lambda run: run[name], is_less_better=True)

    def of_runs(self, part, runs_of, number, is_less_better):
        if not self.compares(part):
            return None
        sides = [[runs_of(machine) for machine in side] for side in (self.before, self.now)]
        if not all(runs for side in sides for runs in side):
            return None
        return Change(*([list(map(number, runs)) for runs in side] for side in sides), is_less_better)


def method(machine, part):
    """The number of the method, or None when it is not known. The first results do not name it. Their throughput was
    measured by method 1, and some of their latencies by method 1 and others by method 2."""
    return machine.get("method", {"throughput": 1}).get(part)
