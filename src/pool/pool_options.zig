//! The sizes of a pool, which its program sets when it compiles (docs/design.md §4 and §12).
const std = @import("std");
const connection = @import("connection");
const scram = @import("scram");
const tls = @import("tls");
const limits = @import("limits.zig");

/// The sizes of a pool. They are known when the program compiles, so its memory can be static.
pub const Options = struct {
    /// Each `Statement` that the program submits by its type.
    statements: []const type = &.{},
    /// Those to the primary.
    connections: usize = 8,
    /// Those to read-only replicas, for the requests with `.server = .replica`. Each one takes a server of
    /// `Config.endpoints` that is a standby.
    replica_connections: usize = 0,
    /// The requests that the pool holds, those that wait and those that run. A transaction takes one more, for
    /// its end.
    requests: usize = 64,
    /// The parameters of one request, with the SQL when it is known only at run time.
    request_bytes: usize = 8192,
    /// The longest message of the server that is kept whole, such as a row.
    message_bytes: usize = 65_536,
    /// What one connection keeps for its socket. It holds the longest statement with its parameters.
    output_bytes: usize = 32_768,
    /// The connections that log in at one time. A pool with fewer connections has no more than those. As many connections
    /// to replicas can log in beside them.
    handshakes: usize = 2,
    /// The connections that carry a cancel at one time. Another cancel waits.
    cancels: usize = 1,
    /// Whether the pool has one more connection, for `listen`. No other request runs there.
    listener: bool = false,
    /// Each table whose changes `replicate` gives, as a type of `trompa.Replicated`. With one or more, the pool has one more
    /// connection, which opens only while the program replicates.
    replicated: []const type = &.{},
    /// The entries of the log that wait for `take_log`. When they are full, new ones are dropped and counted. With zero,
    /// the pool has no log.
    log_entries: usize = 64,
    /// The longest token that `set_token` takes.
    token_bytes: usize = 8192,

    pub fn check(comptime self: Options) void {
        if (self.connections == 0 or self.connections + self.replica_connections > limits.connections_max) @compileError("trompa: a pool has from 1 to `connections_max` connections, with those to replicas");
        if (self.requests == 0 or self.requests > limits.requests_max) @compileError("trompa: a pool has from 1 to `requests_max` requests");
        if (self.cancels == 0 or self.cancels > limits.cancels_max) @compileError("trompa: a pool has from 1 to `cancels_max` cancels");
        if (self.log_entries > limits.log_entries_max) @compileError("trompa: a log has `log_entries_max` entries at most");
        if (self.handshakes == 0) @compileError("trompa: a pool has a handshake at least");
        if (self.statements.len > connection.limits.statements_max) @compileError("trompa: a pool has `statements_max` statements at most");
        if (self.request_bytes < limits.begin_bytes_max) @compileError("trompa: `request_bytes` must hold a BEGIN");
        if (self.message_bytes < connection.limits.error_field_bytes_max) @compileError("trompa: `message_bytes` must hold an error of the server");
        if (self.listener) self.check_listener();
        if (self.replicated.len > 0) self.check_replicated();
        self.check_output();
    }

    fn check_output(comptime self: Options) void {
        var sql_bytes_max: usize = 0;
        for (self.statements) |S| sql_bytes_max = @max(sql_bytes_max, S.description.sql.len);
        const longest = sql_bytes_max + self.request_bytes + connection.limits.statement_overhead_bytes_max;
        const least = output_bytes_least(@max(longest, scram.limits.message_bytes_max));
        if (self.output_bytes < least) @compileError(std.fmt.comptimePrint("trompa: `output_bytes` must be {d} for these statements", .{least}));
        if (self.token_bytes == 0 or self.token_bytes > limits.token_bytes_max) @compileError("trompa: a token has from 1 to `token_bytes_max` bytes");
        const token_least = output_bytes_least(self.token_bytes + connection.limits.token_overhead_bytes_max);
        if (self.output_bytes < token_least) @compileError(std.fmt.comptimePrint("trompa: `output_bytes` must be {d} for a token of `token_bytes`, or `token_bytes` must be less", .{token_least}));
    }

    pub fn check_listener(comptime self: Options) void {
        if (!self.listener) @compileError("trompa: `listen` needs a pool with `.listener = true`");
        if (self.request_bytes < limits.channel_request_bytes_max) @compileError("trompa: `request_bytes` must hold the longest LISTEN");
        if (self.message_bytes < limits.notification_bytes_max) @compileError("trompa: `message_bytes` must hold the longest notification");
    }

    pub fn check_replicated(comptime self: Options) void {
        if (self.replicated.len == 0) @compileError("trompa: `replicate` needs a pool with its tables in `.replicated`");
        for (self.replicated, 0..) |Table, index| for (self.replicated[0..index]) |Other| {
            if (std.mem.eql(u8, Table.table.full_name, Other.table.full_name)) @compileError("trompa: `.replicated` has the table twice: " ++ Table.table.full_name);
        };
        const least = output_bytes_least(connection.limits.replication_command_bytes_max);
        if (self.output_bytes < least) @compileError(std.fmt.comptimePrint("trompa: `output_bytes` must be {d} for a replication", .{least}));
    }

    /// The connections that take requests from the queues.
    pub fn queue_count(comptime self: Options) usize {
        return self.connections + self.replica_connections;
    }

    /// The place of the connection that listens, behind those of the queues.
    pub fn listener_index(comptime self: Options) ?u8 {
        return if (self.listener) self.queue_count() else null;
    }

    /// The place of the connection that replicates, behind the one that listens.
    pub fn replicator_index(comptime self: Options) ?u8 {
        return if (self.replicated.len > 0) self.queue_count() + @intFromBool(self.listener) else null;
    }

    /// The columns of all tables that the program can replicate.
    pub fn replicated_columns(comptime self: Options) usize {
        var count: usize = 0;
        for (self.replicated) |Table| count += connection.TableLink.columns_len(&Table.table);
        return count;
    }
};

/// The output that holds messages of `bytes` bytes. They go out together.
pub fn output_bytes_least(bytes: usize) usize {
    return tls.sealed_bytes_max(bytes) + tls.limits.flight_bytes_max;
}
