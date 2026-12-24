//! The writer that a program gets to give its data to a COPY (docs/design.md §4, "COPY"). It writes straight into the
//! output of the connection, so each row is copied once.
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
/// What the messages need beside the rows.
pub const overhead_bytes: usize = wire.constants.header_bytes + binary_header.len + end_bytes;

pub const Error = error{
    /// The rows are of another load, or the COPY takes bytes and no rows, or rows and no bytes.
    WrongStatement,
    /// The row is longer than an empty send buffer. The load can go on without it.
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
    VectorTooLong,
};

/// Writes into the free space of the connection's send buffer, whose size is `output_bytes` of the pool's options. The
/// program has it from one `copy_writable` event until the next `take`. Then the data goes to the server.
pub const CopyWriter = struct {
    /// For trompa alone.
    internal: State = .{},

    /// Writes a row of the load `S`, whole or not at all. False says that the space left is too small for it. Put the
    /// same row again at the next `copy_writable` event.
    pub fn put(self: *CopyWriter, comptime S: type, row: S.Row) Error!bool {
        const state = &self.internal;
        if (state.phase != .open) return error.DataEnded;
        const check = state.check orelse return error.WrongStatement;
        if (check != &S.check) return error.WrongStatement;
        S.write_row(&state.writer, &row) catch |err| switch (err) {
            error.NoSpaceLeft => return if (state.is_empty()) error.RowTooLarge else false,
            else => |other| return other,
        };
        return true;
    }

    /// Writes as many of the bytes as the space left can hold, and returns their count. They need no relation to the
    /// rows.
    pub fn write(self: *CopyWriter, bytes: []const u8) Error!usize {
        const state = &self.internal;
        if (state.phase != .open) return error.DataEnded;
        if (state.check != null) return error.WrongStatement;
        const count = @min(bytes.len, state.writer.buffer.len - state.writer.index);
        state.writer.put(bytes[0..count]) catch unreachable;
        return count;
    }

    /// The data ends here, so the server can check it and keep it.
    pub fn finish(self: *CopyWriter) void {
        if (self.internal.phase == .open) self.internal.phase = .finished;
    }
};

const State = struct {
    phase: enum {
        /// No COPY waits for data.
        none,
        /// The program gets the writer once the socket has taken all that came before.
        due,
        /// The program has the writer.
        open,
        /// The program has the writer, and has ended its data.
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
    /// Where the first row of this message starts.
    start: usize = 0,
    /// The space that the rows must leave.
    reserved_bytes: usize = 0,

    /// Whether the program has the writer.
    pub fn is_given(self: *const State) bool {
        return self.phase == .open or self.phase == .finished;
    }

    /// Whether the program wrote nothing.
    pub fn is_empty(self: *const State) bool {
        assert(self.is_given());
        return self.writer.index == self.start;
    }

    /// A COPY waits for its data.
    pub fn expect(self: *State, check: ?*const value.Description) void {
        assert(self.phase == .none);
        self.* = .{ .phase = .due, .check = check };
    }

    /// Starts a message with the data. The writer is that of an output that is empty.
    pub fn open(self: *State, writer: *const core.Writer) void {
        assert(self.phase == .due);
        assert(writer.buffer.len - writer.index > overhead_bytes);
        self.writer = writer.*;
        self.message = wire.client.Open.begin(&self.writer, .copy_data) catch unreachable;
        // Each message of a load leaves the bytes of the header. So a row that is too long is so in each message.
        const is_header_due = self.check != null and !self.has_header;
        if (is_header_due) self.writer.put(binary_header) catch unreachable;
        self.reserved_bytes = end_bytes + if (is_header_due) 0 else binary_header.len;
        self.writer.buffer.len -= self.reserved_bytes;
        self.start = self.writer.index;
        self.phase = .open;
    }

    /// Ends the message with the data, and the data itself when the program did. The writer then holds what goes out.
    pub fn close(self: *State, waits: bool) *const core.Writer {
        const is_finished = self.phase == .finished;
        const has_message = !self.is_empty() or (is_finished and self.check != null);
        self.writer.buffer.len += self.reserved_bytes;
        if (is_finished and self.check != null) self.writer.put(binary_trailer) catch unreachable;
        if (has_message) self.message.end() else self.message.discard();
        self.has_header = self.has_header or has_message;
        if (is_finished) put_end(&self.writer);
        self.phase = if (is_finished) .none else if (waits) .paused else .due;
        return &self.writer;
    }

    fn put_end(writer: *core.Writer) void {
        wire.client.copy_done(writer) catch unreachable;
        wire.client.sync(writer) catch unreachable;
    }

    /// The program has data again.
    pub fn go_on(self: *State) void {
        if (self.phase == .paused) self.phase = .due;
    }

    /// No COPY waits for data any more. What the program wrote since the last event does not go out.
    pub fn end(self: *State) void {
        self.phase = .none;
    }
};

// Tests.

const testing = std.testing;
const LoadNumbers = value.Load("numbers", struct { number: i64 });
const LoadOthers = value.Load("numbers", struct { number: i32 });
const row_bytes: usize = 14;
const row_7 = "\x00\x01\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x07";
const ends = "c\x00\x00\x00\x04" ++ "S\x00\x00\x00\x04";
/// The buffer of the tests holds so many rows.
const rows_count: usize = 2;
const buffer_bytes: usize = overhead_bytes + rows_count * row_bytes;

test "the header comes before the first row, and the trailer behind the last one" {
    var buffer: [buffer_bytes]u8 = undefined;
    var writer: CopyWriter = .{};
    writer.internal.expect(&LoadNumbers.check);
    writer.internal.open(&.init(&buffer));
    try testing.expectError(error.WrongStatement, writer.put(LoadOthers, .{ .number = 7 }));
    try testing.expectError(error.WrongStatement, writer.write("7"));
    try testing.expect(try writer.put(LoadNumbers, .{ .number = 7 }));
    try testing.expect(try writer.put(LoadNumbers, .{ .number = 7 }));
    try testing.expect(!try writer.put(LoadNumbers, .{ .number = 7 }));
    try testing.expectEqualSlices(u8, "d\x00\x00\x00\x33" ++ binary_header ++ row_7 ++ row_7, writer.internal.close(false).written());
    writer.internal.open(&.init(&buffer));
    try testing.expect(try writer.put(LoadNumbers, .{ .number = 7 }));
    writer.finish();
    try testing.expectError(error.DataEnded, writer.put(LoadNumbers, .{ .number = 7 }));
    try testing.expectEqualSlices(u8, "d\x00\x00\x00\x14" ++ row_7 ++ binary_trailer ++ ends, writer.internal.close(false).written());
    try testing.expectError(error.DataEnded, writer.put(LoadNumbers, .{ .number = 7 }));
}

test "a load with no row is whole, and a writer with nothing sends nothing" {
    var buffer: [buffer_bytes]u8 = undefined;
    var writer: CopyWriter = .{};
    writer.internal.expect(&LoadNumbers.check);
    writer.internal.open(&.init(&buffer));
    try testing.expectEqualStrings("", writer.internal.close(true).written());
    writer.internal.go_on();
    writer.internal.open(&.init(&buffer));
    writer.finish();
    try testing.expectEqualSlices(u8, "d\x00\x00\x00\x19" ++ binary_header ++ binary_trailer ++ ends, writer.internal.close(false).written());
}

test "a row that is too long for one buffer is too long for each" {
    var buffer: [overhead_bytes + row_bytes - 1]u8 = undefined;
    var writer: CopyWriter = .{};
    writer.internal.expect(&LoadNumbers.check);
    for (0..2) |_| {
        writer.internal.open(&.init(&buffer));
        try testing.expectError(error.RowTooLarge, writer.put(LoadNumbers, .{ .number = 7 }));
        writer.internal.has_header = true;
        _ = writer.internal.close(false);
    }
}

test "bytes go out as they come, in as many parts as the buffer needs" {
    var buffer: [overhead_bytes + 4]u8 = undefined;
    var writer: CopyWriter = .{};
    writer.internal.expect(null);
    writer.internal.open(&.init(&buffer));
    try testing.expectError(error.WrongStatement, writer.put(LoadNumbers, .{ .number = 7 }));
    try testing.expectEqual(4, try writer.write("1\ta\n2\tb"));
    try testing.expectEqual(0, try writer.write("2"));
    try testing.expectEqualStrings("d\x00\x00\x00\x081\ta\n", writer.internal.close(false).written());
    writer.internal.open(&.init(&buffer));
    writer.finish();
    try testing.expectEqualStrings(ends, writer.internal.close(false).written());
}
