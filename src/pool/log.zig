//! What happened to the connections of a pool, for the log of the program (docs/design.md §4, "Logs and traces").
//! The entries wait in a queue. An entry that finds it full is dropped, and the next one that has a place says so.
const std = @import("std");
const assert = std.debug.assert;
const connection = @import("connection");
const core = @import("core");
const tls = @import("tls");
const constants = @import("constants.zig");
const ConnectCause = @import("connection_slot.zig").ConnectCause;
const limits = @import("limits.zig");

/// Why a session ended that had started.
pub const EndCause = enum {
    /// The server ended the stream, or the network failed.
    lost,
    /// The server ended the session with an error, which `LogEntry.server` holds.
    server,
    /// The server broke the protocol.
    protocol,
    /// The TLS session failed.
    tls,
    /// A probe got no answer, or the server of a replication said nothing for too long.
    no_answer,
    /// The server did not end a stopped request in time, or did not roll back in time.
    timeout,
    /// A request left the session in a state that no other request can follow. Or a replication cannot go on, and its final
    /// event says why.
    unusable,
    /// It came to `Config.connection_age_ns`.
    age,
    /// Its server became a standby, or its replica became a primary, or a cancel that came late could hit the next request.
    retired,
    /// The program closed the pool, or it ended the replication.
    closed,

    fn is_expected(self: EndCause) bool {
        return switch (self) {
            .age, .retired, .closed => true,
            .lost, .server, .protocol, .tls, .no_answer, .timeout, .unusable => false,
        };
    }
};

/// One thing that happened. It holds its text, so the program can keep it. It holds no parameter, no password and no
/// SQL.
pub const LogEntry = struct {
    /// On the clock of `Now.monotonic_ns`.
    at_ns: u64,
    /// The place of the connection in the pool. The next connection in that place has the same number.
    connection: u8,
    /// The place of its endpoint in `Config.endpoints`.
    endpoint: u8,
    /// The process of the server, which the server's own log names too. Null before the session has started.
    process_id: ?u32 = null,
    kind: Kind,
    /// What the server said. Its message can hold values from a table, so `{f}` leaves it out.
    server: ?ServerText = null,
    /// The entries before this one that found the queue full.
    dropped: u64 = 0,

    pub const Kind = union(enum) {
        /// The connection takes requests now. The time is that of the TCP connection, TLS and the login.
        opened: struct { took_ns: u64 },
        start_failed: struct {
            cause: ConnectCause,
            tls: ?tls.Failure,
            /// How long the pool waits before its next try.
            retry_wait_ns: u64,
        },
        ended: struct {
            cause: EndCause,
            retry_wait_ns: u64,
        },
        /// The server got the request to cancel what the connection runs.
        cancel_sent,
        /// The server did not get it, or nobody knows that it did.
        cancel_failed: ConnectCause,
        /// The server said something that is no error.
        notice: connection.Severity,
        /// The slot of the replication keeps more than half of the log that the server allows. When it comes to the limit,
        /// the server drops the log, and changes are lost.
        replication_late: struct { kept_bytes: u64, limit_bytes: u64 },
    };

    pub const ServerText = struct {
        sqlstate: core.SqlState,
        /// Whether the message was longer than its limit, so that its end is not here.
        is_cut: bool,
        /// For trompa alone.
        internal: struct { bytes: [limits.log_message_bytes_max]u8, count: u16 },

        pub fn init(sqlstate: core.SqlState, text: []const u8) ServerText {
            const kept = connection.whole_characters(text, limits.log_message_bytes_max);
            var found: ServerText = .{ .sqlstate = sqlstate, .is_cut = kept.len < text.len, .internal = .{ .bytes = undefined, .count = @intCast(kept.len) } };
            @memcpy(found.internal.bytes[0..kept.len], kept);
            return found;
        }

        pub fn message(self: *const ServerText) []const u8 {
            return self.internal.bytes[0..self.internal.count];
        }
    };

    /// How bad it is, for a log that has levels.
    pub fn level(self: *const LogEntry) std.log.Level {
        const is_expected = switch (self.kind) {
            .opened, .cancel_sent => true,
            // The pool looks for the replicas among all endpoints, so it finds the primary too.
            .start_failed => |*failed| failed.cause == .not_replica,
            .cancel_failed, .replication_late => false,
            .ended => |*ended| ended.cause.is_expected(),
            .notice => |severity| switch (severity) {
                .notice, .debug, .info, .log => true,
                .failure, .fatal, .panic, .warning, .other => false,
            },
        };
        return if (is_expected) .info else .warn;
    }

    /// Writes one line without its end: `{f}` in a format string. It has the code of what the server said, and not the
    /// message.
    pub fn format(self: LogEntry, writer: anytype) @TypeOf(writer.*).Error!void {
        if (self.dropped > 0) try writer.print("({d} entries dropped) ", .{self.dropped});
        try writer.print("connection {d}, endpoint {d}", .{ self.connection, self.endpoint });
        if (self.process_id) |process_id| try writer.print(", server process {d}", .{process_id});
        switch (self.kind) {
            .opened => |*opened| try writer.print(": opened in {d} ms", .{to_milliseconds(opened.took_ns)}),
            .start_failed => |*failed| {
                try writer.print(": did not start ({t})", .{failed.cause});
                if (failed.tls) |*failure| try write_alert(writer, failure);
                try write_wait(writer, failed.retry_wait_ns);
            },
            .ended => |*ended| {
                try writer.print(": ended ({t})", .{ended.cause});
                try write_wait(writer, ended.retry_wait_ns);
            },
            .cancel_sent => try writer.writeAll(": sent a cancel"),
            .cancel_failed => |cause| try writer.print(": could not send a cancel ({t})", .{cause}),
            .notice => |severity| try writer.print(": the server sent a message ({t})", .{severity}),
            .replication_late => |*late| try writer.print(": the replication is late, and its slot keeps {d} of {d} bytes", .{ late.kept_bytes, late.limit_bytes }),
        }
        if (self.server) |*server| try writer.print(", SQLSTATE {s}", .{&server.sqlstate.to_text()});
    }
};

/// A server can send an alert that has no name.
fn write_alert(writer: anytype, failure: *const tls.Failure) @TypeOf(writer.*).Error!void {
    try writer.print(", TLS alert {d} of the {s}", .{ @intFromEnum(failure.alert), if (failure.is_from_server) "server" else "client" });
    if (std.enums.tagName(tls.Alert, failure.alert)) |name| try writer.print(" ({s})", .{name});
}

fn write_wait(writer: anytype, wait_ns: u64) @TypeOf(writer.*).Error!void {
    if (wait_ns > 0) try writer.print(", next try in {d} ms", .{to_milliseconds(wait_ns)});
}

/// A part of a millisecond counts as a whole one, so a time is never zero.
fn to_milliseconds(time_ns: u64) u64 {
    return std.math.divCeil(u64, time_ns, constants.nanoseconds_per_millisecond) catch unreachable;
}

/// The entries that the program has not taken, the oldest first.
pub const Log = struct {
    entries: []LogEntry,
    first: usize = 0,
    count: usize = 0,
    /// The entries that were dropped since the last one that had a place.
    dropped: u64 = 0,

    pub fn add(self: *Log, entry: *const LogEntry) void {
        assert(self.count <= self.entries.len);
        if (self.count == self.entries.len) {
            self.dropped +|= 1;
            return;
        }
        const place = &self.entries[(self.first + self.count) % self.entries.len];
        place.* = entry.*;
        place.dropped = self.dropped;
        self.dropped = 0;
        self.count += 1;
    }

    pub fn take(self: *Log) ?LogEntry {
        if (self.count == 0) return null;
        const entry = self.entries[self.first];
        self.first = (self.first + 1) % self.entries.len;
        self.count -= 1;
        return entry;
    }
};

// Tests.

const testing = std.testing;
const second_ns: u64 = 1_000_000_000;

const server_process: u32 = 4711;

fn entry_of(kind: LogEntry.Kind) LogEntry {
    return .{ .at_ns = 0, .connection = 1, .endpoint = 0, .process_id = server_process, .kind = kind };
}

test "the log keeps its order, and the next entry says how many had no place" {
    var entries: [3]LogEntry = undefined;
    var log: Log = .{ .entries = &entries };
    try testing.expectEqual(null, log.take());
    // The queue starts at each of its places once.
    for (0..entries.len + 1) |round| {
        for (0..5) |at_ns| log.add(&.{ .at_ns = at_ns, .connection = 0, .endpoint = 0, .kind = .cancel_sent });
        for (0..entries.len) |at_ns| {
            const entry = log.take().?;
            try testing.expectEqual(at_ns, entry.at_ns);
            try testing.expectEqual(if (round > 0 and at_ns == 0) @as(u64, 2) else 0, entry.dropped);
        }
        try testing.expectEqual(null, log.take());
        log.add(&.{ .at_ns = 9, .connection = 0, .endpoint = 0, .kind = .cancel_sent });
        try testing.expectEqual(2, log.take().?.dropped);
        for (0..5) |_| log.add(&.{ .at_ns = 9, .connection = 0, .endpoint = 0, .kind = .cancel_sent });
        for (0..entries.len) |_| _ = log.take().?;
    }
}

test "a log with no memory drops each entry" {
    var log: Log = .{ .entries = &.{} };
    log.add(&entry_of(.cancel_sent));
    try testing.expectEqual(null, log.take());
}

test "an entry prints as one line, and never the message of the server" {
    try testing.expectFmt("connection 1, endpoint 0, server process 4711: opened in 13 ms", "{f}", .{entry_of(.{ .opened = .{ .took_ns = 12_000_001 } })});
    try testing.expectFmt("connection 1, endpoint 0, server process 4711: sent a cancel", "{f}", .{entry_of(.cancel_sent)});
    try testing.expectFmt("connection 1, endpoint 0, server process 4711: could not send a cancel (connect)", "{f}", .{entry_of(.{ .cancel_failed = .connect })});
    try testing.expectFmt("connection 1, endpoint 0, server process 4711: ended (age)", "{f}", .{entry_of(.{ .ended = .{ .cause = .age, .retry_wait_ns = 0 } })});
    var failed = entry_of(.{ .start_failed = .{ .cause = .authentication, .tls = null, .retry_wait_ns = 2 * second_ns } });
    failed.process_id = null;
    failed.server = .init(.invalid_password, "password authentication failed for user \"app\"");
    failed.dropped = 7;
    try testing.expectFmt("(7 entries dropped) connection 1, endpoint 0: did not start (authentication), next try in 2000 ms, SQLSTATE 28P01", "{f}", .{failed});
    try testing.expectEqualStrings("password authentication failed for user \"app\"", failed.server.?.message());
    var notice = entry_of(.{ .notice = .warning });
    notice.server = .init(.warning, "secret");
    try testing.expectFmt("connection 1, endpoint 0, server process 4711: the server sent a message (warning), SQLSTATE 01000", "{f}", .{notice});
}

test "an alert prints with its number, also when it has no name" {
    const unnamed: tls.Alert = @enumFromInt(200);
    for ([_]tls.Failure{ .{ .alert = .unknown_ca, .is_from_server = false }, .{ .alert = unnamed, .is_from_server = true } }, [_][]const u8{ "48 of the client (unknown_ca)", "200 of the server" }) |failure, text| {
        var buffer: [128]u8 = undefined;
        const line = try std.fmt.bufPrint(&buffer, "{f}", .{entry_of(.{ .start_failed = .{ .cause = .tls, .tls = failure, .retry_wait_ns = 0 } })});
        const start = "connection 1, endpoint 0, server process 4711: did not start (tls), TLS alert ";
        try testing.expectEqualStrings(start, line[0..start.len]);
        try testing.expectEqualStrings(text, line[start.len..]);
    }
}

test "a message is cut between two characters" {
    const whole = "a" ** limits.log_message_bytes_max;
    const at_limit: LogEntry.ServerText = .init(.warning, whole);
    try testing.expect(!at_limit.is_cut);
    try testing.expectEqualStrings(whole, at_limit.message());
    const cut: LogEntry.ServerText = .init(.warning, whole[1..] ++ "\u{e9}");
    try testing.expect(cut.is_cut);
    try testing.expectEqualStrings(whole[1..], cut.message());
}

test "what a program expects has another level than a problem" {
    for ([_]LogEntry.Kind{ .{ .opened = .{ .took_ns = 1 } }, .{ .ended = .{ .cause = .age, .retry_wait_ns = 0 } }, .{ .notice = .notice }, .cancel_sent, .{ .start_failed = .{ .cause = .not_replica, .tls = null, .retry_wait_ns = 0 } } }) |kind| {
        try testing.expectEqual(.info, entry_of(kind).level());
    }
    for ([_]LogEntry.Kind{ .{ .start_failed = .{ .cause = .connect, .tls = null, .retry_wait_ns = 0 } }, .{ .ended = .{ .cause = .lost, .retry_wait_ns = 0 } }, .{ .notice = .warning }, .{ .notice = .other }, .{ .cancel_failed = .connect } }) |kind| {
        try testing.expectEqual(.warn, entry_of(kind).level());
    }
}
