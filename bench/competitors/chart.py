#!/usr/bin/env python3
"""Draws the results of compare.py as the charts that the README shows (docs/performance.md).

    python3 bench/competitors/chart.py <file of results> <directory> [--source <text>]

The directory gets `cpu.svg`, `throughput.svg`, `latency.svg` and `results.md`, which has the same numbers in tables.
`--source` says where the numbers come from, such as the number of a run in CI.
"""

import argparse
import json
import math
import os
import statistics

import chart_latency
import chart_parts as parts
from libraries import TROMPA

PANELS = {
    "one": "A statement with one row",
    "batch": "A batch of 16 statements, for each statement",
    "many": "A statement with 100 rows",
    "copy": "A load of 1,000 rows with COPY",
    "one_tls": "A statement with one row, over TLS",
}
# Below this share of its core, a library waits for the server, so its rate is no limit of its own.
FULL_CORE = 0.9

COLUMNS = 2
COLUMN_WIDTH = 384
COLUMN_GAP = 24
NAMES_WIDTH = 100
WORDS_WIDTH = 124
BAR_HEIGHT = 18
BAR_PITCH = 27
PANEL_HEAD = 28
PANEL_FOOT = 34
TICKS_MAX = 3


def cost_of(run):
    return run["cpu_us"] / run["statements"]


def rate_of(run):
    return run["statements"] / run["wall_ns"] * 1e9


def core_of(run):
    return run["cpu_us"] * 1000 / run["wall_ns"]


def median_of(runs, value):
    return statistics.median(value(run) for run in runs)


def spread_of(runs, value):
    """How far the runs lie apart, as a share of their median."""
    values = [value(run) for run in runs]
    return (max(values) - min(values)) / statistics.median(values)


def microseconds(value):
    digits = 0 if value >= 1000 else 1 if value >= 10 else 2
    return f"{value:,.{digits}f} µs"


def rate(value):
    return f"{value:,.0f}"


class Bars:
    """What one chart of bars shows: the value of a run, its words, and which way is better."""

    def __init__(self, title, note, value, words, is_lower_better):
        self.title = title
        self.note = note
        self.value = value
        self.words = words
        self.is_lower_better = is_lower_better

    def ratio(self, own, other):
        """How many times better trompa is, so a number below 1 says that the other library is better."""
        return other / own if self.is_lower_better else own / other

    def is_bound(self, runs):
        return not self.is_lower_better and median_of(runs, core_of) < FULL_CORE

    def label(self, name, runs, own):
        value = median_of(runs, self.value)
        words = ("≥ " if self.is_bound(runs) else "") + self.words(value)
        return words if name == TROMPA else f"{words}, trompa {self.ratio(own, value):.2f}×"


CPU = Bars("CPU time of a statement in each library", "Less is better. It is the time of the library's process, in user space and in the kernel.",
           cost_of, microseconds, True)
THROUGHPUT = Bars("Statements a second on one core with each library", "More is better. ≥ marks a library that waited for the server, so it can do more.",
                  rate_of, rate, False)


def tick_step(high):
    """The smallest of 1, 2 and 5 times a power of ten that needs TICKS_MAX ticks or fewer."""
    power = 10 ** math.floor(math.log10(high / TICKS_MAX))
    return next(factor * power for factor in (1, 2, 5, 10) if high / (factor * power) <= TICKS_MAX)


def draw_bars(results, bars, source):
    panels = [(PANELS[panel], runs) for panel, runs in results["throughput"].items()]
    lines = [bars.note, "The number behind each other library says how many times better trompa is. Below 1, the other library is better.",
             *parts.facts(results, source),
             f"{results['connections']} connections. The median of {rounds_of(results)} runs of {results['seconds']} s, in turns."]
    body, top = [], parts.heading_height(lines) + 14
    for first in range(0, len(panels), COLUMNS):
        row = panels[first:first + COLUMNS]
        for column, (label, runs) in enumerate(row):
            body += draw_panel(bars, label, runs, parts.PAD + column * (COLUMN_WIDTH + COLUMN_GAP), top)
        top += PANEL_HEAD + max(len(runs) for _, runs in row) * BAR_PITCH + PANEL_FOOT
    return parts.document(top, bars.title, lines, body)


def rounds_of(results):
    return len(next(iter(next(iter(results["throughput"].values())).values())))


def draw_panel(bars, label, runs, left, top):
    values = {name: median_of(own_runs, bars.value) for name, own_runs in runs.items()}
    others = sorted((name for name in values if name != TROMPA), key=values.get, reverse=not bars.is_lower_better)
    bars_left, first = left + NAMES_WIDTH, top + PANEL_HEAD
    high = max(values.values())
    scale = (COLUMN_WIDTH - NAMES_WIDTH - WORDS_WIDTH) / high
    bottom = first + len(values) * BAR_PITCH
    drawn = [parts.text("panel", left, top + 14, label)]
    step = tick_step(high)
    for index in range(math.floor(high / step) + 1):
        x = bars_left + index * step * scale
        drawn.append(f'<path d="M{x:.1f} {first - 4}V{bottom - 4}" stroke="var(--grid)"/>')
        drawn.append(parts.text("tick", x, bottom + 10, f"{index * step:,.10g}", "middle"))
    for row, name in enumerate([TROMPA, *others]):
        y, width = first + row * BAR_PITCH, values[name] * scale
        drawn.append(parts.text("row", bars_left - 8, y + 13, name, "end"))
        drawn.append(parts.bar(bars_left, y, width, BAR_HEIGHT, "--own" if name == TROMPA else "--other"))
        drawn.append(parts.text("value", bars_left + width + 6, y + 13, bars.label(name, runs[name], values[TROMPA])))
    return drawn


def write_tables(results, source):
    """The numbers of the charts, for a reader who wants them exactly."""
    lines = ["# trompa and other PostgreSQL libraries", "", *(f"- {fact}" for fact in parts.facts(results, source)), "", "| Library | Version |", "| --- | --- |"]
    lines += [f"| {name} | {version} |" for name, version in results["versions"].items()]
    for panel, runs in results["throughput"].items():
        lines += ["", f"## {PANELS[panel]}", "", "| Library | CPU time of a statement | Spread | Statements a second | Spread | Core |", "| --- | --- | --- | --- | --- | --- |"]
        for name in sorted(runs, key=lambda name: median_of(runs[name], cost_of)):
            own = runs[name]
            lines.append(f"| {name} | {microseconds(median_of(own, cost_of))} | {spread_of(own, cost_of):.0%} | {rate(median_of(own, rate_of))} | {spread_of(own, rate_of):.0%} | {median_of(own, core_of):.0%} |")
    for panel, runs in results["latency"].items():
        lines += ["", *chart_latency.table(PANELS[panel], runs)]
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("results", help="the file that compare.py wrote")
    parser.add_argument("directory", help="where the charts go")
    parser.add_argument("--source", default="", help="where the numbers come from")
    options = parser.parse_args()
    with open(options.results) as file:
        results = json.load(file)
    os.makedirs(options.directory, exist_ok=True)
    documents = {
        "cpu.svg": draw_bars(results, CPU, options.source),
        "throughput.svg": draw_bars(results, THROUGHPUT, options.source),
        "latency.svg": chart_latency.draw(results, PANELS, options.source),
        "results.md": write_tables(results, options.source),
    }
    for name, document in documents.items():
        with open(os.path.join(options.directory, name), "w") as file:
            file.write(document)


if __name__ == "__main__":
    main()
