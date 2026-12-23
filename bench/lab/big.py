"""big.py <tree>: shared buffers that hold a long answer"""
import sys
p = sys.argv[1] + "/io/limits.zig"
s = open(p).read()
old = "shared_buffer_bytes_max: u32 = 2048"
assert s.count(old) == 1
open(p, "w").write(s.replace(old, "shared_buffer_bytes_max: u32 = 16384"))
