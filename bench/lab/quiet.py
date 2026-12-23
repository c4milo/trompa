"""quiet.py <rotor>: a wait counts the sends of its own batch, so their ends do not end it"""
import pathlib
import sys

root = pathlib.Path(sys.argv[1]) / "src" / "uring"


def change(name: str, old: str, new: str) -> None:
    path = root / name
    text = path.read_text()
    assert text.count(old) == 1, (name, old, text.count(old))
    path.write_text(text.replace(old, new))


change("uring_ring.zig", ".until_completion => min_complete = 1,", ".until_completion => min_complete = 1 + quiet_count,")
change("uring_ring.zig", "        const rc = linux.syscall6(\n            .io_uring_enter,", "        quiet_count = 0;\n        const rc = linux.syscall6(\n            .io_uring_enter,")
change("uring_ring.zig", "pub const Ring = struct", "pub threadlocal var quiet_count: u32 = 0;\n\npub const Ring = struct")
change("uring_submit.zig", "            sqe.rw_flags = linux.MSG.NOSIGNAL;\n        },\n        .shutdown", "            sqe.rw_flags = linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT;\n            ring_module.quiet_count += 1;\n        },\n        .shutdown")
