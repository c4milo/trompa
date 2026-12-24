"""both.py <PostgreSQL's bin directory> <rounds> <panel,...> <name>=<command>...: CPU time of each library, and the latency of one query"""
import json, os, statistics, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "competitors"))
import compare, libraries
programs, rounds, panels, *names = sys.argv[1:]
libraries.VARIANTS[:] = [libraries.Library(name.split("=", 1)[0], [], name.split("=", 1)[1].split(","), lambda: "1") for name in names]
only = [word for library in libraries.VARIANTS for word in ("--only", library.name)]
compare.RATES = [5000, 10000]
compare.print_table = lambda results: None
sys.argv = ["compare.py", programs, "both.json", *[word for panel in panels.split(",") for word in ("--panel", panel)], "--rounds", rounds, "--seconds", "2", "--latency-rounds", rounds, *only]
compare.main()
found = json.load(open("both.json"))
def spread(ours, base):
    differences = [a - b for a, b in zip(ours, base)]
    return f"{statistics.mean(differences):+6.2f} ±{statistics.stdev(differences) / len(differences) ** 0.5:.2f}"
for panel, runs in found["throughput"].items():
    used = {name: [run["cpu_us"] / run["statements"] for run in each] for name, each in runs.items()}
    own = {name: [run["cpu_us"] / run["statements"] * run["user_share"] for run in each] for name, each in runs.items()}
    for name in used:
        print(f"  client {panel:5} {name:8} cpu {statistics.median(used[name]):6.2f} (against the first {spread(used[name], next(iter(used.values())))})  user {statistics.median(own[name]):6.2f}")
for panel, runs in found["latency"].items():
    for rate in next(iter(runs.values())):
        p50 = {name: [run["p50_ns"] / 1000 for run in rates[rate]] for name, rates in runs.items() if rate in rates}
        cpu = {name: [run["cpu_seconds"] * 1e6 / run["answered"] for run in rates[rate]] for name, rates in runs.items() if rate in rates}
        for name in p50:
            print(f"  client {panel:5} {name:8} rate {rate:>6}  p50 {statistics.median(p50[name]):6.1f} (against the first {spread(p50[name], next(iter(p50.values())))})  cpu {statistics.median(cpu[name]):5.1f}")
