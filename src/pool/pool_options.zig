//! The sizes of a pool, which its program sets when it compiles (docs/design.md §4 and §12).
const std = @import("std");
const connection = @import("connection");
const scram = @import("scram");
const tls = @import("tls");
const value = @import("value");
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
    /// Whether `replicate` gives the changes of each table of the publication, which the program knows only at run time. The pool
    /// then has the same connection, and no table in `replicated`.
    replicates_any_table: bool = false,
    /// The entries of the log that wait for `take_log`. When they are full, new ones are dropped and counted. With zero,
    /// the pool has no log.
    log_entries: usize = 64,
    /// The longest token that `set_token` takes.
    token_bytes: usize = 8192,
};

// These are not functions of `Options`, because a program would see them there.

pub fn check(comptime options: Options) void {
    if (options.connections == 0 or options.connections + options.replica_connections > limits.connections_max) @compileError("trompa: a pool has from 1 to `connections_max` connections, with those to replicas");
    if (options.requests == 0 or options.requests > limits.requests_max) @compileError("trompa: a pool has from 1 to `requests_max` requests");
    if (options.cancels == 0 or options.cancels > limits.cancels_max) @compileError("trompa: a pool has from 1 to `cancels_max` cancels");
    if (options.log_entries > limits.log_entries_max) @compileError("trompa: a log has `log_entries_max` entries at most");
    if (options.handshakes == 0) @compileError("trompa: a pool has a handshake at least");
    if (options.statements.len > connection.limits.statements_max) @compileError("trompa: a pool has `statements_max` statements at most");
    if (options.request_bytes < limits.begin_bytes_max) @compileError("trompa: `request_bytes` must hold a BEGIN");
    if (options.message_bytes < connection.limits.error_field_bytes_max) @compileError("trompa: `message_bytes` must hold an error of the server");
    if (options.listener) check_listener(options);
    if (replicates(options)) check_replicated(options);
    check_output(options);
}

fn check_output(comptime options: Options) void {
    const least = output_bytes_least(@max(statement_bytes_max(options), scram.limits.message_bytes_max));
    if (options.output_bytes < least) @compileError(std.fmt.comptimePrint("trompa: `output_bytes` must be {d} for these statements", .{least}));
    if (options.token_bytes == 0 or options.token_bytes > limits.token_bytes_max) @compileError("trompa: a token has from 1 to `token_bytes_max` bytes");
    const token_least = output_bytes_least(options.token_bytes + connection.limits.token_overhead_bytes_max);
    if (options.output_bytes < token_least) @compileError(std.fmt.comptimePrint("trompa: `output_bytes` must be {d} for a token of `token_bytes`, or `token_bytes` must be less", .{token_least}));
}

pub fn check_listener(comptime options: Options) void {
    if (!options.listener) @compileError("trompa: `listen` needs a pool with `.listener = true`");
    if (options.request_bytes < limits.channel_request_bytes_max) @compileError("trompa: `request_bytes` must hold the longest LISTEN");
    if (options.message_bytes < limits.notification_bytes_max) @compileError("trompa: `message_bytes` must hold the longest notification");
}

pub fn check_replicated(comptime options: Options) void {
    if (!replicates(options)) @compileError("trompa: a replication needs a pool with its tables in `.replicated`, or with `.replicates_any_table = true`");
    if (options.replicates_any_table and options.replicated.len > 0) @compileError("trompa: a pool with `.replicates_any_table` has no table in `.replicated`");
    for (options.replicated, 0..) |Table, index| for (options.replicated[0..index]) |Other| {
        if (std.mem.eql(u8, Table.table.full_name, Other.table.full_name)) @compileError("trompa: `.replicated` has the table twice: " ++ Table.table.full_name);
    };
    const least = output_bytes_least(connection.limits.replication_command_bytes_max);
    if (options.output_bytes < least) @compileError(std.fmt.comptimePrint("trompa: `output_bytes` must be {d} for a replication", .{least}));
}

/// Whether the pool has a connection for a replication.
pub fn replicates(comptime options: Options) bool {
    return options.replicated.len > 0 or options.replicates_any_table;
}

/// The connections that take requests from the queues.
pub fn queue_count(comptime options: Options) usize {
    return options.connections + options.replica_connections;
}

/// The place of the connection that listens, behind those of the queues.
pub fn listener_index(comptime options: Options) ?u8 {
    return if (options.listener) queue_count(options) else null;
}

/// The place of the connection that replicates, behind the one that listens.
pub fn replicator_index(comptime options: Options) ?u8 {
    return if (replicates(options)) queue_count(options) + @intFromBool(options.listener) else null;
}

/// The columns of all tables that the program can replicate.
pub fn replicated_columns(comptime options: Options) usize {
    var count: usize = 0;
    for (options.replicated) |Table| count += connection.TableLink.columns_len(&Table.table);
    return count;
}

/// The bytes of the longest statement. It goes out with its parameters, or with the query for the types that it names.
fn statement_bytes_max(comptime options: Options) usize {
    var longest: usize = options.request_bytes;
    for (options.statements) |S| longest = @max(longest, S.description.sql.len + @max(options.request_bytes, S.description.names_sql.len));
    return longest + connection.limits.statement_overhead_bytes_max;
}

/// The output that holds the start of a load: the COPY, or the queries for its columns and for the types that it names.
pub fn load_output_bytes(comptime S: type) usize {
    const sql_bytes = @max(S.sql.len, S.check.sql.len + S.check.names_sql.len);
    return output_bytes_least(sql_bytes + connection.limits.statement_overhead_bytes_max);
}

/// The output that holds messages of `bytes` bytes. They go out together.
pub fn output_bytes_least(bytes: usize) usize {
    return tls.sealed_bytes_max(bytes) + tls.limits.flight_bytes_max;
}

// Tests.

const testing = std.testing;
const Mood = value.Binary("a_type_whose_name_is_longer_than_the_statement");

test "the output holds the query for the types that a statement names" {
    const Select = value.Statement("SELECT 1", struct {}, struct { mood: Mood });
    const names_bytes = Select.description.names_sql.len;
    const statement_bytes = Select.description.sql.len + connection.limits.statement_overhead_bytes_max;
    try testing.expect(names_bytes > Select.description.sql.len);
    inline for (.{ names_bytes - 1, names_bytes, names_bytes + 1 }) |request_bytes| {
        try testing.expectEqual(statement_bytes + @max(request_bytes, names_bytes), comptime statement_bytes_max(.{ .statements = &.{Select}, .request_bytes = request_bytes }));
    }
}

test "the output holds the queries of a load" {
    const Load = value.Load("a", struct { b: Mood });
    const sql_bytes = Load.check.sql.len + Load.check.names_sql.len;
    try testing.expect(sql_bytes > Load.sql.len);
    try testing.expectEqual(output_bytes_least(sql_bytes + connection.limits.statement_overhead_bytes_max), load_output_bytes(Load));
}
