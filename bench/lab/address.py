"""address.py <PostgreSQL's bin directory> <rounds> <name>=<command>...: CPU time and latency of one query, for each address of the server"""
import json, os, statistics, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "competitors"))
import compare, libraries
programs, rounds, *names = sys.argv[1:]
libraries.VARIANTS[:] = [libraries.Library(name.split("=", 1)[0], [], name.split("=", 1)[1].split(","), lambda: "1") for name in names]
only = [word for library in libraries.VARIANTS for word in ("--only", library.name)]
compare.RATES = [5000, 10000]
compare.print_table = lambda results: None
sys.argv = ["compare.py", programs, "address.json", "--panel", "one", "--rounds", rounds, "--seconds", "2", "--latency-rounds", rounds, *only]
compare.main()
found = json.load(open("address.json"))
for name, runs in found["throughput"]["one"].items():
    cpu = [run["cpu_us"] / run["statements"] for run in runs]
    print(f"  closed {name:14} cpu {statistics.median(cpu):6.2f} ({min(cpu):.2f} to {max(cpu):.2f})")
for name, rates in found["latency"]["one"].items():
    for rate, runs in rates.items():
        p50, p99, cpu = ([run[key] for run in runs] for key in ("p50_ns", "p99_ns", "cpu_seconds"))
        cpu = [seconds * 1e6 / run["answered"] for seconds, run in zip(cpu, runs)]
        print(f"  client {name:14} rate {rate:>6}  p50 {statistics.median(p50) / 1000:6.1f} ({min(p50) / 1000:.1f} to {max(p50) / 1000:.1f})  p99 {statistics.median(p99) / 1000:6.1f}  cpu {statistics.median(cpu):5.1f}")
