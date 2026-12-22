//! One direction of a connection. It says how many bytes each read gives, so a test can cut the stream
//! at any byte, end it at any byte, or let a seed cut it.
const std = @import("std");
const assert = std.debug.assert;

pub const Stream = struct {
    /// A read ends at this byte of the stream. The rest comes in another read.
    cut_at: ?usize = null,
    /// The stream ends at this byte, and what follows is lost.
    end_at: ?usize = null,
    /// Cuts each read at a byte that this seed chooses.
    seed: ?u64 = null,
    /// The bytes that the reader has.
    delivered: usize = 0,

    /// The part of `waiting` that the next read gives. It is empty when nothing waits or at the end.
    pub fn next(self: *Stream, waiting: []const u8) []const u8 {
        var count = waiting.len;
        for ([_]?usize{ self.cut_at, self.end_at }) |place| {
            const at = place orelse continue;
            if (self.delivered < at) count = @min(count, at - self.delivered);
        }
        if (self.is_at_end()) count = 0;
        if (self.seed) |seed| {
            const drawn = std.hash.int(std.hash.int(seed) +% self.delivered);
            if (count > 0) count = 1 + @as(usize, @intCast(drawn % count));
        }
        self.delivered += count;
        assert(self.end_at == null or self.delivered <= self.end_at.?);
        return waiting[0..count];
    }

    pub fn is_at_end(self: *const Stream) bool {
        const at = self.end_at orelse return false;
        return self.delivered == at;
    }
};

const testing = std.testing;

test "a stream is cut and ended at each byte" {
    const bytes = "abcdef";
    for (0..bytes.len + 1) |at| {
        var cut: Stream = .{ .cut_at = at };
        const first = cut.next(bytes);
        try testing.expectEqual(if (at == 0) bytes.len else at, first.len);
        try testing.expectEqualStrings(bytes[first.len..], cut.next(bytes[first.len..]));

        var ended: Stream = .{ .end_at = at };
        try testing.expectEqualStrings(bytes[0..at], ended.next(bytes));
        try testing.expect(ended.is_at_end());
        try testing.expectEqual(0, ended.next(bytes[at..]).len);
    }
}

test "one seed cuts a stream at the same bytes each time" {
    const bytes = "the bytes of a stream";
    var first: Stream = .{ .seed = 3 };
    var second: Stream = .{ .seed = 3 };
    var reads: usize = 0;
    while (first.delivered < bytes.len) : (reads += 1) {
        const rest = bytes[first.delivered..];
        try testing.expectEqualStrings(first.next(rest), second.next(rest));
    }
    try testing.expect(reads > 1);
}
