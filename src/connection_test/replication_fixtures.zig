//! Two tables whose changes a server sends, and a program that keeps a copy of them. The same changes, put into a copy
//! without a connection, say what the program must have.
const std = @import("std");
const connection = @import("connection");
const core = @import("core");
const sim = @import("sim");
const limits = @import("limits.zig");
const DescribedTables = @import("described_tables.zig").DescribedTables;
const value = @import("value");
const LogChange = sim.replication_log.LogChange;
const LogTable = sim.replication_log.LogTable;
const LogValue = sim.replication_log.LogValue;

const int4: u32 = 23;
const int8: u32 = 20;
const text: u32 = 25;
const timestamptz: u32 = 1184;
const items_id: u32 = 16_400;
const tags_id: u32 = 16_410;

pub const items: LogTable = .{ .id = items_id, .schema = "shop", .name = "items", .columns = &.{
    .{ .name = "id", .type_id = int8, .is_key = true },
    .{ .name = "added", .type_id = timestamptz },
    .{ .name = "name", .type_id = text },
    .{ .name = "text", .type_id = text },
} };
/// Its key is not at the start, and the server sends each old row whole.
pub const tags: LogTable = .{ .id = tags_id, .name = "tags", .identity = 'f', .columns = &.{
    .{ .name = "count", .type_id = int4 },
    .{ .name = "id", .type_id = int8, .is_key = true },
    .{ .name = "text", .type_id = text },
} };

/// It leaves out a column, and it has the others in another order.
pub const Items = value.Replicated("shop.items", struct { id: i64 }, struct { name: []const u8, id: i64, text: value.MaybeUnchanged(?[]const u8) });
pub const Tags = value.Replicated("tags", struct { id: i64 }, struct { id: i64, text: []const u8 });

const added: LogValue = .{ .binary = "\x00\x02\xe9\x3a\x01\x02\x03\x04" };

/// The ids of the rows.
const Row = enum(u8) { first = 1, second, moved, last, tag, moved_tag, last_tag };

fn id_of(comptime row: Row) LogValue {
    return .{ .binary = "\x00" ** (@sizeOf(i64) - 1) ++ [_]u8{@intFromEnum(row)} };
}

fn item(comptime row: Row, comptime name: []const u8, comptime long: LogValue) []const LogValue {
    return &.{ id_of(row), added, .{ .binary = name }, long };
}

fn item_key(comptime row: Row) []const LogValue {
    return &.{ id_of(row), .null, .null, .null };
}

fn tag(comptime row: Row, comptime long: LogValue) []const LogValue {
    return &.{ .null, id_of(row), long };
}

/// Each transaction of the tests, in the order of the commits.
pub const transactions = [_][]const LogChange{
    &.{
        .{ .kind = .insert, .tables = &.{&items}, .new = item(.first, "one", .{ .binary = "long" }) },
        .{ .kind = .insert, .tables = &.{&items}, .new = item(.second, "two", .null) },
    },
    // The key stays, and then it does not. The long value does not come.
    &.{
        .{ .kind = .update, .tables = &.{&items}, .new = item(.first, "uno", .unchanged) },
        .{ .kind = .insert, .tables = &.{&tags}, .new = tag(.tag, .{ .binary = "tag" }) },
        .{ .kind = .update, .tables = &.{&items}, .old = item_key(.first), .new = item(.moved, "tres", .unchanged) },
    },
    // The old row has the long value.
    &.{.{ .kind = .update, .tables = &.{&tags}, .old = tag(.tag, .{ .binary = "tag" }), .new = tag(.moved_tag, .unchanged) }},
    &.{.{ .kind = .delete, .tables = &.{&items}, .old = item_key(.second) }},
    &.{.{ .kind = .delete, .tables = &.{&tags}, .old = tag(.moved_tag, .{ .binary = "tag" }) }},
    &.{.{ .kind = .insert, .tables = &.{&tags}, .new = tag(.last_tag, .{ .binary = "end" }) }},
    &.{ .{ .kind = .truncate, .tables = &.{ &items, &tags } }, .{ .kind = .insert, .tables = &.{&items}, .new = item(.last, "four", .{ .binary = "" }) } },
};

/// What a program has after each transaction, and before the first one.
const copies = [transactions.len + 1]Copy{
    .{},
    .of(&.{ .{ .first, "one", "long" }, .{ .second, "two", null } }, &.{}),
    .of(&.{ .{ .moved, "tres", "long" }, .{ .second, "two", null } }, &.{.{ .tag, "tag" }}),
    .of(&.{ .{ .moved, "tres", "long" }, .{ .second, "two", null } }, &.{.{ .moved_tag, "tag" }}),
    .of(&.{.{ .moved, "tres", "long" }}, &.{.{ .moved_tag, "tag" }}),
    .of(&.{.{ .moved, "tres", "long" }}, &.{}),
    .of(&.{.{ .moved, "tres", "long" }}, &.{.{ .last_tag, "end" }}),
    .of(&.{.{ .last, "four", "" }}, &.{}),
};

/// Prints nothing, because a byte that changed on its way makes it fail as it must.
pub fn expect(is_right: bool) error{Unexpected}!void {
    if (!is_right) return error.Unexpected;
}

/// A short text that is not NULL, and stays after the change.
pub const Text = struct {
    bytes: [limits.replicated_text_bytes_max]u8 = @splat(0),
    count: usize = 0,

    pub fn of(source: []const u8) error{TextTooLong}!Text {
        var kept: Text = .{ .count = source.len };
        if (source.len > kept.bytes.len) return error.TextTooLong;
        @memcpy(kept.bytes[0..source.len], source);
        return kept;
    }
};

/// A byte that changed on its way can make another number of an id.
pub fn place_of(id: i64) error{UnknownRow}!usize {
    return if (id >= 0 and id < limits.replicated_rows_max) @intCast(id) else error.UnknownRow;
}

const Item = struct { name: Text, text: ?Text };

/// A copy of both tables. The place of a row is its id.
pub const Copy = struct {
    items: [limits.replicated_rows_max]?Item = @splat(null),
    tags: [limits.replicated_rows_max]?Text = @splat(null),

    /// Takes the change as the program reads it.
    fn take(self: *Copy, change: *const connection.Change) !void {
        try expect(change.of(Items) or change.of(Tags));
        if (change.kind == .truncate) {
            if (change.of(Items)) self.items = @splat(null);
            if (change.of(Tags)) self.tags = @splat(null);
            return;
        }
        if (change.of(Items)) return self.take_item(change);
        if (change.kind != .insert) self.tags[try place_of((try change.key(Tags)).id)] = null;
        if (change.kind == .delete) return;
        const row = try change.new(Tags);
        if (change.kind == .update) try expect(std.mem.eql(u8, (try change.old(Tags)).?.text, row.text));
        self.tags[try place_of(row.id)] = try .of(row.text);
    }

    fn take_item(self: *Copy, change: *const connection.Change) !void {
        const place = try place_of((try change.key(Items)).id);
        const before = self.items[place];
        self.items[place] = null;
        if (change.kind == .delete) return;
        const row = try change.new(Items);
        const long: ?Text = switch (row.text) {
            .unchanged => (before orelse return error.NoRow).text,
            .value => |present| if (present) |bytes| try .of(bytes) else null,
        };
        self.items[try place_of(row.id)] = .{ .name = try .of(row.name), .text = long };
    }

    /// The copy after the first `count` transactions of the tests.
    pub fn after(count: usize) *const Copy {
        return &copies[count];
    }

    fn of(comptime rows: []const struct { Row, []const u8, ?[]const u8 }, comptime tag_rows: []const struct { Row, []const u8 }) Copy {
        comptime {
            var copy: Copy = .{};
            for (rows) |row| copy.items[@intFromEnum(row[0])] = .{
                .name = Text.of(row[1]) catch unreachable,
                .text = if (row[2]) |long| Text.of(long) catch unreachable else null,
            };
            for (tag_rows) |row| copy.tags[@intFromEnum(row[0])] = Text.of(row[1]) catch unreachable;
            return copy;
        }
    }
};

/// A program that stores each transaction with its position, and drops one that came before.
pub const Program = struct {
    stored: Copy = .{},
    position: ?core.Position = null,
    stored_count: usize = 0,
    /// The transactions that came again.
    repeated: usize = 0,
    open: ?Copy = null,
    /// Whether the transaction that is open is there already.
    is_stored: bool = false,
    /// The tables, for a program that knows none of them when it compiles.
    described: ?DescribedTables = null,

    pub fn start_session(self: *Program) void {
        self.open = null;
        if (self.described != null) self.described = .{};
    }

    /// Gives the position of a commit.
    pub fn take(self: *Program, change: *const connection.Change) !?core.Position {
        switch (change.kind) {
            .begin => |*begin| {
                try expect(self.open == null and begin.transaction_id > 0 and begin.committed_at.is_finite());
                try expect(!change.of(Items));
                self.open = self.stored;
                self.is_stored = if (self.position) |last| begin.is_stored(last) else false;
            },
            // A change that came before does not fit a copy that has it.
            .insert, .update, .delete, .truncate => if (!self.is_stored) {
                const copy = &self.open.?;
                if (self.described) |*tables| try tables.apply(copy, change) else try copy.take(change);
            },
            .table => |*table| {
                try expect(self.open != null);
                try self.described.?.learn(table);
            },
            .commit => |position| {
                const copy = self.open.?;
                self.open = null;
                if (self.position) |last| try expect(self.is_stored == last.includes(position));
                self.repeated += @intFromBool(self.is_stored);
                if (self.is_stored) return position;
                self.stored = copy;
                self.position = position;
                self.stored_count += 1;
                return position;
            },
        }
        return null;
    }
};
