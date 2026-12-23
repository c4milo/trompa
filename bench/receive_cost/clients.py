"""clients.py <directory of initdb> <rounds> <seconds> <work>... -- <name>=<command>...: real clients in turns, and what a statement costs"""
import json, os, statistics, subprocess, sys, tempfile
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "competitors"))
from server import Server

split = sys.argv.index("--")
programs, rounds, seconds, *works = sys.argv[1:split]
clients = dict(word.split("=", 1) for word in sys.argv[split + 1 :])


def measure(command, work, environment):
    process = subprocess.Popen(["taskset", "-c", "0", *command.split(), "closed", work, "16", seconds], env=environment, stdout=subprocess.PIPE, text=True)
    output = process.stdout.read()
    _, status, used = os.wait4(process.pid, 0)
    if status:
        raise SystemExit(f"{command} failed: {status}")
    done = json.loads(output)
    cost, share = done["cpu_us"] / done["statements"], used.ru_utime / (used.ru_utime + used.ru_stime)
    rate = done["statements"] / done["wall_ns"] * 1e9
    total = rate * (used.ru_utime + used.ru_stime) / (cost * rate / 1e6)
    return cost, cost * share, cost * (1 - share), rate, cost * rate / 1e6, used.ru_nvcsw / total


with tempfile.TemporaryDirectory(prefix="bench") as directory:
    server = Server(programs, directory)
    try:
        server.create("1-3")
        environment = server.environment(False)
        for work in works:
            found = {name: [] for name in clients}
            for _ in range(int(rounds)):
                for name, command in clients.items():
                    found[name].append(measure(command, work, environment))
                    if work == "copy":
                        server.empty_copied()
            print(f"work {work}")
            for name, runs in found.items():
                cost, user, kernel, rate, core, sleeps = (statistics.median(run[index] for run in runs) for index in range(6))
                least, most = min(run[0] for run in runs), max(run[0] for run in runs)
                print(f"  client {name:14} cpu {cost:6.2f} ({least:.2f} to {most:.2f})  user {user:5.2f}  kernel {kernel:6.2f}  rate {rate:8,.0f}  core {core:4.0%}  sleeps {sleeps:.2f}", flush=True)
    finally:
        server.stop()
