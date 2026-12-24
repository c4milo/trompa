"""trompa of the release before, which runs in turns with the libraries (docs/performance.md).

Two of GitHub's machines with one processor can differ by 15%. So the charts compare two releases only on the same
machines, in the same run. The older one is built from its own source, with its own program.
"""

import json
import os
import re
import shutil

from libraries import OUTPUT, ROOT, Library, output_of, trompa_version

NAME = "trompa-before"
TAG = re.compile(r"v(\d+)\.(\d+)\.(\d+)")

# Prints the number that each work has in that release's own METHOD. Up to 0.4.0, METHOD did not name the works.
METHOD_OF_SOURCE = """
import compare, json
print(json.dumps({work: 1 for work, _ in compare.THROUGHPUT_PANELS.values()} | getattr(compare, "METHOD", {})))
"""


def version_of(tag):
    """The numbers of a release's tag, or None for a tag of another kind."""
    found = TAG.fullmatch(tag)
    return tuple(map(int, found.groups())) if found else None


def newest(tags):
    """The release with the highest version, or None when no tag is one of a release."""
    return max(filter(version_of, tags), key=version_of, default=None)


def tag_before():
    """The newest release that this commit comes after. When the commit is a release itself, that is the one before it."""
    return newest(output_of("git", "tag", "--merged", "HEAD", "--no-contains", "HEAD", cwd=ROOT).split())


def lacks_of(theirs, ours):
    """The works that the older program does not have, or that it does in another way. Each side is a METHOD."""
    return [work for work, number in ours.items() if theirs.get(work) != number]


def library(tag, method):
    """trompa of this release, with its source and its program in a directory of their own."""
    directory = os.path.join(OUTPUT, tag)
    source = os.path.join(directory, "source")
    shutil.rmtree(source, ignore_errors=True)
    os.makedirs(source)
    archive = os.path.join(directory, "source.tar")
    output_of("git", "archive", "--output", archive, tag, cwd=ROOT)
    shutil.unpack_archive(archive, source)
    theirs = json.loads(output_of("python3", "-c", METHOD_OF_SOURCE, cwd=os.path.join(source, "bench", "competitors")))
    return Library(NAME, [(source, f"zig build competitors -Drelease --prefix {directory}")],
                   [os.path.join(directory, "bin", "trompa_client")], lambda: trompa_version(source, tag), lacks_of(theirs, method))
