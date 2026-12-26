//! A program that keeps what a replication tells it, as text (docs/design.md §4, "Logical replication").
const std = @import("std");
const trompa = @import("trompa");
const client_module = @import("client.zig");
const testing = std.testing;

/// More events than a check has.
const events_max: usize = 200_000;
const text_bytes_max: usize = 4096;

/// A table with a schema of its own. The names of the types here are those of the tables.
pub const Goods = trompa.Replicated("shop.goods", struct { id: i64 }, struct { id: i64, name: ?[]const u8 });
/// `body` can be long. PostgreSQL keeps such a value apart from its row.
pub const Notes = trompa.Replicated("notes", struct { id: i64 }, struct { id: i64, body: trompa.MaybeUnchanged([]const u8) });
/// The server sends the whole row before a change.
pub const Whole = trompa.Replicated("whole", struct { id: i64 }, struct { id: i64, body: []const u8 });
/// It has no key, so it takes inserts alone.
pub const EachType = trompa.Replicated("each_type", struct {}, struct {
    id: i16,
    @"a bool": ?bool,
    n4: ?i32,
    o: ?u32,
    f4: ?f32,
    f8: ?f64,
    n: ?trompa.Numeric,
    t: ?[]const u8,
    b: ?trompa.Bytes,
    u: ?trompa.Uuid,
    d: ?trompa.Date,
    c: ?trompa.Time,
    ts: ?trompa.LocalTimestamp,
    tz: ?trompa.Timestamp,
    i: ?trompa.Interval,
    a: ?trompa.Inet,
    j: ?trompa.Json,
    jb: ?trompa.Jsonb,
    m: ?enum { sad, ok },
    ns: ?trompa.Array(?i64),
    ts2: ?trompa.Array(?[]const u8),
});

pub const tables =
    \\CREATE SCHEMA shop;
    \\CREATE TABLE shop.goods (id int8 PRIMARY KEY, name text);
    \\CREATE TABLE notes (id int8 PRIMARY KEY, body text);
    \\CREATE TABLE whole (id int8, body text);
    \\ALTER TABLE whole REPLICA IDENTITY FULL;
    \\CREATE TABLE parts (id int8 PRIMARY KEY) PARTITION BY RANGE (id);
    \\CREATE TABLE parts_low PARTITION OF parts FOR VALUES FROM (0) TO (1000);
    \\CREATE PUBLICATION goods FOR TABLE shop.goods, notes, whole, each_type;
    \\CREATE PUBLICATION parts FOR TABLE parts;
;

pub const Client = client_module.ClientOf(.{ .statements = &.{ LogEnd, Confirmed, Kept, IsHeld }, .connections = 1, .requests = 4, .replicated = &.{ Goods, Notes, Whole, EachType } });

/// The end of the log, the place up to which the slot has a word of the program, and the bytes that the server keeps for it.
pub const LogEnd = trompa.Statement("SELECT pg_wal_lsn_diff(pg_current_wal_lsn(), '0/0')::int8 AS value", struct {}, struct { value: i64 });
pub const Confirmed = trompa.Statement("SELECT pg_wal_lsn_diff(confirmed_flush_lsn, '0/0')::int8 AS value FROM pg_replication_slots WHERE slot_name = 'search'", struct {}, struct { value: i64 });
pub const Kept = trompa.Statement("SELECT pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)::int8 AS value FROM pg_replication_slots WHERE slot_name = 'search'", struct {}, struct { value: i64 });
/// Whether a session has the slot.
pub const IsHeld = trompa.Statement("SELECT active AS value FROM pg_replication_slots WHERE slot_name = 'search'", struct {}, struct { value: bool });

pub const Follower = struct {
    client: *Client,
    handle: trompa.Handle,
    /// Whether it confirms what it stored. It stores each commit either way.
    confirms: bool = true,
    stored: ?trompa.Position = null,
    starts: usize = 0,
    commits: usize = 0,
    /// The transactions that came again.
    repeats: usize = 0,
    changes: usize = 0,
    is_repeated: bool = false,
    failure: ?trompa.Cause = null,
    text: [text_bytes_max]u8 = undefined,
    text_len: usize = 0,
    /// What the last row of `EachType` must be.
    each_type: ?*const fn (row: *const EachType.Row) anyerror!void = null,

    pub fn start(self: *Follower, client: *Client, options: trompa.ReplicateOptions) !void {
        self.* = .{ .client = client, .handle = try client.inner.replicate(options), .stored = options.after };
    }

    /// Ends the replication, and looks whether it was still there.
    pub fn stop(self: *Follower) !void {
        try testing.expect(self.client.inner.cancel(self.handle));
        try self.expect_end(.canceled);
    }

    /// Expects that the replication ends for this cause.
    pub fn expect_end(self: *Follower, cause: trompa.Cause) !void {
        for (0..events_max) |_| {
            if (self.failure) |failure| return testing.expectEqual(cause, failure);
            if (try self.next()) |_| return error.UnexpectedEvent;
        }
        return error.Stuck;
    }

    /// Waits until the replication has started this many times.
    pub fn expect_starts(self: *Follower, count: usize) !void {
        for (0..events_max) |_| {
            if (self.starts == count) return;
            if (try self.next()) |_| return error.UnexpectedEvent;
        }
        return error.Stuck;
    }

    /// Waits until the program has this many transactions.
    pub fn expect_commits(self: *Follower, count: usize) !void {
        for (0..events_max) |_| {
            if (self.commits == count) return;
            if (try self.next()) |_| return error.UnexpectedEvent;
        }
        return error.Stuck;
    }

    /// Runs `sql`, and expects this text for its transaction.
    pub fn expect(self: *Follower, sql: []const u8, text: []const u8) !void {
        self.text_len = 0;
        const commits = self.commits;
        try self.execute(sql);
        try self.expect_commits(commits + 1);
        try testing.expectEqualStrings(text, self.text[0..self.text_len]);
    }

    /// Runs statements in one transaction, unless they say something else.
    pub fn execute(self: *Follower, sql: []const u8) !void {
        const request = try self.client.inner.submit_script(sql, client_module.options);
        for (0..events_max) |_| {
            const event = try self.next() orelse continue;
            if (event.handle != request) return error.OtherRequest;
            switch (event.kind) {
                .rows => {},
                .done => return,
                .failed => |failure| {
                    client_module.print_failure(&failure);
                    return error.RequestFailed;
                },
                else => return error.UnexpectedEvent,
            }
        }
        return error.Stuck;
    }

    /// The only row of a statement. The changes that come before it are kept too.
    pub fn read(self: *Follower, comptime S: type, parameters: S.Parameters) !@FieldType(S.Row, "value") {
        const request = try self.client.submit(S, parameters);
        var value: ?@FieldType(S.Row, "value") = null;
        for (0..events_max) |_| {
            const event = try self.next() orelse continue;
            if (event.handle != request) return error.OtherRequest;
            switch (event.kind) {
                .rows => |rows| value = (try rows.next(S) orelse return error.NoRow).value,
                .done => return value orelse error.NoRow,
                else => return error.UnexpectedEvent,
            }
        }
        return error.Stuck;
    }

    /// The next event of a request. An event of the replication gives null.
    fn next(self: *Follower) !?trompa.Event {
        const event = try self.client.next();
        if (event.handle != self.handle) return event;
        switch (event.kind) {
            .replicating => self.starts += 1,
            .change => |change| try self.on_change(change),
            .failed => |failure| self.failure = failure.cause,
            else => return error.UnexpectedEvent,
        }
        return null;
    }

    fn on_change(self: *Follower, change: *const trompa.Change) !void {
        switch (change.kind) {
            .begin => |begin| self.is_repeated = if (self.stored) |stored| begin.is_stored(stored) else false,
            .commit => |position| {
                if (self.is_repeated) self.repeats += 1 else self.commits += 1;
                if (!self.is_repeated) self.stored = position;
                if (self.confirms) try self.client.inner.confirm(self.handle, position);
            },
            .table => return error.UnexpectedEvent,
            .insert, .update, .delete, .truncate => {
                self.changes += 1;
                if (change.of(EachType)) return self.each_type.?(&try change.new(EachType));
                if (!self.is_repeated) try self.keep(change);
            },
        }
    }

    /// Writes the change as text, up to the end of the space.
    fn keep(self: *Follower, change: *const trompa.Change) !void {
        var writer: std.Io.Writer = .fixed(self.text[self.text_len..]);
        write(&writer, change) catch |err| if (err != error.WriteFailed) return err;
        self.text_len += writer.end;
    }
};

fn write(writer: *std.Io.Writer, change: *const trompa.Change) !void {
    try writer.print("{t}", .{change.kind});
    inline for (.{ Goods, Notes, Whole }) |Table| if (change.of(Table)) {
        try writer.print(" {s}", .{Table.table.name});
        if (change.kind != .truncate) try write_rows(writer, change, Table);
    };
    try writer.writeAll("; ");
}

/// The key before the change, the row after it, and the whole row before it.
fn write_rows(writer: *std.Io.Writer, change: *const trompa.Change, comptime Table: type) !void {
    try writer.print(" {d}", .{(try change.key(Table)).id});
    if (change.kind != .delete) {
        const row = try change.new(Table);
        try writer.print(" = {d}", .{row.id});
        try write_text(writer, if (Table == Goods) row.name else row.body);
    }
    if (change.kind == .insert) return;
    const old = try change.old(Table) orelse return;
    try writer.print(", was {d}", .{old.id});
    try write_text(writer, if (Table == Goods) old.name else old.body);
}

fn write_text(writer: *std.Io.Writer, value: anytype) !void {
    if (@TypeOf(value) == trompa.MaybeUnchanged([]const u8)) return switch (value) {
        .unchanged => writer.writeAll(" unchanged"),
        .value => |text| write_text(writer, text),
    };
    const text = @as(?[]const u8, value) orelse return writer.writeAll(" null");
    // A long text counts alone.
    if (text.len <= 16) return writer.print(" {s}", .{text});
    try writer.print(" {d} bytes", .{text.len});
}
