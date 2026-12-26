//! How a replication takes what the server sends in a "CopyData": its changes, and how far it is.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const value = @import("value");
const wire = @import("wire");
const limits = @import("../limits.zig");
const server_error = @import("../server_error.zig");
const Change = @import("../change.zig").Change;
const replication_module = @import("replication.zig");
const Error = replication_module.Error;
const Replication = replication_module.Replication;
const Step = replication_module.Step;
const TableLink = @import("replication_table.zig").TableLink;
const Truncate = wire.change.Truncate;
const Tuple = wire.change.Tuple;

/// Takes the body of one message. After `.change`, `Replication.change` holds slices of it.
pub fn receive(self: *Replication, body: []const u8) Error!Step {
    if (self.stage != .streaming) return error.Malformed;
    switch (try wire.replication.FromServer.parse(body)) {
        .keepalive => |*keepalive| {
            self.see(keepalive.end);
            self.place.see(keepalive.end);
            if (keepalive.wants_reply) self.request_status(false);
            return .go_on;
        },
        .log_data => |*data| {
            self.see(data.start);
            return take(self, &try .parse(data.data));
        },
    }
}

fn take(self: *Replication, change: *const wire.change.Change) Error!Step {
    // Only the start of a transaction comes outside of one.
    if (change.* != .begin and !self.is_in_transaction) return error.Malformed;
    switch (change.*) {
        .origin, .type_name => return .go_on,
        .table => |*table| {
            if (self.purpose != .any_table) return join(self, table);
            self.change = .{ .kind = .{ .table = table.* } };
        },
        .begin => |*begin| {
            if (self.is_in_transaction) return error.Malformed;
            self.is_in_transaction = true;
            const committed_at = value.Timestamp.from_postgres(begin.committed_at_us) catch return error.Malformed;
            self.change = .{ .kind = .{ .begin = .{ .committed_at = committed_at, .transaction_id = begin.transaction_id, .internal = .{ .commit = begin.commit } } } };
        },
        .commit => |*commit| {
            self.is_in_transaction = false;
            self.see(commit.end);
            self.place.give(commit.end);
            self.change = .{ .kind = .{ .commit = commit.end } };
        },
        .insert => |*insert| self.change = try change_of(self, .insert, insert.table, insert.new, null),
        .update => |*update| self.change = try change_of(self, .update, update.table, update.new, update.old),
        .delete => |*delete| self.change = try change_of(self, .delete, delete.table, null, delete.old),
        .truncate => |*truncate| {
            if (truncate.table_count == 0 or !(self.purpose == .any_table or are_joined(self, truncate))) return error.Malformed;
            self.change = .{ .kind = .truncate, .internal = .{ .links = self.links(), .truncated = truncate.* } };
        },
    }
    return .change;
}

/// The server describes a table before its first change. So a table that is not in the list ends the replication here.
fn join(self: *Replication, table: *const wire.change.Table) Step {
    for (self.links()) |*link| {
        if (!link.is_of(table)) continue;
        return if (link.join(table)) .go_on else self.refuse(.type_mismatch, link.table.full_name);
    }
    return self.refuse(.unlisted_table, name_of(self, table));
}

/// The name of a table that the program does not list.
fn name_of(self: *Replication, table: *const wire.change.Table) []const u8 {
    // The server can lie about the length.
    const schema = server_error.whole_characters(table.schema, limits.name_bytes_max);
    const name = server_error.whole_characters(table.name, limits.name_bytes_max);
    return std.fmt.bufPrint(&self.table_name, "{s}.{s}", .{ schema, name }) catch unreachable;
}

fn change_of(self: *const Replication, kind: Change.Kind, table: u32, new: ?Tuple, old: ?wire.change.Old) Error!Change {
    // The program knows the tables, and it checks the ids and the counts.
    if (self.purpose == .any_table) return .{ .kind = kind, .internal = .{ .table_id = table, .new = new, .old = old } };
    const link = link_of(self.links(), table) orelse return error.Malformed;
    if (new) |*tuple| if (tuple.column_count != link.column_count) return error.Malformed;
    if (old) |*before| if (before.tuple.column_count != link.column_count) return error.Malformed;
    return .{ .kind = kind, .internal = .{ .links = self.links(), .link = link, .table_id = table, .new = new, .old = old } };
}

fn are_joined(self: *const Replication, truncate: *const Truncate) bool {
    for (0..truncate.table_count) |index| {
        if (link_of(self.links(), truncate.table(index)) == null) return false;
    }
    return true;
}

fn link_of(links: []const TableLink, table: u32) ?*const TableLink {
    for (links) |*link| if (link.id == table) return link;
    return null;
}

// Tests.

const testing = std.testing;
const Items = value.Replicated("items", struct { id: i64 }, struct { id: i64 });
const place_text = "\x00\x00\x00\x00\x00\x00\x00\x09";
const begin_text = "B" ++ place_text ++ "\x00" ** @sizeOf(i64) ++ "\x00\x00\x00\x01";
/// The start of a message with a change: where it is, how far the server is, and its clock.
const log_data = "w" ++ place_text ++ place_text ++ place_text;
const items_text = "R\x00\x00\x00\x07public\x00items\x00d\x00\x01\x01id\x00\x00\x00\x00\x14\xff\xff\xff\xff";
const id = "b\x00\x00\x00\x08" ++ place_text;
const insert_text = "I\x00\x00\x00\x07N\x00\x01" ++ id;
const buffer_bytes: usize = 512;

const Fixture = struct {
    replication: Replication = undefined,
    places: [TableLink.columns_len(&Items.table)]u16 = undefined,
    links: [1]TableLink = undefined,

    fn init(self: *Fixture) void {
        self.links[0] = .{ .table = &Items.table, .columns = &self.places };
        self.replication = .init(&.{ .slot = "s", .publication = "p", .purpose = .{ .listed_tables = &self.links } });
    }

    fn start(self: *Fixture) !void {
        self.replication.begin();
        self.replication.stage = .streaming;
        try testing.expectEqual(.change, try self.take(begin_text));
    }

    fn take(self: *Fixture, data: []const u8) Error!Step {
        var buffer: [buffer_bytes]u8 = undefined;
        return receive(&self.replication, std.fmt.bufPrint(&buffer, log_data ++ "{s}", .{data}) catch unreachable);
    }
};

test "a change comes in a transaction, and a transaction in no other one" {
    var fixture: Fixture = .{};
    fixture.init();
    fixture.replication.begin();
    try testing.expectError(error.Malformed, fixture.take(begin_text));
    fixture.replication.stage = .streaming;
    try testing.expectError(error.Malformed, fixture.take(items_text));
    try testing.expectEqual(.change, try fixture.take(begin_text));
    try testing.expectError(error.Malformed, fixture.take(begin_text));
    try testing.expectEqual(.go_on, try fixture.take(items_text));
    try testing.expectEqual(.change, try fixture.take(insert_text));
}

test "a change is of a table that this session described, and has its columns" {
    var fixture: Fixture = .{};
    fixture.init();
    try fixture.start();
    try testing.expectError(error.Malformed, fixture.take(insert_text));
    try testing.expectEqual(.go_on, try fixture.take(items_text));
    for ([_][]const u8{ insert_text, "D\x00\x00\x00\x07K\x00\x01" ++ id, "T\x00\x00\x00\x01\x00\x00\x00\x00\x07" }) |change| {
        try testing.expectEqual(.change, try fixture.take(change));
    }
    for ([_][]const u8{
        "I\x00\x00\x00\x07N\x00\x02" ++ id ++ id,
        "D\x00\x00\x00\x07K\x00\x02" ++ id ++ id,
        "I\x00\x00\x00\x08N\x00\x01" ++ id,
        "T\x00\x00\x00\x02\x00\x00\x00\x00\x07\x00\x00\x00\x08",
        "T\x00\x00\x00\x00\x00",
    }) |change| try testing.expectError(error.Malformed, fixture.take(change));
    // The next server can give another table this number.
    try fixture.start();
    try testing.expectError(error.Malformed, fixture.take(insert_text));
}

test "the name of a table that the program does not list has a limit" {
    var fixture: Fixture = .{};
    fixture.init();
    try fixture.start();
    const longest = "a" ** limits.name_bytes_max;
    try testing.expectEqual(.refused, try fixture.take("R\x00\x00\x00\x07" ++ longest ++ "b\x00" ++ longest ++ "é\x00d\x00\x00"));
    try testing.expectEqualStrings(longest ++ "." ++ longest, fixture.replication.refusal.?.table.?);
}
