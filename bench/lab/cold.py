"""The addresses of the connects lie apart from what each statement reads."""
p = "io/driver.zig"
s = open(p).read()


def change(old, new):
    global s
    assert s.count(old) == 1, old
    s = s.replace(old, new)


change("""    /// The loop reads it until the connect ends.
    address: union { ip: rotor.Address, unix: rotor.UnixAddress } = undefined,
""", "")
change("""/// The socket of one connection.
const Socket""", """const ConnectAddress = union { ip: rotor.Address, unix: rotor.UnixAddress };

/// The socket of one connection.
const Socket""")
change("""            seen_loop_ns: u64 = 0,
        };
""", """            seen_loop_ns: u64 = 0,
            /// The loop reads each one until its connect ends.
            addresses: [Pool.sockets_max]ConnectAddress = undefined,
        };
""")
s = s.replace("&socket.address.", "&address.").replace("socket.address = ", "address.* = ").replace("open(socket.address.", "open(address.")
i = s.index("            address.* = .{ .ip")
s = s[:i] + "            const address = &self.addresses[id.connection];\n" + s[i:]
i = s.index("            address.* = .{ .unix")
s = s[:i] + "            const address = &self.addresses[id.connection];\n" + s[i:]
assert "socket.address" not in s
open(p, "w").write(s)
