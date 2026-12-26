//! An error or a warning of the server, kept after the message that held it (docs/design.md §4, "Errors").
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const wire = @import("wire");
const limits = @import("limits.zig");

/// What the program reads. Each text is valid as long as the event that holds it. `message` and `detail`
/// can hold values from the table, so a program must take care before it logs them.
pub const ServerError = struct {
    sqlstate: core.SqlState,
    message: []const u8,
    detail: ?[]const u8,
    hint: ?[]const u8,
    schema: ?[]const u8,
    table: ?[]const u8,
    column: ?[]const u8,
    data_type: ?[]const u8,
    constraint: ?[]const u8,
    /// Whether a text was longer than its limit, so that its end is not here.
    is_cut: bool,

    pub fn is_constraint(self: *const ServerError, name: []const u8) bool {
        const constraint = self.constraint orelse return false;
        return std.mem.eql(u8, constraint, name);
    }
};

/// The fields that hold a text. Each has the name of its field in `wire.report.Report`.
const Field = enum { message, detail, hint, schema, table, column, data_type, constraint };
const fields_count = @typeInfo(Field).@"enum".fields.len;

/// The memory for the texts of one error.
pub const StoredError = struct {
    sqlstate: core.SqlState = undefined,
    texts: [fields_count][limits.error_field_bytes_max]u8 = undefined,
    lengths: [fields_count]?u16 = @splat(null),
    is_cut: bool = false,
    /// What `store_view` gave last.
    stored_view: ServerError = undefined,

    pub fn store(self: *StoredError, report: *const wire.report.Report) void {
        self.sqlstate = report.state;
        self.is_cut = false;
        inline for (@typeInfo(Field).@"enum".fields) |field| {
            const text: ?[]const u8 = @field(report, field.name);
            self.lengths[field.value] = if (text) |bytes| self.copy(field.value, bytes) else null;
        }
    }

    pub fn view(self: *const StoredError) ServerError {
        var found: ServerError = undefined;
        found.sqlstate = self.sqlstate;
        found.is_cut = self.is_cut;
        inline for (@typeInfo(Field).@"enum".fields) |field| {
            const text: ?[]const u8 = if (self.lengths[field.value]) |length| self.texts[field.value][0..length] else null;
            @field(found, field.name) = if (@FieldType(ServerError, field.name) == []const u8) text orelse "" else text;
        }
        return found;
    }

    /// The same for an event, which holds the address alone: few events have an error, and each one is copied.
    pub fn store_view(self: *StoredError) *const ServerError {
        self.stored_view = self.view();
        return &self.stored_view;
    }

    fn copy(self: *StoredError, field: usize, bytes: []const u8) u16 {
        const kept = whole_characters(bytes, limits.error_field_bytes_max);
        if (kept.len < bytes.len) self.is_cut = true;
        @memcpy(self.texts[field][0..kept.len], kept);
        return @intCast(kept.len);
    }
};

/// The start of `text`, of `bytes_max` at most, which does not end inside a character of UTF-8.
pub fn whole_characters(text: []const u8, bytes_max: usize) []const u8 {
    if (text.len <= bytes_max) return text;
    var end = bytes_max;
    // A character has three bytes after its first at most. More of them are no UTF-8, and are cut as bytes.
    for (0..limits.continuation_bytes_max) |_| {
        if (text[end] & continuation_mask != continuation) break;
        end -= 1;
    } else end = bytes_max;
    assert(end <= bytes_max);
    return text[0..end];
}

const continuation_mask: u8 = 0b1100_0000;
const continuation: u8 = 0b1000_0000;

// Tests.

const testing = std.testing;

fn report_of(message: []const u8) wire.report.Report {
    return .{
        .severity = .failure,
        .state = .unique_violation,
        .message = message,
        .detail = null,
        .hint = null,
        .schema = "public",
        .table = null,
        .column = null,
        .data_type = null,
        .constraint = "item_pkey",
    };
}

test "an error keeps its texts after the message is gone" {
    var message = "twice".*;
    var stored: StoredError = .{};
    stored.store(&report_of(&message));
    message = "other".*;
    const found = stored.view();
    try testing.expectEqual(core.SqlState.unique_violation, found.sqlstate);
    try testing.expectEqualStrings("twice", found.message);
    try testing.expectEqualStrings("public", found.schema.?);
    try testing.expectEqual(null, found.detail);
    try testing.expect(found.is_constraint("item_pkey"));
    try testing.expect(!found.is_constraint("item"));
    try testing.expect(!found.is_cut);
}

test "a text that is too long is cut between two characters" {
    const at_limit = "a" ** limits.error_field_bytes_max;
    var stored: StoredError = .{};
    stored.store(&report_of(at_limit));
    try testing.expect(!stored.view().is_cut);
    // The last character has two bytes, and the limit lies between them.
    stored.store(&report_of(at_limit[1..] ++ "é"));
    try testing.expect(stored.view().is_cut);
    try testing.expectEqualStrings(at_limit[1..], stored.view().message);
    stored.store(&report_of("\x80" ** (limits.error_field_bytes_max + 1)));
    try testing.expectEqual(limits.error_field_bytes_max, stored.view().message.len);
}
