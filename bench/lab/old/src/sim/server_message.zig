//! Writes the messages that a server sends (docs/specs/protocol.sgml, "Message Formats"). `wire` reads
//! them, and this writer is apart from it, so that each one checks the other.
const std = @import("std");
const core = @import("core");
const constants = @import("constants.zig");
const script = @import("script.zig");
const Writer = core.Writer;

pub const Error = Writer.StringError;

/// The state of the transaction in "ReadyForQuery".
pub const Status = enum(u8) { idle = 'I', in_transaction = 'T', failed = 'E' };

/// Starts a message and gives the place of its length.
fn begin(writer: *Writer, tag: u8) Error!usize {
    try writer.int(u8, tag);
    const length_index = writer.index;
    try writer.int(i32, 0);
    return length_index;
}

fn end(writer: *Writer, length_index: usize) void {
    writer.overwrite_int(i32, length_index, @intCast(writer.index - length_index));
}

/// A message with no fields, such as "BindComplete".
pub fn empty(writer: *Writer, tag: u8) Error!void {
    end(writer, try begin(writer, tag));
}

pub fn authentication_ok(writer: *Writer) Error!void {
    const message = try begin(writer, 'R');
    try writer.int(u32, 0);
    end(writer, message);
}

/// Any other "Authentication*" message: its number, and then its own bytes.
pub fn authentication(writer: *Writer, kind: u32, data: []const u8) Error!void {
    const message = try begin(writer, 'R');
    try writer.int(u32, kind);
    try writer.put(data);
    end(writer, message);
}

pub fn negotiate_protocol_version(writer: *Writer, version: u32) Error!void {
    const message = try begin(writer, 'v');
    try writer.int(u32, version);
    try writer.int(u32, 0);
    end(writer, message);
}

pub fn parameter_status(writer: *Writer, name: []const u8, value: []const u8) Error!void {
    const message = try begin(writer, 'S');
    try writer.string(name);
    try writer.string(value);
    end(writer, message);
}

pub fn backend_key_data(writer: *Writer, process_id: u32, secret: []const u8) Error!void {
    const message = try begin(writer, 'K');
    try writer.int(u32, process_id);
    try writer.put(secret);
    end(writer, message);
}

pub fn ready_for_query(writer: *Writer, status: Status) Error!void {
    const message = try begin(writer, 'Z');
    try writer.int(u8, @intFromEnum(status));
    end(writer, message);
}

pub fn parameter_description(writer: *Writer, type_ids: []const u32) Error!void {
    const message = try begin(writer, 't');
    try writer.int(u16, @intCast(type_ids.len));
    for (type_ids) |type_id| try writer.int(u32, type_id);
    end(writer, message);
}

/// A description of a prepared statement. No format is chosen yet, so each column says text.
pub fn row_description(writer: *Writer, columns: []const script.Column) Error!void {
    const message = try begin(writer, 'T');
    try writer.int(u16, @intCast(columns.len));
    for (columns) |column| {
        try writer.string(column.name);
        try writer.int(u32, 0);
        try writer.int(u16, 0);
        try writer.int(u32, column.type_id);
        try writer.int(i16, -1);
        try writer.int(i32, -1);
        try writer.int(u16, 0);
    }
    end(writer, message);
}

pub fn data_row(writer: *Writer, values: []const ?[]const u8) Error!void {
    const message = try begin(writer, 'D');
    try writer.int(u16, @intCast(values.len));
    for (values) |value| {
        if (value) |bytes| try writer.value(bytes) else try writer.null_value();
    }
    end(writer, message);
}

pub fn notification_response(writer: *Writer, process_id: u32, channel: []const u8, payload: []const u8) Error!void {
    const message = try begin(writer, 'A');
    try writer.int(u32, process_id);
    try writer.string(channel);
    try writer.string(payload);
    end(writer, message);
}

pub fn command_complete(writer: *Writer, tag: []const u8) Error!void {
    const message = try begin(writer, 'C');
    try writer.string(tag);
    end(writer, message);
}

/// The start of a COPY, whose format is that of each column too.
pub fn copy_response(writer: *Writer, tag: u8, columns: usize, is_binary: bool) Error!void {
    const message = try begin(writer, tag);
    try writer.int(u8, @intFromBool(is_binary));
    try writer.int(u16, @intCast(columns));
    for (0..columns) |_| try writer.int(u16, @intFromBool(is_binary));
    end(writer, message);
}

pub fn copy_data(writer: *Writer, data: []const u8) Error!void {
    const message = try begin(writer, 'd');
    try writer.put(data);
    end(writer, message);
}

/// "ErrorResponse", or "NoticeResponse" for a warning.
pub fn report(writer: *Writer, item: *const script.Report) Error!void {
    const severity, const tag: u8 = switch (item.severity) {
        .warning => .{ "WARNING", 'N' },
        .@"error" => .{ "ERROR", 'E' },
        .fatal => .{ "FATAL", 'E' },
    };
    const message = try begin(writer, tag);
    const fields = [_]struct { u8, ?[]const u8 }{
        .{ 'S', severity },
        .{ 'V', severity },
        .{ 'C', item.code },
        .{ 'M', item.message },
        .{ 'D', item.detail },
        .{ 'n', item.constraint },
    };
    for (fields) |field| {
        const text = field[1] orelse continue;
        try writer.int(u8, field[0]);
        try writer.string(text);
    }
    try writer.int(u8, 0);
    end(writer, message);
}

// Tests. `wire` reads each message.

const testing = std.testing;
const wire = @import("wire");
const longest_bytes: usize = 256;

fn write_and_read(buffer: []u8, write: anytype, arguments: anytype) !wire.Message {
    var writer = Writer.init(buffer);
    try @call(.auto, write, .{&writer} ++ arguments);
    const frame = (try wire.frame.next(writer.written(), longest_bytes)).frame;
    try testing.expectEqual(writer.written().len, frame.bytes());
    return wire.Message.parse(&frame);
}

test "wire reads each message of the start" {
    var buffer: [longest_bytes]u8 = undefined;
    try testing.expectEqual(wire.authentication.Authentication.ok, (try write_and_read(&buffer, authentication_ok, .{})).authentication);
    const negotiation = (try write_and_read(&buffer, negotiate_protocol_version, .{constants.protocol_3_0})).negotiate_protocol_version;
    try testing.expectEqual(constants.protocol_3_0, negotiation.version);
    const setting = (try write_and_read(&buffer, parameter_status, .{ "client_encoding", "UTF8" })).parameter_status;
    try testing.expectEqualStrings("UTF8", setting.value);
    const key = (try write_and_read(&buffer, backend_key_data, .{ 7, "1234" })).backend_key_data;
    try testing.expectEqualStrings("1234", key.secret);
    inline for (.{ .{ Status.idle, .idle }, .{ Status.in_transaction, .in_transaction }, .{ Status.failed, .failed } }) |pair| {
        try testing.expectEqual(@as(wire.session.TransactionStatus, pair[1]), (try write_and_read(&buffer, ready_for_query, .{pair[0]})).ready_for_query);
    }
}

test "wire reads each message of a statement" {
    var buffer: [longest_bytes]u8 = undefined;
    const parameters = (try write_and_read(&buffer, parameter_description, .{&[_]u32{ 20, 25 }})).parameter_description;
    try testing.expectEqual(@as(u32, 25), parameters.type_id(1));
    var columns = (try write_and_read(&buffer, row_description, .{&[_]script.Column{.{ .name = "id", .type_id = 20 }}})).row_description.columns();
    try testing.expectEqual(@as(u32, 20), columns.take().type_id);
    var values = (try write_and_read(&buffer, data_row, .{&[_]?[]const u8{ "ab", null }})).data_row.columns();
    try testing.expectEqualStrings("ab", values.take().?);
    try testing.expectEqual(@as(?[]const u8, null), values.take());
    try testing.expectEqual(@as(u64, 2), (try write_and_read(&buffer, command_complete, .{"INSERT 0 2"})).command_complete.rows);
    const copy = (try write_and_read(&buffer, copy_response, .{ 'G', 2, true })).copy_in_response;
    try testing.expect(copy.column_count == 2 and copy.format == .binary);
    const failure: script.Report = .{ .code = "23505", .message = "again", .detail = "a", .constraint = "item_pkey" };
    const read = (try write_and_read(&buffer, report, .{&failure})).error_response;
    try testing.expectEqual(core.SqlState.unique_violation, read.state);
    try testing.expectEqualStrings("item_pkey", read.constraint.?);
    const warning: script.Report = .{ .severity = .warning, .code = "01000", .message = "a warning" };
    try testing.expectEqualStrings("a warning", (try write_and_read(&buffer, report, .{&warning})).notice_response.message);
}
