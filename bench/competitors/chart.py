#!/usr/bin/env python3
"""Draws the results of compare.py as the charts that the README shows (docs/performance.md).

    python3 bench/competitors/chart.py [--source <text>] <directory> <file of results>...

The directory gets `cpu.svg`, `throughput.svg`, `latency.svg` and `results.md`, which has the same numbers in tables.
Each file holds the runs of one machine. `--source` says where the numbers come from, such as a run in CI.
"""

import argparse
import math
import os

import chart_latency
import chart_parts as parts
from libraries import TROMPA
from measures import Results

PANELS = {
    "one": "One row",
    "batch": "Batch of 16, for each statement",
    "many": "100 rows",
    "copy": "Load of 1,000 rows with COPY",
    "one_tls": "One row, over TLS",
}
BAR_HEIGHT = 14
# The places of a number that its spread supports.
RATE_DIGITS = 3


def microseconds(value):
    digits = 0 if value >= 100 else 1 if value >= 10 else 2
    return f"{value:,.{digits}f}"


def times(ratio):
    return f"{ratio:.1f}×" if ratio >= 1.95 else f"{ratio:.2f}×"


def compared(name, work, trompa):
    """How the CPU time of a library compares with that of trompa."""
    if name == TROMPA:
        return ""
    return "level" if work.ratio.overlaps(trompa.ratio) else times(work.ratio.middle)


def rate(value):
    digits = RATE_DIGITS - 1 - math.floor(math.log10(value))
    return f"{round(value, min(digits, 0)):,.0f}"


class RatioScale:
    """Where a ratio lies, on an axis that doubles at each tick."""

    def __init__(self, panels):
        ratios = [work.ratio for works in panels.values() for work in works.values()]
        self.first = math.floor(math.log2(min(ratio.low for ratio in ratios)))
        self.last = math.ceil(math.log2(max(ratio.high for ratio in ratios)))

    def ticks(self):
        return [2.0**power for power in range(self.first, self.last + 1)]

    def x(self, ratio):
        return parts.PLOT_LEFT + (math.log2(ratio) - self.first) / (self.last - self.first) * parts.PLOT_WIDTH


def draw_cpu(panels, facts):
    lines = ["Left is better. Each dot compares a library with trompa, which is",
             "the line at 1×. At 2×, it needs twice the CPU time. A thin line spans",
             "all runs. “Level” says that the runs of both overlap.", *facts]
    scale = RatioScale(panels)
    return parts.document("CPU time, compared with trompa", lines,
                          [lambda top, panel=panel, works=works: draw_ratios(PANELS[panel], works, scale, top) for panel, works in panels.items()])


def draw_ratios(label, works, scale, top):
    first, bottom = top + parts.PANEL_HEAD, parts.rows_end(top)
    drawn = parts.draw_names(label, works, top)
    for tick in scale.ticks():
        drawn.append(parts.line_down(scale.x(tick), first, bottom, "--ink2" if tick == 1 else "--grid"))
        drawn.append(parts.text("tick", scale.x(tick), bottom + 13, f"{tick:g}×", "middle"))
    for row, (name, work) in enumerate(works.items()):
        y, color = parts.row_middle(top, row), parts.color_of(name)
        drawn.append(parts.span(scale.x(work.ratio.low), scale.x(work.ratio.high), y, color))
        drawn.append(parts.dot(scale.x(work.ratio.middle), y, color))
    return drawn + parts.draw_values(top, ("µs", "ratio"), [(microseconds(work.cost.middle), compared(name, work, works[TROMPA])) for name, work in works.items()])


def draw_throughput(panels, facts):
    lines = ["Right is better. A pale bar with ≥ is a library that did not use all",
             "of its core, because the server was slower. It can do more than",
             "that, so pale bars do not say which library is faster.", *facts]
    return parts.document("Statements a second on one core", lines,
                          [lambda top, panel=panel, works=works: draw_rates(PANELS[panel], works, top) for panel, works in panels.items()])


def draw_rates(label, works, top):
    high = max(work.rate.middle for work in works.values())
    drawn = [*parts.draw_names(label, works, top), parts.line_down(parts.PLOT_LEFT, top + parts.PANEL_HEAD, parts.rows_end(top))]
    for row, (name, work) in enumerate(works.items()):
        y, width = parts.row_middle(top, row), work.rate.middle / high * parts.PLOT_WIDTH
        drawn.append(parts.bar(y - BAR_HEIGHT / 2, width, BAR_HEIGHT, parts.color_of(name), work.waits_for_server()))
        words = ("≥ " if work.waits_for_server() else "") + rate(work.rate.middle)
        drawn.append(parts.text("value", parts.PLOT_LEFT + width + 6, y + 4, words))
    return drawn


def facts_of(results, source):
    """What a reader needs to judge a number: the versions, the machines and the run."""
    first = results.first
    return [f"trompa {first['versions'][TROMPA]} on {first['backend']}. {source}".strip(),
            f"{results.processors()}. PostgreSQL {first['server'].split()[0]}."]


def write_tables(results, panels, source):
    """The numbers of the charts, for a reader who wants them exactly."""
    first = results.first
    lines = ["# trompa and other PostgreSQL libraries", "", *(f"- {fact}" for fact in facts_of(results, source)),
             f"- Linux {first['kernel']}, with the server on the same machine. {first['connections']} connections.",
             "- Each number is the median of all runs. The range has the lowest and the highest run.",
             "", "| Library | Version |", "| --- | --- |"]
    lines += [f"| {name} | {version} |" for name, version in first["versions"].items()]
    for panel, works in panels.items():
        lines += ["", f"## {PANELS[panel]}", "", "| Library | CPU time | Range | Compared with trompa | Range | A second | Core |", "| --- | --- | --- | --- | --- | --- | --- |"]
        for name, work in works.items():
            lines.append(f"| {name} | {microseconds(work.cost.middle)} µs | {microseconds(work.cost.low)} to {microseconds(work.cost.high)} | {times(work.ratio.middle)} "
                         f"| {work.ratio.low:.2f} to {work.ratio.high:.2f} | {'≥ ' if work.waits_for_server() else ''}{rate(work.rate.middle)} | {work.core.middle:.0%} |")
    for panel in first["latency"]:
        lines += ["", *chart_latency.table(PANELS[panel], results, panel)]
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("directory", help="where the charts go")
    parser.add_argument("results", nargs="+", help="the files that compare.py wrote, one for each machine")
    parser.add_argument("--source", default="", help="where the numbers come from")
    options = parser.parse_args()
    results = Results(options.results)
    panels = {panel: results.work(panel) for panel in results.first["throughput"]}
    facts = facts_of(results, options.source)
    documents = {
        "cpu.svg": draw_cpu(panels, facts),
        "throughput.svg": draw_throughput(panels, facts),
        "latency.svg": chart_latency.draw(results, PANELS, facts),
        "results.md": write_tables(results, panels, options.source),
    }
    os.makedirs(options.directory, exist_ok=True)
    for name, document in documents.items():
        with open(os.path.join(options.directory, name), "w") as file:
            file.write(document)


if __name__ == "__main__":
    main()
