"""The chart of the latency: a histogram of all answers of each library, at one rate that every library held."""

import math

import chart_parts as parts
from libraries import TROMPA
from measures import BINS_PER_DECADE

TICKS_US = {10: "10 µs", 100: "100 µs", 1000: "1 ms", 10_000: "10 ms", 100_000: "100 ms"}

# A row holds its histogram, and the marks lie on its lower edge.
ROW_PITCH = 34
SHAPE_HEIGHT = 25
SHAPE_BOTTOM = 11
# The height is on a scale of logarithms, from this share of the answers to all of them. On a scale of shares, the slowest
# answer in a hundred is too low to see, and it is the one that a caller waits for.
SHARE_DECADES = 5
SHARE_LEAST = 10**-SHARE_DECADES


class Scale:
    """Where a time lies, on an axis with one width for each decade."""

    def __init__(self, panels, before):
        """`before` has the times of the release before."""
        shown = [index for found in panels for answers in found.values() for index, share in enumerate(answers.shares) if share > SHARE_LEAST]
        self.low = min([start_of(min(shown)), *before])
        self.high = max([start_of(max(shown) + 1), *before])

    def x(self, time_us):
        return parts.PLOT_LEFT + math.log(time_us / self.low) / math.log(self.high / self.low) * parts.PLOT_WIDTH


def start_of(index):
    """The time at which a bin begins, in microseconds."""
    return 10 ** (index / BINS_PER_DECADE)


def height_of(share):
    return SHAPE_HEIGHT * (1 + math.log10(share) / SHARE_DECADES) if share > SHARE_LEAST else 0


class Moved:
    """How the two percentiles of trompa changed since the release before."""

    def __init__(self, changes, panel, rate, own):
        self.p50 = changes.percentile(panel, rate, "p50_ns")
        self.p99 = changes.percentile(panel, rate, "p99_ns")
        # The chart shows all machines, and only some of them can compare. So the change is applied to what it shows.
        self.before = [middle / change.ratio for middle, change in ((own.p50.middle, self.p50), (own.p99.middle, self.p99)) if change]


def draw(results, titles, facts, changes):
    panels = {panel: (rate, results.answers(panel, rate)) for panel in results.first["latency"] if (rate := results.common_rate(panel))}
    moved = {panel: Moved(changes, panel, rate, answers[TROMPA]) for panel, (rate, answers) in panels.items()}
    scale = Scale([answers for _, answers in panels.values()], [time for own in moved.values() for time in own.before])
    lines = ["Left is better. Each shape is a histogram of all answers. A fifth of",
             "the height less is ten times fewer answers, so the few slow ones",
             "show too. The dot is the median. The ring is the 99th percentile:",
             "1 answer in 100 takes longer. The thin line spans the rings of all",
             "runs. The rate is the highest one that every library held.",
             *parts.lines_of(changes, [own.p50 or own.p99 for own in moved.values()]), *facts]
    return parts.document("Time of a statement at a fixed rate", lines,
                          [lambda top, panel=panel, rate=rate, answers=answers: draw_panel(f"{titles[panel]}, {int(rate):,} a second", answers, scale, moved[panel], top)
                           for panel, (rate, answers) in panels.items()], ROW_PITCH)


def draw_panel(label, answers, scale, moved, top):
    first, bottom = top + parts.PANEL_HEAD, parts.rows_end(top, ROW_PITCH)
    drawn = parts.draw_names(label, answers, top, ROW_PITCH)
    for time_us, words in TICKS_US.items():
        if scale.low <= time_us <= scale.high:
            drawn.append(parts.line_down(scale.x(time_us), first, bottom))
            drawn.append(parts.text("tick", scale.x(time_us), bottom + 13, words, "middle"))
    for row, (name, own) in enumerate(answers.items()):
        y, color = parts.row_middle(top, row, ROW_PITCH) + SHAPE_BOTTOM, parts.color_of(name)
        drawn.append(draw_shape(own.shares, scale, y, color))
        drawn.append(parts.span(scale.x(own.p99.low), scale.x(own.p99.high), y, color))
        drawn.append(parts.dot(scale.x(own.p99.middle), y, color, is_full=False))
        drawn.append(parts.dot(scale.x(own.p50.middle), y, color))
        if name == TROMPA:
            drawn += [parts.before(scale.x(time), y - SHAPE_BOTTOM, ROW_PITCH) for time in moved.before]
    values = [(value_of(own.p50, moved.p50 if name == TROMPA else None), value_of(own.p99, moved.p99 if name == TROMPA else None)) for name, own in answers.items()]
    return drawn + parts.draw_values(top, ("median", "99th, µs"), values, ROW_PITCH)


def draw_shape(shares, scale, bottom, color):
    """The histogram, as one shape on the line `bottom`."""
    ends = [min(max(start_of(index), scale.low), scale.high) for index in range(len(shares) + 1)]
    tops = "".join(f"V{bottom - height_of(share):.1f}H{scale.x(end):.1f}" for share, end in zip(shares, ends[1:]) if end > scale.low)
    return f'<path d="M{scale.x(scale.low):.1f} {bottom:.1f}{tops}V{bottom:.1f}Z" fill="var({color})" opacity=".45"/>'


def value_of(measure, change):
    arrow = change.arrow() + " " if change and change.is_sure else ""
    return parts.kind_of(change), f"{arrow}{measure.middle:,.0f}"


def table(label, results, panel):
    """The median of each percentile, at each rate that a library ran."""
    lines = [f"## {label}: latency", "", "| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |", "| --- | --- | --- | --- | --- | --- | --- |"]
    for rate in results.rates(panel):
        for name, own in results.answers(panel, rate).items():
            if own is None:
                lines.append(f"| {name} | {int(rate):,} | did not answer all | | | | |")
                continue
            last = f"{own.p999.middle:,.0f} µs" if own.p999 else "too few answers"
            lines.append(f"| {name} | {int(rate):,} | {own.p50.middle:,.0f} µs | {own.p99.middle:,.0f} µs | {own.p99.low:,.0f} to {own.p99.high:,.0f} µs | {last} | {own.core.middle:.0%} |")
    return lines
