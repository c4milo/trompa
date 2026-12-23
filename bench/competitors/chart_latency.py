"""The chart of the latency: how the times of the answers are spread, at one rate that every library held."""

import math
import statistics

import chart_parts as parts
from compare import P99_NS_MAX, holds
from libraries import TROMPA

# load.zig counts the answers in bins of this many to a decade, from 1 µs.
BINS_PER_DECADE = 20
NS_PER_US = 1000

COLUMNS = 2
COLUMN_WIDTH = 384
COLUMN_GAP = 24
NAMES_WIDTH = 100
CORE_WIDTH = 40
ROW_PITCH = 40
BINS_HEIGHT = 30
PANEL_HEAD = 48
PANEL_FOOT = 34
# The answers of a bin that has one in a thousand are still seen.
BIN_HEIGHT_LEAST = 1.5
DECADES = ["1 µs", "10 µs", "100 µs", "1 ms", "10 ms", "100 ms", "1 s"]


def common_rate(runs):
    """The highest rate that every library held in every run, or None."""
    rates = {int(rate) for rate in next(iter(runs.values()))}
    held = [rate for rate in rates if all(holds(run) for own in runs.values() for run in own[str(rate)])]
    return max(held, default=None)


def draw(results, titles, source):
    lines = ["Left is better. A bar counts answers. The solid line is the median, and the dotted line is the 99th percentile (p99).",
             "The gray band holds the p99 of each run. The triangle is the delay of the load generator itself, at its p99.",
             "The rate is the highest one at which each library has a p99 below 10 ms. The share is of the library's one core.",
             *parts.facts(results, source)]
    top, body = parts.heading_height(lines) + 14, []
    panels = list(results["latency"].items())
    for first in range(0, len(panels), COLUMNS):
        row = panels[first:first + COLUMNS]
        for column, (panel, runs) in enumerate(row):
            body += draw_panel(titles[panel], runs, parts.PAD + column * (COLUMN_WIDTH + COLUMN_GAP), top)
        top += PANEL_HEAD + max(len(runs) for _, runs in row) * ROW_PITCH + PANEL_FOOT
    return parts.document(top, "Time of a statement at a fixed rate with each library", lines, body)


def middle_run(runs):
    """The run whose p99 is the median, so that one chart row is one real run."""
    return sorted(runs, key=lambda run: run["p99_ns"])[len(runs) // 2]


class Scale:
    """Where a time lies, on an axis with one width for each decade."""

    def __init__(self, left, width, shown):
        bins = [index for run in shown for index, count in enumerate(run["bins"]) if count]
        self.first = min(bins) // BINS_PER_DECADE
        self.last = max(max(bins), int(bin_of(P99_NS_MAX)) - 1) // BINS_PER_DECADE + 1
        self.left = left
        self.decade_width = width / (self.last - self.first)

    def x(self, place):
        return self.left + (place / BINS_PER_DECADE - self.first) * self.decade_width


def bin_of(time_ns):
    """The place of a time on the axis, in bins as load.zig has them."""
    return max(0.0, math.log10(time_ns / NS_PER_US) * BINS_PER_DECADE)


def draw_panel(label, runs, left, top):
    drawn = [parts.text("panel", left, top + 14, label)]
    rate = common_rate(runs)
    if rate is None:
        return [*drawn, parts.text("line", left, top + 32, "No rate was held by every library.")]
    drawn.append(parts.text("line", left, top + 32, f"{rate:,} statements a second"))
    shown = {name: middle_run(own[str(rate)]) for name, own in runs.items()}
    scale = Scale(left + NAMES_WIDTH, COLUMN_WIDTH - NAMES_WIDTH - CORE_WIDTH, shown.values())
    first, bottom = top + PANEL_HEAD, top + PANEL_HEAD + len(runs) * ROW_PITCH
    for decade in range(scale.first, scale.last + 1):
        x = scale.x(decade * BINS_PER_DECADE)
        drawn.append(f'<path d="M{x:.1f} {first}V{bottom}" stroke="var(--grid)"/>')
        drawn.append(parts.text("tick", x, bottom + 15, DECADES[decade], "middle"))
    others = sorted((name for name in shown if name != TROMPA), key=lambda name: shown[name]["p99_ns"])
    for row, name in enumerate([TROMPA, *others]):
        drawn += draw_row(name, runs[name][str(rate)], shown[name], scale, first + (row + 1) * ROW_PITCH - 4)
    return drawn


def draw_row(name, runs, shown, scale, base):
    color, most = "--own" if name == TROMPA else "--other", max(shown["bins"])
    drawn = [parts.text("row", scale.left - 8, base - 8, name, "end")]
    low, high = (scale.x(bin_of(limit(run["p99_ns"] for run in runs))) for limit in (min, max))
    drawn.append(f'<rect x="{low:.1f}" y="{base - BINS_HEIGHT}" width="{max(high - low, 1):.1f}" height="{BINS_HEIGHT}" fill="var(--ink2)" opacity=".14"/>')
    width = scale.decade_width / BINS_PER_DECADE
    for index, count in enumerate(shown["bins"]):
        if count:
            height = max(BIN_HEIGHT_LEAST, count / most * (BINS_HEIGHT - 4))
            drawn.append(f'<rect x="{scale.x(index):.1f}" y="{base - height:.1f}" width="{width:.1f}" height="{height:.1f}" fill="var({color})"/>')
    for key, dashes in (("p50_ns", ""), ("p99_ns", ' stroke-dasharray="2 2"')):
        drawn.append(f'<path d="M{scale.x(bin_of(shown[key])):.1f} {base - BINS_HEIGHT}V{base}" stroke="var(--ink)" stroke-width="1.25"{dashes}/>')
    delay = scale.x(max(bin_of(shown["delay_p99_ns"]), scale.first * BINS_PER_DECADE))
    drawn.append(f'<path d="M{delay:.1f} {base - 6}l3.5 6h-7z" fill="var(--ink2)"/>')
    drawn.append(f'<path d="M{scale.left:.1f} {base}H{scale.x(scale.last * BINS_PER_DECADE):.1f}" stroke="var(--grid)"/>')
    drawn.append(parts.text("value", scale.x(scale.last * BINS_PER_DECADE) + CORE_WIDTH, base - 8, f"{core_of(shown):.0%}", "end"))
    return drawn


def core_of(run):
    """The share of its core that the program used in the run, the start of its connections included."""
    return run["cpu_seconds"] * 1e9 / run["wall_ns"]


def table(label, runs):
    """The median of each percentile, at each rate that a library ran."""
    lines = [f"## {label}: latency", "", "| Library | Rate | p50 | p99 | p99.9 | Core |", "| --- | --- | --- | --- | --- | --- |"]
    for name, own in runs.items():
        for rate, rounds in own.items():
            if any("p99_ns" not in run for run in rounds):
                lines.append(f"| {name} | {int(rate):,} | did not answer all | | | |")
                continue
            times = " | ".join(f"{statistics.median(run[key] for run in rounds) / NS_PER_US:,.0f} µs" for key in ("p50_ns", "p99_ns", "p999_ns"))
            lines.append(f"| {name} | {int(rate):,} | {times} | {statistics.median(core_of(run) for run in rounds):.0%} |")
    return lines
