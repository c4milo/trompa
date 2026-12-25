//! What the simulated server answers. A script is a list of answers, one for each SQL text.
const std = @import("std");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const Log = @import("replication_log.zig").Log;

/// One column of a result, whose values are in binary.
pub const Column = struct { name: []const u8, type_id: u32 };

pub const Severity = enum { warning, @"error", fatal };

/// A report of the server: an error, or a warning that changes nothing.
pub const Report = struct {
    severity: Severity = .@"error",
    code: *const [constants.state_code_bytes]u8,
    message: []const u8,
    detail: ?[]const u8 = null,
    constraint: ?[]const u8 = null,
};

/// When an answer fails.
pub const Stage = enum {
    /// The server parses the SQL.
    parse,
    /// The statement runs, before its first row.
    execute,
    /// The server has asked for the data of a COPY, and has read none of it. A trigger can do that.
    before_data,
    /// The statement has given its rows.
    after_rows,
    /// The transaction commits, as for a constraint that is deferred. The transaction then rolls back.
    commit,
    /// The transaction has committed, and the server has not said so.
    committed,
    /// The transaction is still open, and each statement has ended. PostgreSQL does not fail at that Sync, but a client
    /// must not trust the server.
    sync,
};

pub const Failure = struct { stage: Stage, report: Report };

/// Data of a COPY that the server refuses.
pub const DataFailure = struct {
    /// What the data holds.
    text: []const u8,
    /// Whether the server says so as soon as it has the text. If not, it says so at the end of the data.
    is_at_once: bool,
    report: Report,
};

pub const Answer = struct {
    sql: []const u8,
    /// The types that the server chooses for the parameters.
    parameter_type_ids: []const u32 = &.{},
    /// The bytes that the parameters must have, each with its length, or null when any will do.
    parameters: ?[]const u8 = null,
    columns: []const Column = &.{},
    rows: []const []const ?[]const u8 = &.{},
    /// What the server says that the statement did, such as `INSERT 0 1`.
    tag: []const u8 = "",
    /// Whether the statement changes the database, which counts each change that commits.
    writes: bool = false,
    /// Whether the one row is how far the server sees, as an `int8`: the place in the log of the last change that it has.
    gives_position: bool = false,
    /// The channel and the payload of a statement that notifies.
    notifies: ?struct { channel: []const u8, payload: []const u8 = "" } = null,
    warning: ?Report = null,
    failure: ?Failure = null,
    /// A COPY has the count of `columns`, and its SQL says whether the format is binary.
    copy: Copy = .none,
    /// The data that a COPY from the client must have, or null when any will do.
    data: ?[]const u8 = null,
    data_failures: []const DataFailure = &.{},
    /// The time from the end of the data to the result.
    data_delay_ns: u64 = 0,
    /// The time that the statement runs.
    delay_ns: u64 = 0,
    /// The time that the commit waits for a standby.
    standby_ns: u64 = 0,

    pub const Copy = enum { none, from_client, to_client };

    /// What the server describes. A COPY has no columns there.
    pub fn described_columns(self: *const Answer) []const Column {
        return if (self.copy == .none) self.columns else &.{};
    }

    pub fn is_binary(self: *const Answer) bool {
        return std.mem.endsWith(u8, self.sql, "(FORMAT binary)");
    }
};

/// A NOTIFY, and the session that sent it. The texts are of the script or of the test.
pub const Notice = struct { channel: []const u8, payload: []const u8, process_id: u32 };

/// What the server knows and the client may not: how often the change of each answer has committed.
pub const Database = struct {
    committed: [limits.answers_max]u32 = @splat(0),
    /// The place of the primary in its log. Each commit that writes moves it.
    position: u64 = 1,
    /// The place after the last commit of each answer.
    committed_at: [limits.answers_max]u64 = @splat(0),
    /// Each NOTIFY that committed, in the order of the commits.
    notices: [limits.notices_max]Notice = undefined,
    notice_count: usize = 0,
    /// The log that a replication reads. A test writes it.
    log: Log = .{},

    /// Adds the changes of a transaction that commits, and drops them from `pending`.
    pub fn commit(self: *Database, pending: *[limits.answers_max]u32) void {
        const has_changes = !std.mem.allEqual(u32, pending, 0);
        self.position += @intFromBool(has_changes);
        for (&self.committed, &self.committed_at, pending) |*committed, *at, *count| {
            if (count.* > 0) at.* = self.position;
            committed.* += count.*;
            count.* = 0;
        }
    }

    /// Another session notifies. The sessions that listen say so at their next turn.
    pub fn notify(self: *Database, channel: []const u8, payload: []const u8, process_id: u32) void {
        self.notices[self.notice_count] = .{ .channel = channel, .payload = payload, .process_id = process_id };
        self.notice_count += 1;
    }
};

/// The place in `script` of the answer to `sql`, or null.
pub fn find(script: []const Answer, sql: []const u8) ?usize {
    for (script, 0..) |*answer, index| {
        if (std.mem.eql(u8, answer.sql, sql)) return index;
    }
    return null;
}
