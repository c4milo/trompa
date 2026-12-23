"""The parts that each chart is made of: the colors, the heading and the shapes."""

from html import escape

from libraries import TROMPA

WIDTH = 840
PAD = 24
TITLE_BASE = 34
LINE_FIRST = 56
LINE_PITCH = 18

# The colors have the contrast that a reader needs on each background, in light and in dark.
STYLE = """<style>
svg { --surface:#fcfcfb; --ink:#0b0b0b; --ink2:#52514e; --muted:#73726c; --grid:#e4e3df; --other:#a3a29c; --own:#2a78d6; }
@media (prefers-color-scheme: dark) {
  svg { --surface:#1a1a19; --ink:#f0efec; --ink2:#c3c2b7; --muted:#9a998f; --grid:#33332f; --other:#6b6a64; --own:#3987e5; }
}
text { font-family: -apple-system, "Segoe UI", Helvetica, Arial, sans-serif; fill: var(--ink); }
.title { font-size: 16px; font-weight: 600; }
.line, .row { font-size: 12.5px; fill: var(--ink2); }
.panel { font-size: 14px; font-weight: 600; }
.value { font-size: 11px; font-weight: 600; }
.tick { font-size: 11px; fill: var(--muted); }
</style>"""


def text(kind, x, y, words, anchor="start"):
    return f'<text class="{kind}" x="{x:.1f}" y="{y:.1f}" text-anchor="{anchor}">{escape(words)}</text>'


def bar(x, y, width, height, color):
    """A bar whose far end is round."""
    radius = min(4, width / 2)
    return (f'<path d="M{x:.1f} {y}h{width - radius:.1f}a{radius:.1f} {radius:.1f} 0 0 1 {radius:.1f} {radius:.1f}v{height - 2 * radius:.1f}'
            f'a{radius:.1f} {radius:.1f} 0 0 1 {-radius:.1f} {radius:.1f}h{radius - width:.1f}z" fill="var({color})"/>')


def facts(results, source):
    """What a reader needs to judge a number: the versions, the machine and the run."""
    machine = f"{results['processor']}, Linux {results['kernel']}, PostgreSQL {results['server'].split()[0]} on the same machine."
    return [f"trompa {results['versions'][TROMPA]} on {results['backend']}. {source}".strip(), machine]


def heading_height(lines):
    return LINE_FIRST + len(lines) * LINE_PITCH


def document(height, title, lines, body):
    head = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {height}" width="{WIDTH}" height="{height}" role="img" aria-labelledby="title">',
            f'<title id="title">{escape(title)}</title>', STYLE, f'<rect width="{WIDTH}" height="{height}" rx="8" fill="var(--surface)"/>',
            text("title", PAD, TITLE_BASE, title)]
    head += [text("line", PAD, LINE_FIRST + index * LINE_PITCH, line) for index, line in enumerate(lines)]
    return "\n".join([*head, *body, "</svg>"]) + "\n"
