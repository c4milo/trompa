//! The bytes that wait for the socket (docs/design.md §12). With TLS, the messages wait behind the records,
//! and the next call of `give` seals them.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const tls = @import("tls");
const wire = @import("wire");

pub const Output = struct {
    buffer: []u8,
    /// Null in cleartext.
    session: ?*tls.Session = null,
    /// What the socket has not taken is `buffer[start..end]`.
    start: usize = 0,
    end: usize = 0,
    /// The bytes of the messages behind `end`, which `give` has not given.
    waiting: usize = 0,
    /// The bytes of all messages that were written, and of those that `give` gave.
    written: u64 = 0,
    given: u64 = 0,

    pub fn init(buffer: []u8) Output {
        assert(buffer.len <= wire.limits.message_length_max);
        return .{ .buffer = buffer };
    }

    pub fn is_empty(self: *const Output) bool {
        return self.start == self.end and self.waiting == 0;
    }

    /// The first byte of the messages that wait. A record's header goes before them.
    fn messages_start(self: *const Output) usize {
        return if (self.session == null) self.end else self.end + tls.constants.header_bytes;
    }

    /// Writes the next messages, for `keep` to take. Null when there is no space for any.
    pub fn writer(self: *Output) ?core.Writer {
        const space = self.buffer.len - self.end;
        const start = self.messages_start();
        const message_space = if (self.session) |session| session.message_space(space) else space;
        if (message_space <= self.waiting) return null;
        return .{ .buffer = self.buffer[0 .. start + message_space], .index = start + self.waiting };
    }

    pub fn keep(self: *Output, writer_after: *const core.Writer) void {
        self.written = self.place(writer_after);
        self.waiting = writer_after.index - self.messages_start();
    }

    /// The place in the stream of messages where the writer is.
    pub fn place(self: *const Output, writer_now: *const core.Writer) u64 {
        const start = self.messages_start() + self.waiting;
        assert(writer_now.index >= start);
        return self.written + (writer_now.index - start);
    }

    /// The bytes for the socket. The messages in them can reach the server from now on.
    pub fn give(self: *Output) tls.Error![]const u8 {
        if (self.waiting > 0) {
            const count = if (self.session) |session| try session.seal(self.buffer[self.end..], self.waiting) else self.waiting;
            self.end += count;
            self.waiting = 0;
        }
        self.given = self.written;
        return self.buffer[self.start..self.end];
    }

    /// The socket took `count` bytes of what `give` gave.
    pub fn sent(self: *Output, count: usize) void {
        assert(count <= self.end - self.start);
        self.start += count;
        if (!self.is_empty()) return;
        self.start = 0;
        self.end = 0;
    }

    /// The free space for records that the session writes itself. No message waits then.
    pub fn record_space(self: *Output) []u8 {
        assert(self.waiting == 0);
        return self.buffer[self.end..];
    }

    pub fn keep_records(self: *Output, count: usize) void {
        assert(self.waiting == 0 and count <= self.buffer.len - self.end);
        self.end += count;
    }

    /// Drops the messages that `give` has not given. The server never gets them.
    pub fn drop_waiting(self: *Output) void {
        self.written -= self.waiting;
        self.waiting = 0;
        assert(self.written >= self.given);
    }
};

const testing = std.testing;

fn write(output: *Output, text: []const u8) !void {
    var writer = output.writer() orelse return error.NoSpaceLeft;
    try writer.put(text);
    output.keep(&writer);
}

test "the output counts what it gave, and starts again when it is empty" {
    var buffer: [8]u8 = undefined;
    var output: Output = .init(&buffer);
    try write(&output, "abc");
    try testing.expectEqual(0, output.given);
    try testing.expectEqualStrings("abc", try output.give());
    try testing.expectEqual(3, output.given);
    try write(&output, "defgh");
    try testing.expectError(error.NoSpaceLeft, write(&output, "i"));
    output.sent(3);
    try testing.expect(!output.is_empty() and output.written == 8 and output.given == 3);
    try testing.expectEqualStrings("defgh", try output.give());
    output.sent(5);
    try testing.expect(output.is_empty() and output.start == 0);
    try write(&output, "12345678");
    output.drop_waiting();
    try testing.expectEqual(output.given, output.written);
    try testing.expectEqualStrings("", try output.give());
}
