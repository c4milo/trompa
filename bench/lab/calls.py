"""calls.py <PostgreSQL's bin directory> <name>=<command>...: the system calls of one statement, 16 connections, counted by strace"""
import json, os, re, subprocess, sys, tempfile
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "competitors"))
from server import Server
programs, *names = sys.argv[1:]
with tempfile.TemporaryDirectory(prefix="bench") as directory:
    server = Server(programs, directory)
    try:
        server.create("1-3")
        for name in names:
            name, command = name.split("=", 1)
            found = []
            for seconds in (1, 3):
                counts = os.path.join(directory, "counts")
                done = subprocess.run(["taskset", "-c", "0", "strace", "-f", "-c", "-o", counts, command, "closed", "one", "16", str(seconds)], env=server.environment(False), stdout=subprocess.PIPE, text=True, check=True)
                statements = json.loads([line for line in done.stdout.splitlines() if line.startswith("{")][0])["statements"]
                found.append((statements, {line.split()[-1]: int(line.split()[3]) for line in open(counts) if re.match(r"\s*\d", line) and "total" not in line}))
            (first, before), (last, after) = found
            print("  client calls", name, {call: round((count - before.get(call, 0)) / (last - first), 2) for call, count in after.items() if (count - before.get(call, 0)) / (last - first) > 0.01}, flush=True)
    finally:
        server.stop()
