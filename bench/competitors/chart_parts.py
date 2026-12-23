"""The parts that each chart is made of: the colors, the heading, the rows and the shapes.

A chart is as wide as the screen of a phone. The README puts two of them side by side when the page has space.
"""

from html import escape

from libraries import LIBRARIES, TROMPA

WIDTH = 410
PAD = 14
TITLE_BASE = 28
LINE_FIRST = 48
LINE_PITCH = 16

NAMES_WIDTH = 92
# The two columns of numbers at the right of a panel.
VALUES_WIDTH = 118
SECOND_WIDTH = 50
PANEL_HEAD = 26
PANEL_GAP = 40
ROW_PITCH = 22
PLOT_LEFT = PAD + NAMES_WIDTH + 8
PLOT_WIDTH = WIDTH - PAD - VALUES_WIDTH - PLOT_LEFT
DOT_RADIUS = 4.5

# The colors have the contrast that a reader needs on each background, in light and in dark.
STYLE = """<style>
svg { --surface:#fcfcfb; --ink:#0b0b0b; --ink2:#52514e; --muted:#73726c; --grid:#e4e3df; --other:#a3a29c; --own:#2a78d6; --better:#1a7f37; --worse:#cf222e; }
@media (prefers-color-scheme: dark) {
  svg { --surface:#1a1a19; --ink:#f0efec; --ink2:#c3c2b7; --muted:#9a998f; --grid:#33332f; --other:#7d7c75; --own:#3987e5; --better:#3fb950; --worse:#f85149; }
}
text { font-family: -apple-system, "Segoe UI", Helvetica, Arial, sans-serif; fill: var(--ink); }
.title { font-size: 16px; font-weight: 600; }
.line, .row { font-size: 12px; fill: var(--ink2); }
.own { font-size: 12px; font-weight: 600; fill: var(--own); }
.panel { font-size: 13.5px; font-weight: 600; }
.value { font-size: 11.5px; font-variant-numeric: tabular-nums; }
.tick, .lack { font-size: 11px; fill: var(--muted); }
.better { fill: var(--better); font-weight: 600; }
.worse { fill: var(--worse); font-weight: 600; }
</style>"""


def text(kind, x, y, words, anchor="start"):
    return f'<text class="{kind}" x="{x:.1f}" y="{y:.1f}" text-anchor="{anchor}">{escape(words)}</text>'


def line_down(x, top, bottom, color="--grid"):
    return f'<path d="M{x:.1f} {top:.1f}V{bottom:.1f}" stroke="var({color})"/>'


def color_of(name):
    return "--own" if name == TROMPA else "--other"


def dot(x, y, color, is_full=True):
    """A full dot, or a ring."""
    inside, edge = (f"var({color})", "var(--surface)") if is_full else ("var(--surface)", f"var({color})")
    return f'<circle cx="{x:.1f}" cy="{y:.1f}" r="{DOT_RADIUS}" fill="{inside}" stroke="{edge}" stroke-width="1.75"/>'


def span(low, high, y, color):
    """A thin line from one value to another."""
    return f'<path d="M{low:.1f} {y:.1f}H{high:.1f}" stroke="var({color})" stroke-width="2.5" stroke-linecap="round" opacity=".6"/>'


def before(x, y, pitch=ROW_PITCH):
    """A short line across the row of trompa: where the release before is."""
    return f'<path d="M{x:.1f} {y - pitch / 2 + 1:.1f}V{y + pitch / 2 - 1:.1f}" stroke="var(--ink)" stroke-width="1.75" stroke-dasharray="3 2"/>'


def kind_of(change):
    """The class of a number that changed, or that did not."""
    if change is None or not change.is_sure:
        return "value"
    return "value better" if change.is_better else "value worse"


def lines_of(changes, found):
    """What the heading says of the release before. `found` has the change of each number of trompa, or None."""
    if changes.previous is None or not any(found):
        return []
    return [f"The dashed line is trompa {changes.tag}. An arrow marks a change of 5%",
            "or more on every machine: green is better, and red is worse."]


def bar(y, width, height, color, is_pale):
    """A bar whose far end is round."""
    radius = min(3, width / 2)
    return (f'<path d="M{PLOT_LEFT} {y:.1f}h{width - radius:.1f}a{radius:.1f} {radius:.1f} 0 0 1 {radius:.1f} {radius:.1f}v{height - 2 * radius:.1f}'
            f'a{radius:.1f} {radius:.1f} 0 0 1 {-radius:.1f} {radius:.1f}h{radius - width:.1f}z" fill="var({color})"{" opacity=\".4\"" if is_pale else ""}/>')


def panel_height(pitch):
    """Each panel has a row for each library, so the panels of two charts with one pitch lie side by side."""
    return PANEL_HEAD + len(LIBRARIES) * pitch + PANEL_GAP


def draw_names(label, names, top, pitch=ROW_PITCH):
    """The heading of a panel and the names of its rows. The libraries that cannot do the work come last."""
    drawn = [text("panel", PAD, top + 12, label)]
    for row, name in enumerate(names):
        drawn.append(text("own" if name == TROMPA else "row", PLOT_LEFT - 8, row_middle(top, row, pitch) + 4, name, "end"))
    missing = [library.name for library in LIBRARIES if library.name not in names]
    for row, name in enumerate(missing, len(names)):
        drawn.append(text("lack", PLOT_LEFT - 8, row_middle(top, row, pitch) + 4, name, "end"))
        drawn.append(text("lack", WIDTH - PAD, row_middle(top, row, pitch) + 4, "no call for this", "end"))
    return drawn


def draw_values(top, heads, rows, pitch=ROW_PITCH):
    """The numbers of each row, under a word for each column."""
    ends = (WIDTH - PAD - SECOND_WIDTH, WIDTH - PAD)
    drawn = [text("tick", x, top + 12, head, "end") for x, head in zip(ends, heads)]
    for row, values in enumerate(rows):
        # A value is its words alone, or its class and its words.
        drawn += [text(kind, x, row_middle(top, row, pitch) + 4, words, "end") for x, (kind, words) in zip(ends, (value if isinstance(value, tuple) else ("value", value) for value in values))]
    return drawn


def row_middle(top, row, pitch=ROW_PITCH):
    return top + PANEL_HEAD + row * pitch + pitch / 2


def rows_end(top, pitch=ROW_PITCH):
    return top + PANEL_HEAD + len(LIBRARIES) * pitch


def heading_height(lines):
    return LINE_FIRST + len(lines) * LINE_PITCH


def document(title, lines, panels, pitch=ROW_PITCH):
    """`panels` holds a function for each panel, which draws it from a height on."""
    first = heading_height(lines) + 14
    height = first + len(panels) * panel_height(pitch) - PANEL_GAP // 2
    drawn = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {height}" width="{WIDTH}" height="{height}" role="img" aria-labelledby="title">',
             f'<title id="title">{escape(title)}</title>', STYLE, f'<rect width="{WIDTH}" height="{height}" rx="8" fill="var(--surface)"/>',
             text("title", PAD, TITLE_BASE, title)]
    drawn += [text("line", PAD, LINE_FIRST + index * LINE_PITCH, line) for index, line in enumerate(lines)]
    for index, draw in enumerate(panels):
        drawn += draw(first + index * panel_height(pitch))
    return "\n".join([*drawn, "</svg>"]) + "\n"
