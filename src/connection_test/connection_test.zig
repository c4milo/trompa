//! The tests of `connection` against the simulated server (docs/design.md §13). They are a module of their
//! own, because `sim` and `connection` do not import each other.
const value = @import("value");

/// The fuzzer runs more of its seeds.
pub const random = @import("connection_random_test.zig");
/// The tests of a pool show the same certificates.
pub const certificate_fixtures = @import("certificate_fixtures.zig");
/// The tests of a pool have the same tables and the same program.
pub const replication_fixtures = @import("replication_fixtures.zig");
pub const DescribedTables = @import("described_tables.zig").DescribedTables;

comptime {
    // This runs the comptime block of `value`, which the C of stdx needs.
    _ = value;
}

test {
    _ = @import("connection_link.zig");
    _ = @import("fixtures.zig");
    _ = @import("connection_outcome_test.zig");
    _ = @import("connection_every_byte_test.zig");
    _ = @import("connection_login_test.zig");
    _ = @import("connection_tls_test.zig");
    _ = @import("connection_token_test.zig");
    _ = @import("connection_certificate_test.zig");
    _ = @import("connection_cancel_test.zig");
    _ = @import("connection_listen_test.zig");
    _ = @import("connection_notice_test.zig");
    _ = @import("connection_replication_test.zig");
    _ = @import("connection_slot_test.zig");
    _ = random;
}
