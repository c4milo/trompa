"""near.py <tree>: puts the functions that each query runs into one section"""
import re, sys
FUNCTIONS = {
    "src/pool/pool_state.zig": ["free", "turn"],
    "src/pool/pool_log.zig": ["on_request_ended"],
    "src/pool/pool_submit.zig": ["add"],
    "src/pool/request_slot.zig": ["remove"],
    "src/pool/pool_work.zig": ["advance", "give_last", "give_end", "stash_event", "read_events"],
    "src/pool/connections.zig": ["stash", "note"],
    "src/pool/connection_slot.zig": ["complete"],
    "src/connection/request.zig": ["check"],
    "src/connection/connection_end.zig": ["pop"],
    "src/connection/connection_receive.zig": ["end_request", "next"],
    "src/connection/output.zig": ["give", "keep", "writer"],
    "src/connection/connection_send.zig": ["write", "plan"],
    "src/connection/write_cursor.zig": ["write_bind", "write"],
    "src/connection/progress.zig": ["is_valid", "is_running_valid", "receive", "on_complete"],
    "src/connection/rows.zig": ["next", "finish"],
    "src/connection/connection.zig": ["submit"],
    "io/client.zig": ["drive", "apply"],
    "src/value/field.zig": ["write_parameter"],
    "io/shared_buffers.zig": ["give_back"],
    "io/driver.zig": ["complete", "give"],
}
for path, names in FUNCTIONS.items():
    path = sys.argv[1] + "/" + path
    text = open(path).read()
    for name in names:
        found = list(re.finditer(r"^ *(pub )?fn " + name + r"\(", text, re.M))
        if not found: print("no", path, name); continue
        for one in reversed(found):
            depth, at = 1, one.end()
            while depth: depth += {"(": 1, ")": -1}.get(text[at], 0); at += 1
            text = text[:at] + ' linksection(".text.hot")' + text[at:]
    open(path, "w").write(text)
