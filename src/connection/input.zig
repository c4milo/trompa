//! The bytes that came from the socket (docs/design.md §12). The messages that are not read lie first. With
//! TLS, the records that are not open lie behind them.
const std = @import("std");
const assert = std.debug.assert;
const tls = @import("tls");
const wire = @import("wire");

pub const Input = struct {
    buffer: []u8,
    /// The messages are `buffer[start..end]`.
    start: usize = 0,
    end: usize = 0,
    /// The records are `buffer[records_start..records_end]`.
    records_start: usize = 0,
    records_end: usize = 0,
    channel: Channel = .cleartext,
    /// Nothing more comes from the socket.
    is_ended: bool = false,

    /// What the next bytes of the socket are.
    pub const Channel = enum {
        cleartext,
        /// The one byte that answers the request for TLS. What follows it belongs to TLS, so it is not read
        /// yet (CVE-2021-23222).
        answer,
        tls,
    };

    pub fn init(buffer: []u8) Input {
        assert(buffer.len > wire.constants.header_bytes);
        assert(buffer.len <= wire.limits.message_length_max);
        return .{ .buffer = buffer };
    }

    pub fn messages(self: *const Input) []const u8 {
        assert(self.start <= self.end);
        return self.buffer[self.start..self.end];
    }

    /// Whether no byte waits, and the stream has not ended.
    pub fn is_quiet(self: *const Input) bool {
        return self.start == self.end and self.records_start == self.records_end and !self.is_ended;
    }

    pub fn records(self: *Input) []u8 {
        assert(self.end <= self.records_start or self.records_start == self.records_end);
        return self.buffer[self.records_start..self.records_end];
    }

    /// The longest body of a message that is kept whole. With TLS, a record must have space behind the part of
    /// the message that has come.
    pub fn body_bytes_max(self: *const Input) usize {
        const record_bytes = if (self.channel == .cleartext) 0 else tls.limits.record_bytes_max;
        assert(self.buffer.len > record_bytes + wire.constants.header_bytes);
        return self.buffer.len - record_bytes - wire.constants.header_bytes;
    }

    /// Moves what is left to the start, and gives the free space behind it.
    pub fn free_space(self: *Input) []u8 {
        if (self.start == self.end and self.records_start == self.records_end) {
            self.start = 0;
            self.end = 0;
            self.records_start = 0;
            self.records_end = 0;
        } else {
            self.move_to_start();
        }
        const left = self.buffer[self.records_end..];
        return if (self.channel == .answer) left[0..1] else left;
    }

    noinline fn move_to_start(self: *Input) void {
        const messages_left = self.end - self.start;
        const records_left = self.records_end - self.records_start;
        std.mem.copyForwards(u8, self.buffer[0..messages_left], self.buffer[self.start..self.end]);
        std.mem.copyForwards(u8, self.buffer[messages_left..][0..records_left], self.buffer[self.records_start..self.records_end]);
        self.start = 0;
        self.end = messages_left;
        self.records_start = messages_left;
        self.records_end = messages_left + records_left;
    }

    /// The first `count` bytes of the last `free_space` have come.
    pub fn received(self: *Input, count: usize) void {
        assert(!self.is_ended);
        assert(count <= self.buffer.len - self.records_end);
        assert(self.channel != .answer or count <= 1);
        self.records_end += count;
        if (self.channel == .tls) return;
        assert(self.end == self.records_start);
        self.end = self.records_end;
        self.records_start = self.records_end;
    }

    pub fn drop_messages(self: *Input, count: usize) void {
        assert(count <= self.end - self.start);
        self.start += count;
    }

    /// The first record was `count` bytes long, and held `opened`.
    pub fn take_record(self: *Input, count: usize, opened: []const u8) void {
        assert(count <= self.records_end - self.records_start and opened.len <= count);
        assert(self.channel == .tls);
        self.records_start += count;
        // The messages lie before the record, so this moves the bytes down or not at all.
        std.mem.copyForwards(u8, self.buffer[self.end..][0..opened.len], opened);
        self.end += opened.len;
        assert(self.end <= self.records_start);
    }
};

const testing = std.testing;
const space_bytes: usize = 8;

test "the records follow the messages, and what is left moves to the start" {
    var buffer: [tls.limits.record_bytes_max + wire.constants.header_bytes + space_bytes]u8 = undefined;
    var input: Input = .init(&buffer);
    try testing.expectEqual(buffer.len - wire.constants.header_bytes, input.body_bytes_max());
    @memcpy(input.free_space()[0..2], "ab");
    input.received(2);
    input.drop_messages(1);
    input.channel = .tls;
    try testing.expectEqual(space_bytes, input.body_bytes_max());
    @memcpy(input.free_space()[0..5], "<cd><");
    input.received(5);
    input.take_record(4, input.records()[1..3]);
    try testing.expectEqualStrings("bcd", input.messages());
    try testing.expectEqualStrings("<", input.records());
    input.drop_messages(1);
    try testing.expectEqual(buffer.len - 3, input.free_space().len);
    try testing.expectEqualStrings("cd", input.messages());
    try testing.expectEqualStrings("<", input.records());
}

test "one byte answers the request for TLS" {
    var buffer: [space_bytes]u8 = undefined;
    var input: Input = .init(&buffer);
    input.channel = .answer;
    try testing.expectEqual(1, input.free_space().len);
    input.received(1);
    try testing.expectEqual(1, input.messages().len);
}
