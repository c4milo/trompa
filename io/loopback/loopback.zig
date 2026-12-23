//! loopback: the simulated PostgreSQL server of `sim` on real sockets, and a name server beside it. They run on a
//! rotor loop, for the tests of `trompa_rotor` and of the examples alone.
pub const constants = @import("constants.zig");
pub const limits = @import("limits.zig");
pub const name_server = @import("name_server.zig");
pub const server = @import("server.zig");
pub const NameServer = name_server.NameServer;
pub const Server = server.Server;

comptime {
    // This runs the comptime block of `sim`, which the C of stdx needs.
    _ = @import("sim");
}

test {
    _ = name_server;
}
