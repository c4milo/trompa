"""first.py <rotor> <build.zig.zon>: rotor asks the kernel to wait before it reads, and the build takes that rotor"""
import os, re, sys

rotor, manifest = sys.argv[1:3]
submit = os.path.join(rotor, "src", "uring", "uring_submit.zig")
text = open(submit).read()
before = "        sqe.addr = slot.buffer;\n        sqe.len = slot.len;\n    }\n    if (slot.flags.multishot) {"
assert text.count(before) == 1
open(submit, "w").write(text.replace(before, before.replace("    }\n", "        sqe.ioprio = linux.IORING_RECVSEND_POLL_FIRST;\n    }\n", 1)))
text = open(manifest).read()
path = os.path.relpath(rotor, os.path.dirname(os.path.abspath(manifest)))
text, count = re.subn(r"\.rotor = \.\{.*?\n        \},", f'.rotor = .{{ .path = "{path}", .lazy = true }},', text, flags=re.S)
assert count == 1
open(manifest, "w").write(text)
