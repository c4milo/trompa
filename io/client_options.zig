//! What a program says of a client, and of a request to it. Each timeout becomes a time of the pool's clock.
const std = @import("std");
const trompa = @import("trompa");
const driver_reactor = @import("driver_reactor.zig");
const constants = @import("constants.zig");

/// The options of `trompa.PoolOptions`, where each one is explained, and `reactor`: who gives the client the events of the loop.
/// - `.hosted`, the default: the client runs the program's loop in `wait`, or the program gives it each event with `apply`.
/// - `.attached`: the client joins a rotor reactor of the program, which gives it its own events.
pub const ClientOptions = pool_options_with_reactor();

/// It takes each field from the pool's options, so an option of the pool has one place.
fn pool_options_with_reactor() type {
    const fields = @typeInfo(trompa.PoolOptions).@"struct".fields;
    var names: [fields.len + 1][]const u8 = undefined;
    var types: [fields.len + 1]type = undefined;
    var attributes: [fields.len + 1]std.builtin.Type.StructField.Attributes = undefined;
    for (fields, names[0..fields.len], types[0..fields.len], attributes[0..fields.len]) |field, *name, *Field, *attribute| {
        name.* = field.name;
        Field.* = field.type;
        attribute.* = .{ .default_value_ptr = field.default_value_ptr };
    }
    names[fields.len] = "reactor";
    types[fields.len] = driver_reactor.Kind;
    attributes[fields.len] = .{ .default_value_ptr = &@as(driver_reactor.Kind, .hosted) };
    return @Struct(.auto, null, &names, &types, &attributes);
}

/// The options of the client's pool.
pub fn pool_options(comptime options: ClientOptions) trompa.PoolOptions {
    var pool: trompa.PoolOptions = .{};
    for (@typeInfo(trompa.PoolOptions).@"struct".fields) |field| @field(pool, field.name) = @field(options, field.name);
    return pool;
}

test "the options of a client are those of its pool, with the same defaults, and the reactor" {
    const defaults = comptime pool_options(.{});
    try std.testing.expect(comptime std.meta.eql(trompa.PoolOptions{}, defaults));
    const options: ClientOptions = .{ .connections = 3, .listener = true, .reactor = .attached };
    try std.testing.expectEqual(3, comptime pool_options(options).connections);
    try std.testing.expect(comptime pool_options(options).listener);
    try std.testing.expectEqual(.hosted, (ClientOptions{}).reactor);
}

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
