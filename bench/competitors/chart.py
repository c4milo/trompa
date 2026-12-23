#!/usr/bin/env python3
"""Draws the results of compare.py as the charts that the README shows (docs/performance.md).

    python3 bench/competitors/chart.py [--source <text>] [--previous <file>]... <directory> <file of results>...

The directory gets `cpu.svg`, `throughput.svg`, `latency.svg` and `results.md`, which has the same numbers in tables.
Each file holds the runs of one machine. `--source` says where the numbers come from, such as a run in CI. `--previous`
names a file of results of the release before, and the charts then show where trompa changed.
"""

import argparse
import math
import os

import chart_latency
import chart_parts as parts
from changes import Changes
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

    def __init__(self, panels, before):
        """`before` has the ratios of the release before."""
        ratios = [work.ratio for works in panels.values() for work in works.values()]
        self.first = math.floor(math.log2(min([ratio.low for ratio in ratios] + before)))
        self.last = math.ceil(math.log2(max([ratio.high for ratio in ratios] + before)))

    def ticks(self):
        return [2.0**power for power in range(self.first, self.last + 1)]

    def x(self, ratio):
        return parts.PLOT_LEFT + (math.log2(ratio) - self.first) / (self.last - self.first) * parts.PLOT_WIDTH


def draw_cpu(panels, facts, changes):
    moved = {panel: changes.cost(panel) for panel in panels}
    lines = ["Left is better. Each dot compares a library with trompa, which is",
             "the line at 1×. At 2×, it needs twice the CPU time. A thin line spans",
             "all runs. “Level” says that the runs of both overlap.", *parts.lines_of(changes, moved.values()), *facts]
    scale = RatioScale(panels, [1 / change.ratio for change in moved.values() if change])
    return parts.document("CPU time, compared with trompa", lines,
                          [lambda top, panel=panel, works=works: draw_ratios(PANELS[panel], works, scale, moved[panel], top) for panel, works in panels.items()])


def draw_ratios(label, works, scale, change, top):
    first, bottom = top + parts.PANEL_HEAD, parts.rows_end(top)
    drawn = parts.draw_names(label, works, top)
    for tick in scale.ticks():
        drawn.append(parts.line_down(scale.x(tick), first, bottom, "--ink2" if tick == 1 else "--grid"))
        drawn.append(parts.text("tick", scale.x(tick), bottom + 13, f"{tick:g}×", "middle"))
    for row, (name, work) in enumerate(works.items()):
        y, color = parts.row_middle(top, row), parts.color_of(name)
        drawn.append(parts.span(scale.x(work.ratio.low), scale.x(work.ratio.high), y, color))
        drawn.append(parts.dot(scale.x(work.ratio.middle), y, color))
        if name == TROMPA and change:
            drawn.append(parts.before(scale.x(1 / change.ratio), y))
    values = [(microseconds(work.cost.middle), moved_by(change) if name == TROMPA else compared(name, work, works[TROMPA])) for name, work in works.items()]
    return drawn + parts.draw_values(top, ("µs", "ratio"), values)


def moved_by(change):
    """How far trompa moved since the release before, when that is sure."""
    return (parts.kind_of(change), f"{change.arrow()} {change.share()}") if change and change.is_sure else ""


def draw_throughput(panels, facts, changes):
    moved = {panel: changes.rate(panel) for panel in panels}
    lines = ["Right is better. A pale bar with ≥ is a library that did not use all",
             "of its core, because the server was slower. It can do more than",
             "that, so pale bars do not say which library is faster.", *parts.lines_of(changes, moved.values()), *facts]
    return parts.document("Statements a second on one core", lines,
                          [lambda top, panel=panel, works=works: draw_rates(PANELS[panel], works, moved[panel], top) for panel, works in panels.items()])


def draw_rates(label, works, change, top):
    before = works[TROMPA].rate.middle / change.ratio if change else 0
    high = max(before, *(work.rate.middle for work in works.values()))
    drawn = [*parts.draw_names(label, works, top), parts.line_down(parts.PLOT_LEFT, top + parts.PANEL_HEAD, parts.rows_end(top))]
    for row, (name, work) in enumerate(works.items()):
        y, width = parts.row_middle(top, row), work.rate.middle / high * parts.PLOT_WIDTH
        drawn.append(parts.bar(y - BAR_HEIGHT / 2, width, BAR_HEIGHT, parts.color_of(name), work.waits_for_server()))
        words = ("≥ " if work.waits_for_server() else "") + rate(work.rate.middle)
        after = parts.PLOT_LEFT + width + 6
        if name == TROMPA and change:
            line = parts.PLOT_LEFT + before / high * parts.PLOT_WIDTH
            drawn.append(parts.before(line, y))
            # The words stand behind the line too.
            after = max(after, line + 6)
            words += f"  {change.arrow()} {change.share()}" if change.is_sure else ""
        drawn.append(parts.text(parts.kind_of(change) if name == TROMPA else "value", after, y + 4, words))
    return drawn


def facts_of(results, source):
    """What a reader needs to judge a number: the versions, the machines and the run."""
    first = results.first
    return [f"trompa {first['versions'][TROMPA]} on {first['backend']}. {source}".strip(),
            f"{results.processors()}. PostgreSQL {first['server'].split()[0]}."]


def write_changes(changes, panels, latency):
    """Each number of trompa, now and in the release before."""
    if changes.previous is None:
        return []
    found = [(f"CPU time: {PANELS[panel]}", microseconds, "µs", changes.cost(panel)) for panel in panels]
    found += [(f"Statements a second: {PANELS[panel]}", rate, "", changes.rate(panel)) for panel in panels]
    found += [(f"{name}: {PANELS[panel]}, {int(at):,} a second", lambda value: microseconds(value / 1000), "µs", changes.percentile(panel, at, field))
              for panel, at in latency.items() for name, field in (("Median", "p50_ns"), ("99th percentile", "p99_ns"))]
    lines = ["", f"## Changes since trompa {changes.tag}", ""]
    if not any(change for *_, change in found):
        return [*lines, f"trompa {changes.tag} was measured in another way or on another processor, so nothing compares."]
    lines += ["A change is in bold when every machine moved by 5% or more. A part that is not here was measured in another way, or", "waited for the server.", "",
              f"| trompa | {changes.tag} | Now | Change |", "| --- | --- | --- | --- |"]
    for label, words, unit, change in found:
        if change:
            moved = "none" if change.share() == "0%" else f"{change.share()} {'more' if change.ratio > 1 else 'less'}"
            lines.append(f"| {label} | {words(change.before)} {unit} | {words(change.now)} {unit} | {f'**{moved}**' if change.is_sure else moved} |".replace("  |", " |"))
    return lines


def write_tables(results, panels, source, changes):
    """The numbers of the charts, for a reader who wants them exactly."""
    first = results.first
    lines = ["# trompa and other PostgreSQL libraries", "", *(f"- {fact}" for fact in facts_of(results, source)),
             f"- Linux {first['kernel']}, with the server on the same machine. {first['connections']} connections.",
             "- Each number is the median of all runs. The range has the lowest and the highest run.",
             "", "| Library | Version |", "| --- | --- |"]
    lines += [f"| {name} | {version} |" for name, version in first["versions"].items()]
    lines += write_changes(changes, panels, {panel: at for panel in first["latency"] if (at := results.common_rate(panel))})
    for panel, works in panels.items():
        lines += ["", f"## {PANELS[panel]}", "", "| Library | CPU time | Range | Compared with trompa | Range | A second | Core |", "| --- | --- | --- | --- | --- | --- | --- |"]
        for name, work in works.items():
            lines.append(f"| {name} | {microseconds(work.cost.middle)} µs | {microseconds(work.cost.low)} to {microseconds(work.cost.high)} | {times(work.ratio.middle)} "
                         f"| {work.ratio.low:.2f} to {work.ratio.high:.2f} | {'≥ ' if work.waits_for_server() else ''}{rate(work.rate.middle)} | {work.core.middle:.0%} |")
    for panel in first["latency"]:
        lines += ["", *chart_latency.table(PANELS[panel], results, panel)]
    return "\n".join(lines) + "\n"


def draw(directory, paths, previous, source):
    """`paths` and `previous` name files of results: those of this version, and those of the release before."""
    results = Results(paths)
    changes = Changes(results, Results(previous) if previous else None)
    panels = {panel: results.work(panel) for panel in results.first["throughput"]}
    facts = facts_of(results, source)
    documents = {
        "cpu.svg": draw_cpu(panels, facts, changes),
        "throughput.svg": draw_throughput(panels, facts, changes),
        "latency.svg": chart_latency.draw(results, PANELS, facts, changes),
        "results.md": write_tables(results, panels, source, changes),
    }
    os.makedirs(directory, exist_ok=True)
    for name, document in documents.items():
        with open(os.path.join(directory, name), "w") as file:
            file.write(document)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("directory", help="where the charts go")
    parser.add_argument("results", nargs="+", help="the files that compare.py wrote, one for each machine")
    parser.add_argument("--source", default="", help="where the numbers come from")
    parser.add_argument("--previous", action="append", default=[], help="a file of results of the release before")
    options = parser.parse_args()
    draw(options.directory, options.results, options.previous, options.source)


if __name__ == "__main__":
    main()
