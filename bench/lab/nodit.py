"""The client leaves the thread's data-independent timing as it is."""
p = "io/client.zig"
s = open(p).read()
old = "    _ = stdx.platform.set_data_independent_timing(features, true);\n"
assert s.count(old) == 1
open(p, "w").write(s.replace(old, ""))
