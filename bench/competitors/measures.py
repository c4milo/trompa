"""What the charts and the tables show, from the runs of one machine or of several."""

import json
import statistics

from compare import holds
from libraries import TROMPA

# Below this share of its core, a library waits for the server, so its rate is no limit of its own.
FULL_CORE = 0.9
# The bins of a decade of time, as in load/constants.zig. The first one begins at a microsecond.
BINS_PER_DECADE = 20
# A percentile needs this many answers beyond it in each run.
ANSWERS_BEYOND_MIN = 10


class Measure:
    """One number of each run of one library."""

    def __init__(self, values):
        self.values = values
        self.middle = statistics.median(values)
        self.low = min(values)
        self.high = max(values)

    def overlaps(self, other):
        return self.low <= other.high and other.low <= self.high


class Work:
    """The runs of one library that kept its connections busy."""

    def __init__(self, machines):
        """`machines` holds, for each machine, the runs of the library and those of trompa. Two machines can have different
        processors, so a run is compared with trompa on its own machine alone."""
        runs = [run for own, _ in machines for run in own]
        self.cost = Measure([cost_of(run) for run in runs])
        self.rate = Measure([rate_of(run) for run in runs])
        self.core = Measure([core_of(run) for run in runs])
        self.ratio = Measure([cost_of(run) / statistics.median(map(cost_of, trompa)) for own, trompa in machines for run in own])

    def waits_for_server(self):
        return self.core.middle < FULL_CORE


class Answers:
    """The runs of one library at one rate."""

    def __init__(self, runs):
        self.p50 = Measure([run["p50_ns"] / 1000 for run in runs])
        self.p99 = Measure([run["p99_ns"] / 1000 for run in runs])
        self.core = Measure([run["cpu_seconds"] * 1e9 / run["wall_ns"] for run in runs])
        self.shares = shares_of([run["bins"] for run in runs])
        self.p999 = Measure([run["p999_ns"] / 1000 for run in runs]) if min(run["answered"] for run in runs) >= 1000 * ANSWERS_BEYOND_MIN else None


def shares_of(histograms):
    """The share of all answers that each bin has."""
    counts = [sum(bins) for bins in zip(*histograms)]
    return [count / sum(counts) for count in counts]


def cost_of(run):
    return run["cpu_us"] / run["statements"]


def rate_of(run):
    return run["statements"] / run["wall_ns"] * 1e9


def core_of(run):
    """The share of its core that the program used."""
    return run["cpu_us"] * 1000 / run["wall_ns"]


class Results:
    def __init__(self, paths):
        self.machines = [read(path) for path in paths]
        self.first = self.machines[0]
        if any(machine["versions"][TROMPA] != self.first["versions"][TROMPA] for machine in self.machines):
            raise SystemExit("the files have more than one version of trompa")

    def work(self, panel):
        """Each library with its runs, the least CPU time first."""
        kept = [machine["throughput"][panel] for machine in self.machines]
        works = {name: Work([(runs[name], runs[TROMPA]) for runs in kept]) for name in kept[0]}
        return dict(sorted(works.items(), key=lambda item: item[1].ratio.middle))

    def runs_at(self, panel, name, rate):
        return [run for machine in self.machines for run in machine["latency"][panel][name].get(rate, [])]

    def rates(self, panel):
        """The rates that every library ran at on every machine."""
        return [rate for rate in self.first["latency"][panel][TROMPA] if all(rate in machine["latency"][panel][TROMPA] for machine in self.machines)]

    def common_rate(self, panel):
        """The highest rate that every library held in every run, or None."""
        names = self.first["latency"][panel]
        held = [rate for rate in self.rates(panel) if all(holds(run) for name in names for run in self.runs_at(panel, name, rate))]
        return max(held, key=int, default=None)

    def answers(self, panel, rate):
        """Each library with its answers at a rate, the least p99 first. None when a run did not answer all."""
        found = {}
        for name in self.first["latency"][panel]:
            runs = self.runs_at(panel, name, rate)
            found[name] = Answers(runs) if all("p99_ns" in run for run in runs) else None
        return dict(sorted(found.items(), key=lambda item: item[1].p99.middle if item[1] else float("inf")))

    def processors(self):
        names = [machine["processor"] for machine in self.machines]
        return ", ".join(f"{names.count(name)} × {name}" if len(names) > 1 else name for name in dict.fromkeys(names))


def read(path):
    with open(path) as file:
        return json.load(file)
