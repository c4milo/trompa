//! A range and a multirange (docs/design.md §11, "Ranges"), and their bytes in the binary form of PostgreSQL (its source,
//! src/backend/utils/adt/rangetypes.c, `range_send`, and multirangetypes.c, `multirange_send`).
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const scalar = @import("scalar.zig");
const Date = @import("date.zig").Date;
const LocalTimestamp = @import("timestamp.zig").LocalTimestamp;
const Numeric = @import("numeric.zig").Numeric;
const Timestamp = @import("timestamp.zig").Timestamp;
const ReadError = scalar.ReadError;
const WriteError = scalar.WriteError;

/// The values from one bound to another. `RangeElement` is the type of its bounds: `i32`, `i64`, `Numeric`, `Date`,
/// `LocalTimestamp` or `Timestamp`.
pub fn Range(comptime RangeElement: type) type {
    comptime check_element(RangeElement);
    return union(enum) {
        /// No value at all.
        empty,
        between: Bounds,

        const Self = @This();
        pub const Element = RangeElement;

        /// A range without a lower bound starts before each value, and one without an upper bound never ends.
        pub const Bounds = struct { lower: Bound = .none, upper: Bound = .none };

        pub const Bound = union(enum) {
            none,
            /// The value belongs to the range.
            included: Element,
            /// The value is the first one, or the last one, that does not belong to the range.
            excluded: Element,
        };

        /// The range from `lower` to the last value before `upper`, which SQL writes as `[lower, upper)`. PostgreSQL refuses a
        /// range whose upper bound is the smaller one.
        pub fn from(lower: Element, upper: Element) Self {
            return .{ .between = .{ .lower = .{ .included = lower }, .upper = .{ .excluded = upper } } };
        }

        pub fn from_postgres(bytes: []const u8) ReadError!Self {
            var reader = core.Reader.init(bytes);
            const flags: Flags = @bitCast(try reader.int(u8));
            if (!flags.is_valid()) return error.Malformed;
            const range: Self = if (flags.is_empty) .empty else .{ .between = .{
                .lower = try take_bound(Bound, &reader, flags.has_no_lower, flags.includes_lower),
                .upper = try take_bound(Bound, &reader, flags.has_no_upper, flags.includes_upper),
            } };
            try reader.finish();
            return range;
        }

        pub fn to_postgres(self: *const Self, writer: *core.Writer) WriteError!void {
            switch (self.*) {
                .empty => try writer.int(u8, @bitCast(Flags{ .is_empty = true })),
                .between => |*bounds| {
                    try writer.int(u8, @bitCast(Flags{
                        .includes_lower = bounds.lower == .included,
                        .includes_upper = bounds.upper == .included,
                        .has_no_lower = bounds.lower == .none,
                        .has_no_upper = bounds.upper == .none,
                    }));
                    try write_bound(Element, writer, &bounds.lower);
                    try write_bound(Element, writer, &bounds.upper);
                },
            }
        }
    };
}

fn take_bound(comptime Bound: type, reader: *core.Reader, is_none: bool, is_included: bool) ReadError!Bound {
    if (is_none) return .none;
    const element = try scalar.read(@FieldType(Bound, "included"), try reader.value() orelse return error.Malformed);
    return if (is_included) .{ .included = element } else .{ .excluded = element };
}

fn write_bound(comptime Element: type, writer: *core.Writer, bound: *const Range(Element).Bound) WriteError!void {
    switch (bound.*) {
        .none => {},
        .included, .excluded => |element| try scalar.write(Element, writer, element),
    }
}

/// The first byte of a range (src/include/utils/rangetypes.h, RANGE_EMPTY and the flags after it).
const Flags = packed struct(u8) {
    is_empty: bool = false,
    includes_lower: bool = false,
    includes_upper: bool = false,
    has_no_lower: bool = false,
    has_no_upper: bool = false,
    /// PostgreSQL uses these bits inside its indexes alone.
    unused: u3 = 0,

    /// Whether PostgreSQL writes these flags (rangetypes.c, `range_serialize`).
    fn is_valid(self: Flags) bool {
        if (self.is_empty) return self == Flags{ .is_empty = true };
        const has_lower_twice = self.has_no_lower and self.includes_lower;
        const has_upper_twice = self.has_no_upper and self.includes_upper;
        return self.unused == 0 and !has_lower_twice and !has_upper_twice;
    }
};

/// A list of ranges that PostgreSQL holds as one value. Its ranges do not touch each other and are in their order.
pub fn Multirange(comptime RangeElement: type) type {
    comptime check_element(RangeElement);
    return struct {
        count: u32,
        internal: Ranges,

        const Self = @This();
        pub const Element = RangeElement;
        const Ranges = union(enum) {
            /// What the program wrote.
            list: []const Range(Element),
            /// What a server sent: each range, as its length and its bytes.
            bytes: []const u8,
        };

        /// PostgreSQL puts the ranges in their order, and it joins those that touch.
        pub fn from(ranges: []const Range(Element)) Self {
            assert(ranges.len <= std.math.maxInt(u32));
            return .{ .count = @intCast(ranges.len), .internal = .{ .list = ranges } };
        }

        /// Reads each range once, so a fault is found here and no later read can fail.
        pub fn from_postgres(bytes: []const u8) ReadError!Self {
            var reader = core.Reader.init(bytes);
            const count = try reader.int(u32);
            try check_ranges(reader.rest(), count);
            return .{ .count = count, .internal = .{ .bytes = reader.rest() } };
        }

        /// Fails unless `ranges` holds `count` ranges that can be read, and no more. Each range has four bytes or more, so the
        /// bytes bound the loop, whatever the count says. It is a call of its own for its proof.
        pub fn check_ranges(ranges: []const u8, count: u32) ReadError!void {
            var reader = core.Reader.init(ranges);
            var left = count;
            while (left > 0) : (left -= 1) {
                _ = try take_range(&reader);
            }
            try reader.finish();
        }

        fn take_range(reader: *core.Reader) ReadError!Range(Element) {
            return Range(Element).from_postgres(try reader.value() orelse return error.Malformed);
        }

        pub fn iterator(self: *const Self) Iterator {
            return .{ .ranges = self.internal, .left = self.count };
        }

        pub const Iterator = struct {
            ranges: Ranges,
            left: u32,

            /// The next range, or null after the last.
            pub fn next(self: *Iterator) ?Range(Element) {
                if (self.left == 0) return null;
                self.left -= 1;
                switch (self.ranges) {
                    .list => |list| {
                        self.ranges = .{ .list = list[1..] };
                        return list[0];
                    },
                    .bytes => |bytes| {
                        var reader = core.Reader.init(bytes);
                        const range = take_range(&reader) catch unreachable;
                        self.ranges = .{ .bytes = reader.rest() };
                        return range;
                    },
                }
            }
        };

        pub fn to_postgres(self: *const Self, writer: *core.Writer) WriteError!void {
            try writer.int(u32, self.count);
            switch (self.internal) {
                .list => |list| for (list) |range| try scalar.write(Range(Element), writer, range),
                .bytes => |bytes| try writer.put(bytes),
            }
        }
    };
}

fn check_element(comptime Element: type) void {
    if (element_name(Element) == null) @compileError("trompa: PostgreSQL has no range of " ++ @typeName(Element) ++
        "; docs/design.md §11 lists the types that a range can have");
}

/// What the names of PostgreSQL's types for a range of `Element` start with.
fn element_name(comptime Element: type) ?[]const u8 {
    return switch (Element) {
        i32 => "int4",
        i64 => "int8",
        Numeric => "num",
        LocalTimestamp => "ts",
        Timestamp => "tstz",
        Date => "date",
        else => null,
    };
}

/// PostgreSQL's name for `Type`, or null when it is no range and no multirange.
pub fn type_name(comptime Type: type) ?[]const u8 {
    const has_element = switch (@typeInfo(Type)) {
        .@"struct", .@"union" => @hasDecl(Type, "Element") and @TypeOf(Type.Element) == type,
        else => false,
    };
    if (!has_element) return null;
    const name = element_name(Type.Element) orelse return null;
    if (Type == Range(Type.Element)) return name ++ "range";
    return if (Type == Multirange(Type.Element)) name ++ "multirange" else null;
}

// Tests. The bytes come from `range_send` and `multirange_send` of PostgreSQL 18.

const testing = std.testing;
const longest_bytes: usize = 128;

fn expect_written(range: anytype, bytes: []const u8) !void {
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    try range.to_postgres(&writer);
    try testing.expectEqualSlices(u8, bytes, writer.written());
}

fn expect_range(comptime Element: type, range: Range(Element), bytes: []const u8) !void {
    try expect_written(range, bytes);
    try testing.expectEqualDeep(range, try Range(Element).from_postgres(bytes));
    for (0..bytes.len) |end| try testing.expectError(error.Malformed, Range(Element).from_postgres(bytes[0..end]));
}

const one_to_five = "\x02\x00\x00\x00\x04\x00\x00\x00\x01\x00\x00\x00\x04\x00\x00\x00\x05";

test "a range has the bytes that PostgreSQL gives it" {
    try expect_range(i32, .from(1, 5), one_to_five);
    try expect_range(i32, .empty, "\x01");
    try expect_range(i32, .{ .between = .{ .upper = .{ .excluded = 5 } } }, "\x08\x00\x00\x00\x04\x00\x00\x00\x05");
    try expect_range(Timestamp, .{ .between = .{} }, "\x18");
    // (1.5,2.5]
    const half: Numeric = .{ .coefficient = 15, .scale = 1 };
    const next_half: Numeric = .{ .coefficient = 25, .scale = 1 };
    try expect_range(Numeric, .{ .between = .{ .lower = .{ .excluded = half }, .upper = .{ .included = next_half } } }, "\x04" ++
        "\x00\x00\x00\x0c\x00\x02\x00\x00\x00\x00\x00\x01\x00\x01\x13\x88\x00\x00\x00\x0c\x00\x02\x00\x00\x00\x00\x00\x01\x00\x02\x13\x88");
    const day: Date = try .from_calendar(2026, 12, 23);
    try expect_range(Date, .from(day, .infinity), "\x02\x00\x00\x00\x04\x00\x00\x26\x7d\x00\x00\x00\x04\x7f\xff\xff\xff");
}

test "a range with flags that PostgreSQL never writes is malformed" {
    const none = "\xff\xff\xff\xff";
    const inputs = [_][]const u8{
        // Empty and with a bound, without a lower bound and with it included, and the same for the upper bound.
        "\x03" ++ one_to_five[1..],
        "\x0a\x00\x00\x00\x04\x00\x00\x00\x05",
        "\x14\x00\x00\x00\x04\x00\x00\x00\x05",
        // A bit that has no meaning here.
        "\x82" ++ one_to_five[1..],
        // A bound that is NULL.
        "\x02" ++ none ++ one_to_five[9..],
        one_to_five ++ "\x00",
        "\x01\x00",
        "\x03",
    };
    for (inputs) |input| try testing.expectError(error.Malformed, Range(i32).from_postgres(input));
}

const two_ranges = "\x00\x00\x00\x02\x00\x00\x00\x11" ++ "\x02\x00\x00\x00\x04\x00\x00\x00\x01\x00\x00\x00\x04\x00\x00\x00\x03" ++
    "\x00\x00\x00\x11\x02\x00\x00\x00\x04\x00\x00\x00\x05\x00\x00\x00\x04\x00\x00\x00\x07";

test "a multirange gives each range in order, from the program and from a server" {
    const ranges = [_]Range(i32){ .from(1, 3), .from(5, 7) };
    const written: Multirange(i32) = .from(&ranges);
    const sent: Multirange(i32) = try .from_postgres(two_ranges);
    for ([_]*const Multirange(i32){ &written, &sent }) |multirange| {
        try expect_written(multirange, two_ranges);
        try testing.expectEqual(ranges.len, multirange.count);
        var iterator = multirange.iterator();
        for (ranges) |range| try testing.expectEqualDeep(range, iterator.next().?);
        try testing.expectEqual(null, iterator.next());
    }
    const none = "\x00\x00\x00\x00";
    try expect_written(&Multirange(i64).from(&.{}), none);
    try testing.expectEqual(0, (try Multirange(i64).from_postgres(none)).count);
}

test "a broken multirange is malformed" {
    for (0..two_ranges.len) |end| try testing.expectError(error.Malformed, Multirange(i32).from_postgres(two_ranges[0..end]));
    const inputs = [_][]const u8{
        two_ranges ++ "\x00",
        // The count is 1, then 4,294,967,295, and two ranges follow.
        "\x00\x00\x00\x01" ++ two_ranges[4..],
        "\xff\xff\xff\xff" ++ two_ranges[4..],
        // A range that is NULL.
        "\x00\x00\x00\x01\xff\xff\xff\xff",
    };
    for (inputs) |input| try testing.expectError(error.Malformed, Multirange(i32).from_postgres(input));
}

test "a type that is no range has no name" {
    const Other = union(enum) {
        empty,
        pub const Element = i32;
    };
    const Unknown = struct {
        pub const Element = u8;
    };
    inline for (.{ i32, Other, Unknown, enum { a }, struct {} }) |Type| try testing.expect(comptime type_name(Type) == null);
    try testing.expectEqualStrings("tstzrange", comptime type_name(Range(Timestamp)).?);
    try testing.expectEqualStrings("int8multirange", comptime type_name(Multirange(i64)).?);
}
