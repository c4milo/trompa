//! An `hstore`, which holds pairs of texts, and its binary form: the count of the pairs, then for each the key and the value, as
//! a length and bytes (PostgreSQL's source, contrib/hstore/hstore_io.c, `hstore_send`).
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const scalar = @import("scalar.zig");

pub const Hstore = struct {
    count: u32,
    internal: Pairs,

    const Self = @This();
    pub const postgres_type = "hstore";

    /// A value can be NULL, and a key cannot.
    pub const Pair = struct { key: []const u8, value: ?[]const u8 };

    const Pairs = union(enum) {
        /// What the program wrote.
        list: []const Pair,
        /// What a server sent: each text, as its length and its bytes.
        bytes: []const u8,
    };

    /// Each key is there once. When it is not, PostgreSQL keeps one of its pairs.
    pub fn from(pairs: []const Pair) Self {
        assert(pairs.len <= std.math.maxInt(u32));
        return .{ .count = @intCast(pairs.len), .internal = .{ .list = pairs } };
    }

    /// Reads each pair once, so a fault is found here and no later read can fail.
    pub fn from_postgres(bytes: []const u8) scalar.ReadError!Self {
        var reader = core.Reader.init(bytes);
        const count = try reader.int(u32);
        try check_pairs(reader.rest(), count);
        return .{ .count = count, .internal = .{ .bytes = reader.rest() } };
    }

    /// Fails unless `pairs` holds `count` pairs that can be read, and no more. Each pair has eight bytes or more, so the bytes
    /// bound the loop, whatever the count says.
    fn check_pairs(pairs: []const u8, count: u32) scalar.ReadError!void {
        var reader = core.Reader.init(pairs);
        var left = count;
        while (left > 0) : (left -= 1) {
            _ = try take_pair(&reader);
        }
        try reader.finish();
    }

    fn take_pair(reader: *core.Reader) scalar.ReadError!Pair {
        const key = try reader.value() orelse return error.Malformed;
        const value = try reader.value();
        return .{
            .key = try scalar.read([]const u8, key),
            .value = if (value) |text| try scalar.read([]const u8, text) else null,
        };
    }

    /// The pair with this key, or null. The value of a pair can itself be null, which is NULL.
    pub fn find(self: *const Self, key: []const u8) ?Pair {
        var pairs = self.iterator();
        while (pairs.next()) |pair| if (std.mem.eql(u8, pair.key, key)) return pair;
        return null;
    }

    /// The pairs in the order in which PostgreSQL keeps them, which is not the one in which they came.
    pub fn iterator(self: *const Self) Iterator {
        return .{ .pairs = self.internal, .left = self.count };
    }

    pub const Iterator = struct {
        pairs: Pairs,
        left: u32,

        /// The next pair, or null after the last.
        pub fn next(self: *Iterator) ?Pair {
            if (self.left == 0) return null;
            self.left -= 1;
            switch (self.pairs) {
                .list => |list| {
                    self.pairs = .{ .list = list[1..] };
                    return list[0];
                },
                .bytes => |bytes| {
                    var reader = core.Reader.init(bytes);
                    const pair = take_pair(&reader) catch unreachable;
                    self.pairs = .{ .bytes = reader.rest() };
                    return pair;
                },
            }
        }
    };

    pub fn to_postgres(self: *const Self, writer: *core.Writer) scalar.WriteError!void {
        try writer.int(u32, self.count);
        switch (self.internal) {
            .list => |list| for (list) |*pair| {
                try scalar.write([]const u8, writer, pair.key);
                if (pair.value) |text| try scalar.write([]const u8, writer, text) else try writer.null_value();
            },
            .bytes => |bytes| try writer.put(bytes),
        }
    }
};

// Tests. The bytes come from `hstore_send` of PostgreSQL 18.

const testing = std.testing;
const longest_bytes: usize = 64;

const two_pairs = "\x00\x00\x00\x02\x00\x00\x00\x01a\x00\x00\x00\x011\x00\x00\x00\x02bb\xff\xff\xff\xff";

test "an hstore gives each pair, from the program and from a server" {
    const pairs = [_]Hstore.Pair{ .{ .key = "a", .value = "1" }, .{ .key = "bb", .value = null } };
    const written: Hstore = .from(&pairs);
    const sent: Hstore = try .from_postgres(two_pairs);
    for ([_]*const Hstore{ &written, &sent }) |hstore| {
        var buffer: [longest_bytes]u8 = undefined;
        var writer = core.Writer.init(&buffer);
        try hstore.to_postgres(&writer);
        try testing.expectEqualSlices(u8, two_pairs, writer.written());
        try testing.expectEqual(pairs.len, hstore.count);
        var iterator = hstore.iterator();
        for (pairs) |pair| try testing.expectEqualDeep(pair, iterator.next().?);
        try testing.expectEqual(null, iterator.next());
        try testing.expectEqualStrings("1", hstore.find("a").?.value.?);
        try testing.expectEqual(null, hstore.find("bb").?.value);
        try testing.expectEqual(null, hstore.find("b"));
    }
    try testing.expectEqual(null, (try Hstore.from_postgres("\x00\x00\x00\x00")).find("a"));
}

test "a broken hstore is refused" {
    for (0..two_pairs.len) |end| try testing.expectError(error.Malformed, Hstore.from_postgres(two_pairs[0..end]));
    const malformed = [_][]const u8{
        two_pairs ++ "\x00",
        "\x00\x00\x00\x01" ++ two_pairs[4..],
        "\xff\xff\xff\xff" ++ two_pairs[4..],
        // A key that is NULL.
        "\x00\x00\x00\x01\xff\xff\xff\xff\x00\x00\x00\x00",
    };
    for (malformed) |input| try testing.expectError(error.Malformed, Hstore.from_postgres(input));
    try testing.expectError(error.InvalidUtf8, Hstore.from_postgres("\x00\x00\x00\x01\x00\x00\x00\x01\xff\xff\xff\xff\xff"));
    try testing.expectError(error.InvalidUtf8, Hstore.from_postgres("\x00\x00\x00\x01\x00\x00\x00\x01a\x00\x00\x00\x01\xff"));
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    try testing.expectError(error.InvalidUtf8, Hstore.from(&.{.{ .key = "\xff", .value = null }}).to_postgres(&writer));
}
