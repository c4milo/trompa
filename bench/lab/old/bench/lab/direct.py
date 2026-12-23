"""direct.py: the driver sends with a call of its own, and gives the loop only what the socket did not take"""
import pathlib

path = pathlib.Path("io/driver.zig")
text = path.read_text()
old = "        .send => |bytes| submit(self, .send(user_data, socket.descriptor.?, bytes)),\n"
new = """        .send => |bytes| {
            const linux = std.os.linux;
            const sent = linux.sendto(socket.descriptor.?, bytes.ptr, bytes.len, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0);
            if (linux.errno(sent) == .SUCCESS) return complete(self, id, .{ .sent = sent }, now);
            submit(self, .send(user_data, socket.descriptor.?, bytes));
        },
"""
assert text.count(old) == 1
path.write_text(text.replace(old, new))
