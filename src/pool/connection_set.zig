//! Some of the connections of a pool, by their places. Each event of a pool asks for such sets, so they are plain bits.
const std = @import("std");
const assert = std.debug.assert;
const limits = @import("limits.zig");

const Word = u64;
const word_bits: usize = @bitSizeOf(Word);
const words_count: usize = 2;
const Whole = @Int(.unsigned, words_count * word_bits);

comptime {
    assert(limits.sockets_max < words_count * word_bits);
}

pub const ConnectionSet = struct {
    /// Words, because a change of one of them takes fewer instructions than a change of a longer integer.
    words: [words_count]Word = @splat(0),

    /// Those from `start` up to `end`, without `end`.
    pub fn range(start: usize, end: usize) ConnectionSet {
        assert(start <= end and end <= limits.sockets_max);
        const one: Whole = 1;
        const whole = (one << @intCast(end)) - (one << @intCast(start));
        return .{ .words = .{ @truncate(whole), @truncate(whole >> word_bits) } };
    }

    pub fn has(self: *const ConnectionSet, index: usize) bool {
        return self.words[index / word_bits] & bit(index) != 0;
    }

    pub fn add(self: *ConnectionSet, index: usize) void {
        self.words[index / word_bits] |= bit(index);
    }

    pub fn remove(self: *ConnectionSet, index: usize) void {
        self.words[index / word_bits] &= ~bit(index);
    }

    pub fn set(self: *ConnectionSet, index: usize, is_in: bool) void {
        if (is_in) self.add(index) else self.remove(index);
    }

    /// Those that are in one of the two.
    pub fn with(self: ConnectionSet, other: ConnectionSet) ConnectionSet {
        return .{ .words = .{ self.words[0] | other.words[0], self.words[1] | other.words[1] } };
    }

    /// Those that are in both.
    pub fn in(self: ConnectionSet, other: ConnectionSet) ConnectionSet {
        return .{ .words = .{ self.words[0] & other.words[0], self.words[1] & other.words[1] } };
    }

    /// Those that are not in the other one.
    pub fn without(self: ConnectionSet, other: ConnectionSet) ConnectionSet {
        return .{ .words = .{ self.words[0] & ~other.words[0], self.words[1] & ~other.words[1] } };
    }

    pub fn is_empty(self: *const ConnectionSet) bool {
        return self.words[0] | self.words[1] == 0;
    }

    pub fn first(self: *const ConnectionSet) ?u8 {
        for (self.words, 0..) |word, place| {
            if (word != 0) return @intCast(place * word_bits + @ctz(word));
        }
        return null;
    }

    /// Removes the first one, and returns it.
    pub fn take_first(self: *ConnectionSet) ?u8 {
        for (&self.words, 0..) |*word, place| {
            if (word.* == 0) continue;
            const index = place * word_bits + @ctz(word.*);
            word.* &= word.* - 1;
            return @intCast(index);
        }
        return null;
    }

    fn bit(index: usize) Word {
        assert(index < limits.sockets_max);
        return @as(Word, 1) << @intCast(index % word_bits);
    }
};

const testing = std.testing;

test "a set gives its connections from the first to the last" {
    const last = limits.sockets_max - 1;
    var set: ConnectionSet = .{};
    for ([_]usize{ last, 0, 64, 63 }) |index| set.add(index);
    set.set(1, true);
    set.set(0, false);
    try testing.expect(set.has(last) and !set.has(0) and !set.has(2));
    try testing.expectEqual(1, set.first());
    for ([_]?u8{ 1, 63, 64, last, null }) |index| try testing.expectEqual(index, set.take_first());
    try testing.expect(set.is_empty());
}

test "two sets meet" {
    const low: ConnectionSet = .range(0, 65);
    const high: ConnectionSet = .range(64, limits.sockets_max);
    try testing.expectEqual(ConnectionSet.range(64, 65), low.in(high));
    try testing.expectEqual(ConnectionSet.range(0, limits.sockets_max), low.with(high));
    try testing.expectEqual(ConnectionSet.range(0, 64), low.without(high));
    try testing.expect(ConnectionSet.range(7, 7).is_empty());
    var rest = low;
    rest.remove(64);
    try testing.expectEqual(ConnectionSet.range(0, 64), rest);
}
