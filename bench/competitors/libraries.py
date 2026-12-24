"""The libraries of the comparison: how each program is built and run, and which version it has."""

import json
import os
import re
import shutil
import subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
OUTPUT = os.path.join(ROOT, "zig-out", "competitors")
# The programs are built in a copy, because some tools leave files beside the source.
SOURCE = os.path.join(OUTPUT, "source")
TROMPA = "trompa"


class Library:
    """One library. `lacks` holds the kinds of work that it has no call for."""

    def __init__(self, name, build, command, version, lacks=()):
        self.name = name
        self.build = build
        self.command = command
        self.version = version
        self.lacks = lacks


def text_of(*path):
    with open(os.path.join(*path)) as file:
        return file.read()


def found(pattern, *path):
    return re.search(pattern, text_of(HERE, *path)).group(1)


def output_of(*command, cwd=HERE):
    return subprocess.run(command, cwd=cwd, stdout=subprocess.PIPE, text=True, check=True).stdout.strip()


def crate_version(name):
    return found(rf'name = "{name}"\nversion = "([^"]+)"', "tokio_postgres", "Cargo.lock")


def package_version(name):
    return json.loads(text_of(HERE, "node", "package-lock.json"))["packages"][f"node_modules/{name}"]["version"]


def trompa_version(tree=ROOT, revision="HEAD"):
    """The version in the files of `tree`, and the commit that `revision` names."""
    commit = output_of("git", "rev-parse", "--short=8", revision + "^{commit}", cwd=ROOT)
    version = re.search(r'\.version = "([^"]+)"', text_of(tree, "build.zig.zon")).group(1)
    return f"{version}, commit {commit}"


def program(name):
    return os.path.join(OUTPUT, name)


# pg.zig needs a Zig of its own, which the variable names.
PG_ZIG_ZIG = os.environ.get("PG_ZIG_ZIG", "zig")
PYTHON = os.path.join(OUTPUT, "asyncpg", "bin", "python")
NODE = ["node", os.path.join(SOURCE, "node", "client.js")]
LIBPQ = ["cc", "-O2", "-o", program("libpq_client"), "libpq/client.c", "-I", "$(pg_config --includedir)", "-L", "$(pg_config --libdir)", "-lpq"]

LIBRARIES = [
    Library(TROMPA, [(ROOT, "zig build competitors -Drelease --prefix zig-out/competitors")],
            [os.path.join(OUTPUT, "bin", "trompa_client")], trompa_version),
    Library("libpq", [(SOURCE, " ".join(LIBPQ))],
            [program("libpq_client")], lambda: output_of("pg_config", "--version").removeprefix("PostgreSQL ")),
    Library("tokio-postgres", [(SOURCE, f"cargo install --quiet --locked --path tokio_postgres --root {OUTPUT}")],
            [os.path.join(OUTPUT, "bin", "tokio_postgres_client")], lambda: f"{crate_version('tokio-postgres')} on tokio {crate_version('tokio')}"),
    Library("pg.zig", [(os.path.join(SOURCE, "pg_zig"), f"{PG_ZIG_ZIG} build --prefix {OUTPUT}")],
            [os.path.join(OUTPUT, "bin", "pg_zig_client")], lambda: "commit " + found(r"pg\.zig#([0-9a-f]{8})", "pg_zig", "build.zig.zon"), lacks=["batch", "copy"]),
    Library("pgx", [(os.path.join(SOURCE, "pgx"), f"go build -o {program('pgx_client')} .")],
            [program("pgx_client")], lambda: found(r"pgx/v5 v(\S+)", "pgx", "go.mod") + " on " + output_of("go", "env", "GOVERSION")),
    Library("Postgres.js", [(os.path.join(SOURCE, "node"), "npm ci --ignore-scripts --no-audit --no-fund")],
            [*NODE, "postgres"], lambda: package_version("postgres") + " on Node " + output_of("node", "--version")),
    Library("node-postgres", [],
            [*NODE, "pg"], lambda: package_version("pg") + " on Node " + output_of("node", "--version")),
    Library("asyncpg", [(SOURCE, f"python3 -m venv {OUTPUT}/asyncpg && {PYTHON} -m pip install --quiet --requirement asyncpg/requirements.txt")],
            [PYTHON, os.path.join(SOURCE, "asyncpg", "client.py")],
            lambda: found(r"asyncpg==(\S+)", "asyncpg", "requirements.txt") + " on " + output_of("python3", "--version"), lacks=["batch"]),
]


# Other ways to run a library. Only `--only` names them, and no chart shows them.
VARIANTS = [
    # rotor takes io_uring where the kernel has it. This shows what that choice is worth.
    Library("trompa-epoll", [], ["env", "ROTOR_BACKEND=epoll", os.path.join(OUTPUT, "bin", "trompa_client")], trompa_version),
]


def build(libraries):
    shutil.rmtree(SOURCE, ignore_errors=True)
    shutil.copytree(HERE, SOURCE)
    for library in libraries:
        for directory, command in library.build:
            print(f"build {library.name}: {command}", flush=True)
            subprocess.run(command, shell=True, cwd=directory, check=True)
