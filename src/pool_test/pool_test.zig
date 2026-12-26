//! pool_test: the tests of `pool` against simulated servers on a simulated network (docs/design.md §13).
const std = @import("std");
const pool = @import("pool");
const value = @import("value");

pub const random = @import("pool_random_test.zig");

test "each call of a pool compiles" {
    std.testing.refAllDecls(pool.Pool(.{ .listener = true, .replicated = &.{value.Replicated("items", struct { id: i64 }, struct { id: i64 })} }));
}

test {
    _ = random;
    _ = @import("pool_rules_test.zig");
    _ = @import("pool_certificate_test.zig");
    _ = @import("pool_connect_test.zig");
    _ = @import("pool_connect_reason_test.zig");
    _ = @import("pool_copy_test.zig");
    _ = @import("pool_credential_test.zig");
    _ = @import("pool_listen_test.zig");
    _ = @import("pool_log_test.zig");
    _ = @import("pool_nested_test.zig");
    _ = @import("pool_nested_late_test.zig");
    _ = @import("pool_nested_stop_test.zig");
    _ = @import("pool_position_test.zig");
    _ = @import("pool_replica_test.zig");
    _ = @import("pool_replicate_test.zig");
    _ = @import("pool_session_test.zig");
    _ = @import("pool_slot_test.zig");
    _ = @import("pool_stop_test.zig");
    _ = @import("pool_close_test.zig");
}
