//! What a program says of a request to a client. Each timeout becomes a time of the pool's clock.
const std = @import("std");
const trompa = @import("trompa");
const constants = @import("constants.zig");

pub const RequestOptions = struct {
    /// The program's own value, which each event of the request carries.
    token: u64 = 0,
    /// When it has passed, the request ends with the cause `deadline`. It covers the queue, the connection and the
    /// server.
    timeout: std.Io.Duration = constants.request_timeout_default,
    flow: trompa.Flow = .automatic,
    /// The server that answers. A request of a transaction goes where the transaction is.
    server: trompa.ServerRole = .primary,
    /// The answer has each change up to this position, which the end of an earlier request gave.
    after: ?trompa.Position = null,
    /// The end of the request, or of a commit, gives the position of its changes.
    wants_position: bool = false,

    pub fn at(self: *const RequestOptions, now_ns: u64) trompa.RequestOptions {
        return .{ .token = self.token, .deadline_ns = deadline(now_ns, self.timeout), .flow = self.flow, .server = self.server, .after = self.after, .wants_position = self.wants_position };
    }
};

pub const CopyOptions = struct {
    token: u64 = 0,
    /// The same as that of a request. It also covers the time in which the program makes its data.
    timeout: std.Io.Duration = constants.request_timeout_default,
    /// With `manual`, the next `copy_writable` or `copy_data` event comes after the program calls `more`.
    flow: trompa.Flow = .automatic,
    server: trompa.ServerRole = .primary,
    /// The transaction that the COPY belongs to. With `none`, it is a transaction of its own.
    transaction: trompa.Transaction = .none,

    pub fn at(self: *const CopyOptions, now_ns: u64) trompa.CopyOptions {
        return .{ .token = self.token, .deadline_ns = deadline(now_ns, self.timeout), .flow = self.flow, .server = self.server, .transaction = self.transaction };
    }
};

pub const BeginOptions = struct {
    /// When it has passed, the pool rolls the transaction back.
    timeout: std.Io.Duration = constants.request_timeout_default,
    /// A transaction on a replica only reads.
    server: trompa.ServerRole = .primary,
    /// The transaction sees each change up to this position.
    after: ?trompa.Position = null,
    isolation: @FieldType(trompa.BeginOptions, "isolation") = .default,
    is_read_only: bool = false,
    /// With `serializable` and `is_read_only`, the transaction waits for a snapshot that cannot fail.
    is_deferrable: bool = false,

    pub fn at(self: *const BeginOptions, now_ns: u64) trompa.BeginOptions {
        return .{ .deadline_ns = deadline(now_ns, self.timeout), .server = self.server, .after = self.after, .isolation = self.isolation, .is_read_only = self.is_read_only, .is_deferrable = self.is_deferrable };
    }
};

pub const MakeSlotOptions = struct {
    slot: []const u8,
    publication: []const u8,
    /// When it has passed before the slot is made, the request ends. The server first waits for each transaction that writes.
    timeout: std.Io.Duration = constants.request_timeout_default,
    accept_unlimited_log: bool = false,
    token: u64 = 0,

    pub fn at(self: *const MakeSlotOptions, now_ns: u64) trompa.MakeSlotOptions {
        return .{ .slot = self.slot, .publication = self.publication, .deadline_ns = deadline(now_ns, self.timeout), .accept_unlimited_log = self.accept_unlimited_log, .token = self.token };
    }
};

/// A timeout below zero has passed. One that no clock reaches never does.
pub fn deadline(now_ns: u64, timeout: std.Io.Duration) u64 {
    return now_ns +| std.math.lossyCast(u64, timeout.nanoseconds);
}

test "a timeout becomes a time, whatever its size" {
    for ([_]std.Io.Duration{ .fromNanoseconds(7), .zero, .fromSeconds(-1), .max }, [_]u64{ 107, 100, 100, std.math.maxInt(u64) }) |timeout, deadline_ns| {
        try std.testing.expectEqual(deadline_ns, deadline(100, timeout));
    }
}
