//! pool_test: the tests of `pool` against simulated servers on a simulated network (docs/design.md §13).
const std = @import("std");
const pool = @import("pool");

pub const random = @import("pool_random_test.zig");

test "each call of a pool compiles" {
    std.testing.refAllDecls(pool.Pool(.{ .listener = true }));
}

test {
    _ = random;
    _ = @import("pool_rules_test.zig");
    _ = @import("pool_connect_test.zig");
    _ = @import("pool_copy_test.zig");
    _ = @import("pool_credential_test.zig");
    _ = @import("pool_listen_test.zig");
    _ = @import("pool_log_test.zig");
    _ = @import("pool_position_test.zig");
    _ = @import("pool_replica_test.zig");
    _ = @import("pool_stop_test.zig");
    _ = @import("pool_close_test.zig");
}
