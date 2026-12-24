"""copies.py <PostgreSQL's bin directory> <program>: does the place of a program's file in memory, or the run before, change what it costs?"""
import os, random, shutil, statistics as s, sys, tempfile, time, types
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "competitors"))
import compare, libraries
from server import Server
programs, program = sys.argv[1:]
COPIES, ROUNDS = 8, 6
os.makedirs("out/copies", exist_ok=True)
def library(name, path): return libraries.Library(name, [], [os.path.abspath(path)], lambda: "1")
copies = []
for n in range(COPIES):
    path = f"out/copies/client{n}"
    shutil.copy(program, path)
    copies.append(library(f"copy{n}", path))
def cost(run): return run["cpu_us"] / run["statements"]
with tempfile.TemporaryDirectory(prefix="lab") as directory:
    server = Server(programs, directory)
    options = types.SimpleNamespace(seconds=2, rounds=ROUNDS, latency_rounds=1, panel=None)
    comparison = compare.Comparison(server, options, copies)
    server.create(compare.SERVER_CORES["throughput"])
    for work in ("many", "one"):
        costs = {copy.name: [] for copy in copies}
        order = random.Random(1)
        for _ in range(ROUNDS):
            for copy in order.sample(copies, COPIES): costs[copy.name].append(cost(comparison.run_closed(copy, work, False)))
        middles = [s.mean(v) for v in costs.values()]
        within = s.mean(s.stdev(v) for v in costs.values())
        print(f"{work}: one program, 8 files. Mean of each file: {' '.join(f'{m:.2f}' for m in middles)}; spread {s.stdev(middles):.3f}, expected from the noise alone {within / ROUNDS ** 0.5:.3f} (one run {within:.3f})", flush=True)
        # The same file again and again, after 3 idle seconds.
        after = [[] for _ in range(4)]
        for _ in range(5):
            time.sleep(3)
            for position in after: position.append(cost(comparison.run_closed(copies[0], work, False)))
        print(f"{work}: one file, by its place after a pause: {' '.join(f'{s.mean(p):.2f}' for p in after)}", flush=True)
    server.stop()
