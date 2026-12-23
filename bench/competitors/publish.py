#!/usr/bin/env python3
"""Draws the charts of a run of bench.yml against the release before, and publishes them (docs/performance.md).

    python3 bench/competitors/publish.py [--release <tag>] [--readme] <run> <directory>

The directory has the `results-<machine>.json` of the run, and gets the charts. The release before is the one with the
highest version under `--release`, or under what will be the next one.

`--release` attaches the results and the charts to that release, and writes them into its notes. `--readme` puts the
charts into the branch `charts`, which has one commit, and from which the README shows them. `--release` does both. The
workflow runs this with the token of its run. It needs `gh` and the tags of the repository.
"""

import argparse
import glob
import os
import re
import shutil
import subprocess
import sys
import tempfile

import chart

REPOSITORY = "c4milo/trompa"
BRANCH = "charts"
AUTHOR = ("github-actions[bot]", "41898282+github-actions[bot]@users.noreply.github.com")
CHARTS = {"cpu.svg": "CPU time, compared with trompa", "throughput.svg": "Statements a second on one core", "latency.svg": "Time of a statement at a fixed rate"}
RESULTS = "results-*.json"
TABLES = "results.md"
CHANGES = "## Changes since"
SECTION = "## Performance"
TAG = re.compile(r"v(\d+)\.(\d+)\.(\d+)")


def version_of(tag):
    """The numbers of a release's tag, or None for a tag of another kind."""
    found = TAG.fullmatch(tag)
    return tuple(map(int, found.groups())) if found else None


def tag_before(tag, tags):
    """The release before `tag`, or the last one when `tag` is None. None when there is no release."""
    known = [name for name in tags if version_of(name) and (tag is None or version_of(name) < version_of(tag))]
    return max(known, key=version_of, default=None)


def section_of(tables, run, commit):
    """What the notes of a release say: the charts, and each number of trompa that has one before it."""
    lines = [SECTION, "", f"[This run](https://github.com/{REPOSITORY}/actions/runs/{run}) measured trompa and seven other libraries on three machines. "
             f"[results.md](https://github.com/{REPOSITORY}/blob/{commit}/{TABLES}) has each number.", ""]
    lines += [f'<img width="410" alt="{title}" src="https://raw.githubusercontent.com/{REPOSITORY}/{commit}/{name}">' for name, title in CHARTS.items()]
    start = tables.find(CHANGES)
    if start >= 0:
        end = tables.find("\n## ", start + 1)
        lines += ["", "#" + tables[start:end].rstrip()]
    return "\n".join(lines) + "\n"


def with_section(notes, section):
    """The notes with the section at their end, or in the place of the one that they have."""
    start = notes.find(SECTION + "\n")
    if start < 0:
        return notes.rstrip() + "\n\n" + section
    end = notes.find("\n## ", start + 1)
    return notes[:start] + section + (notes[end:] if end >= 0 else "")


def run(*command, **options):
    return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True, **options).stdout.strip()


def fetch_results(tag, directory):
    """The results of a release: its files. 0.1.0 has none, so its own run has them, for 90 days."""
    os.makedirs(directory)
    done = subprocess.run(["gh", "release", "download", tag, "--repo", REPOSITORY, "--pattern", RESULTS, "--dir", directory], check=False)
    if done.returncode != 0:
        measured = run("gh", "run", "list", "--repo", REPOSITORY, "--workflow", "bench.yml", "--branch", tag, "--status", "success", "--limit", "1", "--json", "databaseId", "--jq", ".[].databaseId")
        if measured:
            subprocess.run(["gh", "run", "download", measured, "--repo", REPOSITORY, "--dir", directory], check=False)
    return sorted(path for path in glob.glob(os.path.join(directory, "**", "results*.json"), recursive=True))


def write_branch(directory, name):
    """Makes the files of the directory the one commit of the branch. `refs/charts/<name>` keeps the commit after the next
    one takes its place, because the notes of a release name it."""
    with tempfile.TemporaryDirectory() as home:
        tree = os.path.join(home, "charts")
        run("git", "worktree", "add", "--detach", tree)
        try:
            git = ["git", "-C", tree, "-c", f"user.name={AUTHOR[0]}", "-c", f"user.email={AUTHOR[1]}"]
            run(*git, "checkout", "--orphan", f"charts-{name}")
            run(*git, "rm", "-rqf", ".")
            files = [*CHARTS, TABLES]
            for file in files:
                shutil.copy(os.path.join(directory, file), tree)
            run(*git, "add", *files)
            run(*git, "commit", "-qm", f"docs: the charts of {name}")
            commit = run(*git, "rev-parse", "HEAD")
        finally:
            run("git", "worktree", "remove", "--force", tree)
    run("git", "push", "-q", "--force", "origin", f"{commit}:refs/heads/{BRANCH}", f"{commit}:refs/charts/{name}")
    return commit


def write_release(tag, run_id, directory, commit):
    files = sorted(glob.glob(os.path.join(directory, RESULTS))) + [os.path.join(directory, name) for name in [*CHARTS, TABLES]]
    run("gh", "release", "upload", tag, *files, "--repo", REPOSITORY, "--clobber")
    with open(os.path.join(directory, TABLES)) as file:
        section = section_of(file.read(), run_id, commit)
    notes = run("gh", "release", "view", tag, "--repo", REPOSITORY, "--json", "body", "--jq", ".body")
    run("gh", "release", "edit", tag, "--repo", REPOSITORY, "--notes-file", "-", input=with_section(notes, section))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("run", help="the number of the run that measured")
    parser.add_argument("directory", help="where the results are, and where the charts go")
    parser.add_argument("--release", help="the tag of the release that was measured")
    parser.add_argument("--readme", action="store_true", help="show the charts in the README")
    options = parser.parse_args()
    if options.release and not version_of(options.release):
        raise SystemExit(f"{options.release} is no tag of a release")

    results = sorted(glob.glob(os.path.join(options.directory, RESULTS)))
    before = tag_before(options.release, run("git", "tag", "--list").split())
    previous = fetch_results(before, os.path.join(options.directory, "previous")) if before else []
    print(f"the release before is {before}, with {len(previous)} files of results", flush=True)
    chart.draw(options.directory, results, previous, f"Run {options.run}.")
    if options.release or options.readme:
        commit = write_branch(options.directory, options.release or f"run-{options.run}")
        print(f"the branch {BRANCH} is at {commit}", flush=True)
        if options.release:
            write_release(options.release, options.run, options.directory, commit)


if __name__ == "__main__":
    sys.exit(main())
