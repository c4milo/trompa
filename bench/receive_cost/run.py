"""run.py <program> <rounds> <seconds> <work us> <request> <response> <server us> <variant>...: medians, the variants in turns"""
import statistics, subprocess, sys
program, rounds, *shape = sys.argv[1:8]
variants = sys.argv[8:]
found = {variant: [] for variant in variants}
for _ in range(int(rounds)):
    for variant in variants:
        done = subprocess.run([program, variant, *shape], capture_output=True, text=True)
        if done.returncode: print(variant, done.returncode, done.stderr.strip()); continue
        found[variant].append([float(word) for word in done.stdout.split()])
print("work %s us, %s bytes out, %s bytes in, server %s us" % tuple(shape[1:]))
for variant, runs in found.items():
    if not runs: continue
    m = [statistics.median(run[i] for run in runs) for i in range(6)]
    kernel = sorted(run[2] for run in runs)
    print(f"  {variant:28} cpu {m[0]:6.2f}  kernel {m[2]:6.2f} ({kernel[0]:.2f} to {kernel[-1]:.2f})  rate {m[3]:9,.0f}  core {m[4]:4.0%}  waits {m[5]:.2f}", flush=True)
