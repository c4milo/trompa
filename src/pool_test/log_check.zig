//! What must be true of each span and of the order of a pool's log (docs/design.md §4, "Logs and traces").
const std = @import("std");
const testing = std.testing;
const core = @import("core");
const pool_module = @import("pool");
const limits = @import("limits.zig");
const LogEntry = pool_module.LogEntry;
const Span = pool_module.Span;

/// `no_active_sql_transaction`: "there is no transaction in progress".
const no_transaction = core.SqlState.from_text("25P01").?;

/// The log of a pool, whose program takes each entry before the queue is full.
pub const LogCheck = struct {
    /// The process of the session that each connection has.
    sessions: [pool_module.limits.sockets_max]?u32 = @splat(null),
    /// The entries since the last `expect`. The later ones have no place here.
    entries: [limits.log_entries_max]LogEntry = undefined,
    count: usize = 0,
    at_ns: u64 = 0,
    /// The logins that a server ended because of the user or the credential.
    refused_logins: usize = 0,

    pub fn take_all(self: *LogCheck, pool: anytype, now_ns: u64) !void {
        for (0..limits.rounds_max) |_| {
            const entry = pool.take_log() orelse return;
            errdefer std.debug.print("{f}\n", .{entry});
            try self.take(&entry, now_ns);
        }
        return error.TooManyEntries;
    }

    fn take(self: *LogCheck, entry: *const LogEntry, now_ns: u64) !void {
        try testing.expectEqual(0, entry.dropped);
        try testing.expect(self.at_ns <= entry.at_ns and entry.at_ns <= now_ns);
        self.at_ns = entry.at_ns;
        const session = &self.sessions[entry.connection];
        switch (entry.kind) {
            .opened => {
                try testing.expectEqual(null, session.*);
                session.* = entry.process_id.?;
            },
            .ended => {
                try testing.expectEqual(session.*.?, entry.process_id);
                session.* = null;
            },
            .start_failed => {
                try testing.expectEqual(null, session.*);
                self.refused_logins += @intFromBool(is_refusal(entry));
            },
            .cancel_sent, .cancel_failed => try testing.expectEqual(session.*.?, entry.process_id),
            .replication_late => |*late| {
                try testing.expectEqual(session.*.?, entry.process_id);
                try testing.expect(late.kept_bytes > late.limit_bytes / pool_module.constants.replication_late_divisor);
            },
            .notice => {
                if (session.*) |process_id| try testing.expectEqual(process_id, entry.process_id);
                // The pool sent the end of a transaction that it did not begin.
                try testing.expect(entry.server.?.sqlstate != no_transaction);
            },
        }
        if (self.count < self.entries.len) self.entries[self.count] = entry.*;
        self.count = @min(self.count + 1, self.entries.len);
    }

    /// The pool is closed, so the log has the end of each session.
    pub fn finish(self: *const LogCheck) !void {
        for (self.sessions) |session| try testing.expectEqual(null, session);
    }
};

fn is_refusal(entry: *const LogEntry) bool {
    const server = if (entry.server) |*server| server else return false;
    return server.sqlstate == .invalid_password or server.sqlstate == .invalid_authorization_specification;
}

/// Checks the span of a final event.
pub fn check_span(kind: *const pool_module.Event.Kind, now_ns: u64) !void {
    const span: *const Span = switch (kind.*) {
        .done => |*done| done.span,
        .failed => |*failed| failed.span,
        else => return,
    };
    errdefer std.debug.print("{any}\n{any}\n", .{ kind.*, span.* });
    try testing.expect(span.sql.len > 0 and span.statement_count > 0);
    try testing.expect(span.submitted_ns <= span.ended_ns and span.ended_ns <= now_ns);
    try testing.expectEqual(span.sent_ns == null, span.endpoint == null);
    try testing.expectEqual(span.sent_ns == null, span.process_id == null);
    if (span.answered_ns) |answered_ns| {
        try testing.expect(span.sent_ns.? <= answered_ns and answered_ns <= span.ended_ns);
    }
    if (span.sent_ns) |sent_ns| try testing.expect(span.submitted_ns <= sent_ns and sent_ns <= span.ended_ns);
    switch (kind.*) {
        .done => |*done| try testing.expectEqual(done.rows_affected, span.rows),
        .failed => |*failed| {
            // The server said nothing of a request that it never saw.
            if (span.sent_ns == null) try testing.expectEqual(.not_committed, failed.outcome);
            // A server that refuses the login of a replication never learned of it.
            const was_sent = span.sent_ns != null or !std.mem.eql(u8, span.sql, "START_REPLICATION");
            if (failed.server != null and was_sent) try testing.expect(span.answered_ns != null);
            try testing.expectEqual(0, span.rows);
        },
        else => unreachable,
    }
}
