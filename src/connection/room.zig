//! The data that a program gives to a COPY (docs/design.md §4, "COPY"). It goes straight into the output of the
//! connection, so each row is copied once.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const value = @import("value");
const wire = @import("wire");
const binary_header = wire.copy.binary_header;
const binary_trailer = wire.copy.binary_trailer;

/// "CopyDone" and "Sync" have no body.
const copy_done_bytes: usize = wire.constants.header_bytes;
const sync_bytes: usize = wire.constants.header_bytes;
/// What the end of the data needs, with the end of the binary format.
const end_bytes: usize = binary_trailer.len + copy_done_bytes + sync_bytes;
/// What a room needs beside the rows.
pub const overhead_bytes: usize = wire.constants.header_bytes + binary_header.len + end_bytes;

pub const Error = error{
    /// The rows are of another load, or the COPY takes bytes and no rows, or rows and no bytes.
    WrongStatement,
    /// The row is longer than the connection can hold. The load can go on without it.
    RowTooLarge,
    /// The program has ended or stopped its data, or the connection is gone. The final event says more.
    DataEnded,
    InvalidUtf8,
    /// PostgreSQL's type cannot hold the value of a column. The load can go on without the row.
    TimestampOutOfRange,
    DateOutOfRange,
    TimeOutOfRange,
    NumericOutOfRange,
    InetPrefixTooLong,
};

pub const Room = struct {
    /// For trompa alone.
    internal: struct {
        phase: enum {
            /// No COPY waits for data.
            none,
            /// The program gets the room once the socket has taken all that came before.
            due,
            /// The program has the room.
            open,
            /// The program has the room, and has ended its data.
            finished,
            /// The program has no data now, and it says when it has more.
            paused,
        } = .none,
        /// The query that describes the columns of a load. Null for a COPY of bytes.
        check: ?*const value.Description = null,
        /// Whether the server has the start of the binary format.
        has_header: bool = false,
        writer: core.Writer = undefined,
        message: wire.client.Open = undefined,
        /// The place of the first row of this room.
        start: usize = 0,
        /// The room that the rows must leave.
        reserved_bytes: usize = 0,
    } = .{},

    /// Puts a row of the load `S`. False says that this room has no place for it, and the next one has.
    pub fn put(self: *Room, comptime S: type, row: S.Row) Error!bool {
        if (self.internal.phase != .open) return error.DataEnded;
        const check = self.internal.check orelse return error.WrongStatement;
        if (check != &S.check) return error.WrongStatement;
        const writer = &self.internal.writer;
        S.write_row(writer, &row) catch |err| switch (err) {
            error.NoSpaceLeft => return if (self.is_empty()) error.RowTooLarge else false,
            else => |other| return other,
        };
        return true;
    }

    /// Puts bytes of the data, as many as this room has place for, and returns their count. They need no relation to
    /// the rows.
    pub fn write(self: *Room, bytes: []const u8) Error!usize {
        if (self.internal.phase != .open) return error.DataEnded;
        if (self.internal.check != null) return error.WrongStatement;
        const writer = &self.internal.writer;
        const count = @min(bytes.len, writer.buffer.len - writer.index);
        writer.put(bytes[0..count]) catch unreachable;
        return count;
    }

    /// The data ends here, so the server can check it and keep it.
    pub fn finish(self: *Room) void {
        if (self.internal.phase == .open) self.internal.phase = .finished;
    }

    /// Whether the program has the room.
    pub fn is_given(self: *const Room) bool {
        return self.internal.phase == .open or self.internal.phase == .finished;
    }

    /// Whether the program put nothing in it.
    pub fn is_empty(self: *const Room) bool {
        assert(self.is_given());
        return self.internal.writer.index == self.internal.start;
    }

    /// A COPY waits for its data.
    pub fn expect(self: *Room, check: ?*const value.Description) void {
        assert(self.internal.phase == .none);
        self.internal = .{ .phase = .due, .check = check };
    }

    /// Starts a message with the data. The writer is that of an output that is empty.
    pub fn open(self: *Room, writer: *const core.Writer) void {
        const room = &self.internal;
        assert(room.phase == .due);
        assert(writer.buffer.len - writer.index > overhead_bytes);
        room.writer = writer.*;
        room.message = wire.client.Open.begin(&room.writer, .copy_data) catch unreachable;
        // Each room of a load leaves the bytes of the header. So a row that is too long is so in each room.
        const is_header_due = room.check != null and !room.has_header;
        if (is_header_due) room.writer.put(binary_header) catch unreachable;
        room.reserved_bytes = end_bytes + if (is_header_due) 0 else binary_header.len;
        room.writer.buffer.len -= room.reserved_bytes;
        room.start = room.writer.index;
        room.phase = .open;
    }

    /// Ends the message with the data, and the data itself when the program did. The writer then holds what goes out.
    pub fn close(self: *Room, waits: bool) *const core.Writer {
        const room = &self.internal;
        const is_finished = room.phase == .finished;
        const has_message = !self.is_empty() or (is_finished and room.check != null);
        room.writer.buffer.len += room.reserved_bytes;
        if (is_finished and room.check != null) room.writer.put(binary_trailer) catch unreachable;
        if (has_message) room.message.end() else room.message.discard();
        room.has_header = room.has_header or has_message;
        if (is_finished) put_end(&room.writer);
        room.phase = if (is_finished) .none else if (waits) .paused else .due;
        return &room.writer;
    }

    fn put_end(writer: *core.Writer) void {
        wire.client.copy_done(writer) catch unreachable;
        wire.client.sync(writer) catch unreachable;
    }

    /// The program has data again.
    pub fn go_on(self: *Room) void {
        if (self.internal.phase == .paused) self.internal.phase = .due;
    }

    /// No COPY waits for data any more. What the program put in the room does not go out.
    pub fn end(self: *Room) void {
        self.internal.phase = .none;
    }
};

// Tests.

const testing = std.testing;
const LoadNumbers = value.Load("numbers", struct { number: i64 });
const LoadOthers = value.Load("numbers", struct { number: i32 });
const row_bytes: usize = 14;
const row_7 = "\x00\x01\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x07";
const ends = "c\x00\x00\x00\x04" ++ "S\x00\x00\x00\x04";
/// A room of the tests has a place for so many rows.
const rows_count: usize = 2;
const buffer_bytes: usize = overhead_bytes + rows_count * row_bytes;

test "the header comes before the first row, and the trailer behind the last one" {
    var buffer: [buffer_bytes]u8 = undefined;
    var room: Room = .{};
    room.expect(&LoadNumbers.check);
    room.open(&.init(&buffer));
    try testing.expectError(error.WrongStatement, room.put(LoadOthers, .{ .number = 7 }));
    try testing.expectError(error.WrongStatement, room.write("7"));
    try testing.expect(try room.put(LoadNumbers, .{ .number = 7 }));
    try testing.expect(try room.put(LoadNumbers, .{ .number = 7 }));
    try testing.expect(!try room.put(LoadNumbers, .{ .number = 7 }));
    try testing.expectEqualSlices(u8, "d\x00\x00\x00\x33" ++ binary_header ++ row_7 ++ row_7, room.close(false).written());
    room.open(&.init(&buffer));
    try testing.expect(try room.put(LoadNumbers, .{ .number = 7 }));
    room.finish();
    try testing.expectError(error.DataEnded, room.put(LoadNumbers, .{ .number = 7 }));
    try testing.expectEqualSlices(u8, "d\x00\x00\x00\x14" ++ row_7 ++ binary_trailer ++ ends, room.close(false).written());
    try testing.expectError(error.DataEnded, room.put(LoadNumbers, .{ .number = 7 }));
}

test "a load with no row is whole, and a room with nothing sends nothing" {
    var buffer: [buffer_bytes]u8 = undefined;
    var room: Room = .{};
    room.expect(&LoadNumbers.check);
    room.open(&.init(&buffer));
    try testing.expectEqualStrings("", room.close(true).written());
    room.go_on();
    room.open(&.init(&buffer));
    room.finish();
    try testing.expectEqualSlices(u8, "d\x00\x00\x00\x19" ++ binary_header ++ binary_trailer ++ ends, room.close(false).written());
}

test "a row that is too long for one room is too long for each" {
    var buffer: [overhead_bytes + row_bytes - 1]u8 = undefined;
    var room: Room = .{};
    room.expect(&LoadNumbers.check);
    for (0..2) |_| {
        room.open(&.init(&buffer));
        try testing.expectError(error.RowTooLarge, room.put(LoadNumbers, .{ .number = 7 }));
        room.internal.has_header = true;
        _ = room.close(false);
    }
}

test "bytes go out as they come, in as many parts as the rooms need" {
    var buffer: [overhead_bytes + 4]u8 = undefined;
    var room: Room = .{};
    room.expect(null);
    room.open(&.init(&buffer));
    try testing.expectError(error.WrongStatement, room.put(LoadNumbers, .{ .number = 7 }));
    try testing.expectEqual(4, try room.write("1\ta\n2\tb"));
    try testing.expectEqual(0, try room.write("2"));
    try testing.expectEqualStrings("d\x00\x00\x00\x081\ta\n", room.close(false).written());
    room.open(&.init(&buffer));
    room.finish();
    try testing.expectEqualStrings(ends, room.close(false).written());
}
