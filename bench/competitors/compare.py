#!/usr/bin/env python3
"""Compares trompa with other PostgreSQL libraries, against a real server (docs/performance.md).

    python3 bench/competitors/compare.py --build <directory of initdb and pg_ctl> <file of results>

It builds one program for each library, starts a server, and runs the programs one at a time in turns. Each program
has one core of its own. chart.py draws the results. Run it on Linux, as a user that is not root, on a machine with
four cores that does nothing else. `--quick` measures for less time, to see that everything works.
"""

import argparse
import json
import os
import platform
import resource
import socket
import statistics
import subprocess
import tempfile

import libraries as libraries_module
from libraries import LIBRARIES, OUTPUT, TROMPA, VARIANTS
from server import Server

CONNECTIONS = 16
CLIENT_CORE = "0"
LOAD_CORE = "1"
# The load generator needs a core in the second part, so the server has one less.
SERVER_CORES = {"throughput": "1-3", "latency": "2-3"}

# The work of each panel, and whether it is over TLS.
THROUGHPUT_PANELS = {"one": ("one", False), "batch": ("batch", False), "many": ("many", False), "copy": ("copy", False), "one_tls": ("one", True)}
LATENCY_PANELS = {"one": ("one", False), "many": ("many", False), "one_tls": ("one", True)}

# It goes up when a part is measured in another way. The chart of a release then marks no change of that part.
METHOD = {"throughput": 1, "latency": 2}

# The rows of one load of the work `copy`.
COPY_ROWS = 1000

# Statements a second. A library goes on to the next rate when it held the one before.
RATES = [1_000, 2_000, 5_000, 10_000, 15_000, 20_000, 30_000, 40_000, 50_000]
P99_NS_MAX = 10_000_000
RUN_SECONDS_MAX = 60
CLOCK_TICKS = os.sysconf("SC_CLK_TCK")


class Comparison:
    def __init__(self, server, options):
        self.server = server
        self.options = options
        self.libraries = chosen(options.only)
        # What moves the bytes of trompa's program: io_uring or epoll.
        self.backend = None

    def panels(self, known):
        return {name: panel for name, panel in known.items() if not self.options.panel or name in self.options.panel}

    def able(self, work):
        return [library for library in self.libraries if work not in library.lacks]

    def measure_throughput(self):
        """Each round runs each library once, so that a slow minute of the machine meets all of them."""
        results = {panel: {library.name: [] for library in self.able(work)} for panel, (work, _) in self.panels(THROUGHPUT_PANELS).items()}
        for number in range(self.options.rounds):
            for panel, (work, is_secure) in self.panels(THROUGHPUT_PANELS).items():
                for library in self.able(work):
                    results[panel][library.name].append(self.run_closed(library, work, is_secure))
            print(f"throughput: round {number + 1} of {self.options.rounds}", flush=True)
        return results

    def run_closed(self, library, work, is_secure):
        if work == "copy":
            self.server.empty_copied()
        command = ["taskset", "-c", CLIENT_CORE, *library.command, "closed", work, str(CONNECTIONS), str(self.options.seconds)]
        before = resource.getrusage(resource.RUSAGE_CHILDREN)
        try:
            done = subprocess.run(command, env=self.server.environment(is_secure), stdout=subprocess.PIPE, text=True, timeout=RUN_SECONDS_MAX, check=True)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            raise SystemExit(f"{library.name} failed at {work}, TLS {is_secure}: {error}\nThe end of the server's log:\n{self.server.log_end()}") from error
        after = resource.getrusage(resource.RUSAGE_CHILDREN)
        self.server.wait_until_idle()
        result = json.loads(done.stdout)
        # The rest is the kernel's work for the program. The program's start is in the share, and it is short.
        used = [getattr(after, name) - getattr(before, name) for name in ("ru_utime", "ru_stime")]
        result["user_share"] = used[0] / sum(used)
        if result["statements"] == 0:
            raise SystemExit(f"{library.name} ran nothing at {work}")
        if work == "copy":
            self.server.check_copied(COPY_ROWS, COPY_ROWS * result["statements"])
        self.backend = result.get("backend", self.backend)
        return result

    def measure_latency(self):
        return {panel: self.climb(panel, work, is_secure) for panel, (work, is_secure) in self.panels(LATENCY_PANELS).items()}

    def climb(self, panel, work, is_secure):
        """Raises the rate until one library does not hold it. The chart shows the highest rate that all held."""
        results = {library.name: {} for library in self.able(work)}
        for rate in RATES:
            rounds = [[self.run_at_rate(library, work, is_secure, rate) for library in self.able(work)] for _ in range(self.options.latency_rounds)]
            for index, library in enumerate(self.able(work)):
                results[library.name][rate] = [runs[index] for runs in rounds]
            failed = [name for name, runs in results.items() if not all(holds(run) for run in runs[rate])]
            print(f"latency, {panel}: {rate} a second" + (f", which {', '.join(failed)} did not hold" if failed else ""), flush=True)
            if failed:
                break
        return results

    def run_at_rate(self, library, work, is_secure, rate):
        ours, theirs = socket.socketpair()
        for end in (ours, theirs):
            end.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 1 << 20)
        program = subprocess.Popen(["taskset", "-c", CLIENT_CORE, *library.command, "serve", work, str(CONNECTIONS), str(theirs.fileno())],
                                   env=self.server.environment(is_secure), pass_fds=[theirs.fileno()])
        theirs.close()
        load = [os.path.join(OUTPUT, "bin", "load"), str(ours.fileno()), str(rate), str(self.options.seconds)]
        generator = subprocess.Popen(["taskset", "-c", LOAD_CORE, *load], pass_fds=[ours.fileno()], stdout=subprocess.PIPE, text=True)
        output, _ = generator.communicate(timeout=RUN_SECONDS_MAX)
        busy_seconds = cpu_seconds(program.pid)
        # The end of the socket ends the program.
        ours.close()
        try:
            program.wait(timeout=RUN_SECONDS_MAX)
        except subprocess.TimeoutExpired:
            program.kill()
        self.server.wait_until_idle()
        if generator.returncode != 0:
            raise SystemExit(f"{library.name} failed at {work}, {rate} a second")
        return json.loads(output) | {"cpu_seconds": busy_seconds}


def chosen(names):
    """The libraries of these names, or all of them."""
    if not names:
        return LIBRARIES
    known = {library.name: library for library in [*LIBRARIES, *VARIANTS]}
    unknown = [name for name in names if name not in known]
    if unknown:
        raise SystemExit(f"no library has the name {', '.join(unknown)}")
    return [known[name] for name in names]


def holds(run):
    """Whether each answer came, and the 99th percentile is under the bound."""
    return run["answered"] == run["planned"] and run["p99_ns"] < P99_NS_MAX


def cpu_seconds(process):
    """What the process has used from its start, in user space and in the kernel."""
    with open(f"/proc/{process}/stat") as file:
        fields = file.read().rsplit(")", 1)[1].split()
    return (int(fields[11]) + int(fields[12])) / CLOCK_TICKS


def processor():
    """The name that the kernel has for the processor, or that lscpu knows."""
    listed = subprocess.run(["lscpu"], stdout=subprocess.PIPE, text=True, check=True).stdout
    names = [line.split(":", 1)[1].strip() for line in listed.splitlines() if line.startswith("Model name")]
    return names[0] if names else platform.machine()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("programs", help="the directory of initdb and pg_ctl")
    parser.add_argument("output", help="the file of results")
    parser.add_argument("--build", action="store_true", help="build the programs first")
    parser.add_argument("--rounds", type=int, default=5, help="the runs of each library for the throughput")
    parser.add_argument("--latency-rounds", type=int, default=3, help="the runs of each library at each rate")
    parser.add_argument("--seconds", type=int, default=3, help="the time of each run")
    parser.add_argument("--quick", action="store_true", help="one round of one second")
    parser.add_argument("--only", action="append", help="a library to run; repeat it for more. trompa-epoll is trompa without io_uring")
    parser.add_argument("--panel", action="append", help="a panel to measure: one, batch, many, copy or one_tls")
    parser.add_argument("--no-latency", action="store_true", help="measure the throughput alone")
    options = parser.parse_args()
    if options.quick:
        options.rounds = options.latency_rounds = options.seconds = 1

    print(f"{processor()}, Linux {platform.release()}", flush=True)
    if options.build:
        # The load generator is built with trompa.
        named = chosen(options.only)
        libraries_module.build([library for library in LIBRARIES if library.name == TROMPA or library in named])
    with tempfile.TemporaryDirectory(prefix="bench") as directory:
        server = Server(options.programs, directory)
        comparison = Comparison(server, options)
        try:
            server.create(SERVER_CORES["throughput"])
            results = {
                "processor": processor(),
                "kernel": platform.release(),
                "server": server.query("SHOW server_version").strip(),
                "versions": {library.name: library.version() for library in comparison.libraries},
                "method": METHOD,
                "connections": CONNECTIONS,
                "seconds": options.seconds,
                "throughput": comparison.measure_throughput(),
            }
            results["backend"] = comparison.backend
            print_table(results)
            if not options.no_latency:
                server.stop()
                server.start(SERVER_CORES["latency"])
                results["latency"] = comparison.measure_latency()
        finally:
            server.stop()
    with open(options.output, "w") as file:
        json.dump(results, file, indent=1)


def print_table(results):
    for panel, runs in results["throughput"].items():
        for name, parts in runs.items():
            rate = statistics.median(part["statements"] / part["wall_ns"] * 1e9 for part in parts)
            cost = statistics.median(part["cpu_us"] / part["statements"] for part in parts)
            share = statistics.median(part["cpu_us"] * 1000 / part["wall_ns"] for part in parts)
            own = statistics.median(part["user_share"] for part in parts)
            print(f"{panel:8} {name:15} {rate:10,.0f} a second {cost:8.2f} µs of CPU each, {own:.0%} of it in user space, core {share:.0%}")


if __name__ == "__main__":
    main()
