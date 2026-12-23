//! A `numeric`: a decimal number that is exact. PostgreSQL sends its digits in base 10,000 (PostgreSQL's source,
//! src/backend/utils/adt/numeric.c, `numeric_send` and `numeric_recv`).
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const constants = @import("constants.zig");
const limits = @import("limits.zig");

pub const Numeric = struct {
    kind: Kind = .number,
    /// The number is `coefficient` divided by ten to the power of `scale`: 19.90 is 1990 with the scale 2.
    coefficient: i128 = 0,
    /// The digits after the decimal point, which PostgreSQL keeps with the number. The most is 16,383.
    scale: u16 = 0,

    /// PostgreSQL's three values that are no number have the other kinds.
    pub const Kind = enum { number, nan, infinity, negative_infinity };

    /// The digits do not fit in an `i128`, which holds each number of 38 digits. Or the scale is over its limit.
    pub const Error = error{NumericOutOfRange};

    pub const nan: Numeric = .{ .kind = .nan };
    pub const infinity: Numeric = .{ .kind = .infinity };
    pub const negative_infinity: Numeric = .{ .kind = .negative_infinity };

    /// Reads a text such as `-19.90`, and `NaN`, `Infinity` and `-Infinity` as PostgreSQL writes them. A text with
    /// an exponent is refused.
    pub fn parse(text: []const u8) (Error || error{InvalidNumeric})!Numeric {
        for (special_texts) |special| if (std.mem.eql(u8, text, special[1])) return .{ .kind = special[0] };
        const is_negative = text.len > 0 and text[0] == '-';
        const digits = text[@intFromBool(is_negative)..];
        const point = std.mem.indexOfScalar(u8, digits, '.') orelse digits.len;
        var magnitude: Magnitude = .{};
        for (digits, 0..) |character, index| {
            if (index == point) continue;
            if (!std.ascii.isDigit(character)) return error.InvalidNumeric;
            try magnitude.append(1, character - '0');
        }
        if (digits.len == @intFromBool(point < digits.len)) return error.InvalidNumeric; // No digit at all.
        const scale = digits.len -| (point + 1);
        if (scale > limits.numeric_scale_max) return error.NumericOutOfRange;
        return .{ .coefficient = try magnitude.signed(is_negative), .scale = @intCast(scale) };
    }

    /// Writes the number with each digit of its scale, as PostgreSQL does: `{f}` in a format string.
    pub fn format(self: Numeric, writer: anytype) @TypeOf(writer.*).Error!void {
        for (special_texts) |special| if (self.kind == special[0]) return writer.writeAll(special[1]);
        var digits: [constants.numeric_coefficient_digits]u8 = undefined;
        const text = std.fmt.bufPrint(&digits, "{d}", .{@abs(self.coefficient)}) catch unreachable;
        if (self.coefficient < 0) try writer.writeByte('-');
        const whole_len = text.len -| self.scale;
        try writer.writeAll(if (whole_len > 0) text[0..whole_len] else "0");
        if (self.scale == 0) return;
        try writer.writeByte('.');
        try writer.splatByteAll('0', self.scale - (text.len - whole_len));
        try writer.writeAll(text[whole_len..]);
    }

    /// The number from PostgreSQL's digits.
    pub fn from_postgres(bytes: []const u8) (core.Reader.Error || Error)!Numeric {
        const header = try Header.parse(bytes);
        switch (header.sign) {
            constants.numeric_positive, constants.numeric_negative => {},
            constants.numeric_nan => return nan,
            constants.numeric_infinity => return infinity,
            constants.numeric_negative_infinity => return negative_infinity,
            else => return error.Malformed,
        }
        const magnitude = try sum_digits(header.digits, header.weight, header.scale);
        return .{ .coefficient = try magnitude.signed(header.sign == constants.numeric_negative), .scale = header.scale };
    }

    /// Writes the length of the value, then its bytes. A write that fails writes nothing.
    pub fn write(self: *const Numeric, writer: *core.Writer) (core.Writer.Error || Error)!void {
        if (self.scale > limits.numeric_scale_max) return error.NumericOutOfRange;
        const start = writer.index;
        errdefer writer.index = start;
        const digits: Digits = if (self.kind == .number) .of(@abs(self.coefficient), self.scale) else .none;
        const count = digits.high - digits.low;
        try writer.int(i32, @intCast(constants.numeric_header_bytes + count * constants.numeric_digit_bytes));
        try writer.int(u16, @intCast(count));
        try writer.int(i16, digits.weight);
        try writer.int(u16, self.sign());
        try writer.int(u16, if (self.kind == .number) self.scale else 0);
        for (0..count) |index| try writer.int(u16, digits.buffer[digits.high - 1 - index]);
    }

    fn sign(self: *const Numeric) u16 {
        return switch (self.kind) {
            .number => if (self.coefficient < 0) constants.numeric_negative else constants.numeric_positive,
            .nan => constants.numeric_nan,
            .infinity => constants.numeric_infinity,
            .negative_infinity => constants.numeric_negative_infinity,
        };
    }
};

const special_texts = [_]struct { Numeric.Kind, []const u8 }{
    .{ .nan, "NaN" },
    .{ .infinity, "Infinity" },
    .{ .negative_infinity, "-Infinity" },
};

/// What comes before the digits, and the digits, which have two bytes each.
const Header = struct {
    /// The power of 10,000 that the first digit counts.
    weight: i16,
    sign: u16,
    scale: u16,
    digits: []const u8,

    fn parse(bytes: []const u8) core.Reader.Error!Header {
        var reader = core.Reader.init(bytes);
        const count: usize = try reader.int(u16);
        const weight = try reader.int(i16);
        const sign = try reader.int(u16);
        const scale = try reader.int(u16);
        const digits = reader.rest();
        if (digits.len != count * constants.numeric_digit_bytes or scale > limits.numeric_scale_max) return error.Malformed;
        return .{ .weight = weight, .sign = sign, .scale = scale, .digits = digits };
    }
};

/// The digits of a coefficient as they come in.
pub const Magnitude = struct {
    number: u128 = 0,

    /// Puts `count` decimal digits behind those that are there.
    fn append(self: *Magnitude, count: usize, digits: u16) Numeric.Error!void {
        const shifted = std.math.mul(u128, self.number, powers_of_ten[count]) catch return error.NumericOutOfRange;
        self.number = std.math.add(u128, shifted, digits) catch return error.NumericOutOfRange;
    }

    fn signed(self: Magnitude, is_negative: bool) Numeric.Error!i128 {
        if (is_negative) return std.math.negateCast(self.number) catch error.NumericOutOfRange;
        return std.math.cast(i128, self.number) orelse error.NumericOutOfRange;
    }
};

/// Every power of ten that an `i128` holds.
const powers_of_ten: [constants.numeric_coefficient_digits]u128 = blk: {
    var powers: [constants.numeric_coefficient_digits]u128 = undefined;
    for (&powers, 0..) |*power, exponent| power.* = std.math.pow(u128, constants.decimal_base, exponent);
    break :blk powers;
};

/// The number that the digits give, times ten to the power of `scale`. Each pass takes a digit of the input, so the
/// input bounds the loop. It is a call of its own for its proof, and `from_postgres` makes it.
pub fn sum_digits(digits: []const u8, weight: i16, scale: u16) (core.Reader.Error || Numeric.Error)!Magnitude {
    var reader = core.Reader.init(digits);
    var magnitude: Magnitude = .{};
    // The power of ten that the next digit counts in the coefficient.
    var place = @as(i32, weight) * constants.numeric_decimals + scale;
    while (reader.rest().len > 0) : (place -= constants.numeric_decimals) {
        const digit = try reader.int(u16);
        if (digit >= constants.numeric_base) return error.Malformed;
        // PostgreSQL sends no digit after the scale but a zero.
        const dropped: usize = @intCast(std.math.clamp(-place, 0, constants.numeric_decimals));
        const unit: u16 = @intCast(powers_of_ten[dropped]);
        if (digit % unit != 0) return error.Malformed;
        try magnitude.append(constants.numeric_decimals - dropped, digit / unit);
    }
    return shift(magnitude, place + constants.numeric_decimals);
}

/// PostgreSQL leaves out the zeros at the end, also those before the decimal point.
fn shift(magnitude: Magnitude, place: i32) Numeric.Error!Magnitude {
    if (magnitude.number == 0 or place <= 0) return magnitude;
    if (place >= powers_of_ten.len) return error.NumericOutOfRange;
    var shifted = magnitude;
    try shifted.append(@intCast(place), 0);
    return shifted;
}

/// The digits of base 10,000, the lowest first. Those from `low` on and before `high` count, because a zero at an end
/// is not sent.
const Digits = struct {
    buffer: [limits.numeric_digits_max]u16 = @splat(0),
    low: usize = 0,
    high: usize = 0,
    /// The power of 10,000 that the highest digit counts.
    weight: i16 = 0,

    const none: Digits = .{};

    fn of(magnitude: u128, scale: u16) Digits {
        if (magnitude == 0) return none;
        var digits: Digits = .{};
        var left = magnitude;
        // The decimal point lies between two digits of base 10,000. So the lowest one can hold fewer decimals, and
        // zeros come after them.
        const fraction_digits = std.math.divCeil(i32, scale, constants.numeric_decimals) catch unreachable;
        var zeros: usize = @intCast(fraction_digits * constants.numeric_decimals - scale);
        for (&digits.buffer) |*digit| {
            if (left == 0) break;
            const unit = powers_of_ten[constants.numeric_decimals - zeros];
            digit.* = @intCast(left % unit * powers_of_ten[zeros]);
            left /= unit;
            zeros = 0;
            digits.high += 1;
        }
        assert(left == 0 and digits.buffer[digits.high - 1] > 0);
        while (digits.buffer[digits.low] == 0) digits.low += 1;
        digits.weight = @intCast(@as(i32, @intCast(digits.high)) - 1 - fraction_digits);
        return digits;
    }
};

// Tests. The bytes come from `numeric_send` of PostgreSQL 18.

const testing = std.testing;
const longest_bytes: usize = 64;

test "a number has the text and the bytes that PostgreSQL gives it" {
    const samples = [_]struct { []const u8, i128, u16, []const u8 }{
        .{ "0", 0, 0, "\x00\x00\x00\x00\x00\x00\x00\x00" },
        .{ "0.00", 0, 2, "\x00\x00\x00\x00\x00\x00\x00\x02" },
        .{ "1.5", 15, 1, "\x00\x02\x00\x00\x00\x00\x00\x01\x00\x01\x13\x88" },
        .{ "-1.5", -15, 1, "\x00\x02\x00\x00\x40\x00\x00\x01\x00\x01\x13\x88" },
        .{ "1.500", 1500, 3, "\x00\x02\x00\x00\x00\x00\x00\x03\x00\x01\x13\x88" },
        .{ "10000", 10_000, 0, "\x00\x01\x00\x01\x00\x00\x00\x00\x00\x01" },
        .{ "123456", 123_456, 0, "\x00\x02\x00\x01\x00\x00\x00\x00\x00\x0c\x0d\x80" },
        .{ "12345678.9012", 123_456_789_012, 4, "\x00\x03\x00\x01\x00\x00\x00\x04\x04\xd2\x16\x2e\x23\x34" },
        .{ "0.0001", 1, 4, "\x00\x01\xff\xff\x00\x00\x00\x04\x00\x01" },
        .{ "0.00001", 1, 5, "\x00\x01\xff\xfe\x00\x00\x00\x05\x03\xe8" },
        .{ "100000000000000000000", 100_000_000_000_000_000_000, 0, "\x00\x01\x00\x05\x00\x00\x00\x00\x00\x01" },
        .{ "170141183460469231731687303715884105727", std.math.maxInt(i128), 0, "\x00\x0a\x00\x09\x00\x00\x00\x00\x00\xaa\x05\x83\x20\x9a\x01\xd5\x09\x0d\x0c\x60\x1c\x87\x1b\xf6\x20\xda\x16\x5f" },
        .{ "-170141183460469231731687303715884105728", std.math.minInt(i128), 0, "\x00\x0a\x00\x09\x40\x00\x00\x00\x00\xaa\x05\x83\x20\x9a\x01\xd5\x09\x0d\x0c\x60\x1c\x87\x1b\xf6\x20\xda\x16\x60" },
        .{ "0.170141183460469231731687303715884105727", std.math.maxInt(i128), 39, "\x00\x0a\xff\xff\x00\x00\x00\x27\x06\xa5\x10\x16\x0d\x84\x12\x54\x0c\x65\x06\x97\x0b\xdd\x06\x34\x10\x09\x1c\x66" },
    };
    for (samples) |sample| {
        const numeric: Numeric = .{ .coefficient = sample[1], .scale = sample[2] };
        try testing.expectFmt(sample[0], "{f}", .{numeric});
        try testing.expectEqual(numeric, try Numeric.parse(sample[0]));
        try testing.expectEqual(numeric, try Numeric.from_postgres(sample[3]));
        try expect_written(numeric, sample[3]);
    }
}

fn expect_written(numeric: Numeric, bytes: []const u8) !void {
    var buffer: [longest_bytes]u8 = undefined;
    const written_bytes = @sizeOf(i32) + bytes.len;
    var writer = core.Writer.init(buffer[0..written_bytes]);
    try numeric.write(&writer);
    var reader = core.Reader.init(writer.written());
    try testing.expectEqualSlices(u8, bytes, (try reader.value()).?);
    for (0..written_bytes) |room| {
        var short = core.Writer.init(buffer[0..room]);
        try testing.expectError(error.NoSpaceLeft, numeric.write(&short));
        try testing.expectEqual(@as(usize, 0), short.index);
    }
}

test "the values that are no number have a sign of their own" {
    const specials = .{ .{ "NaN", Numeric.nan, "\xc0\x00" }, .{ "Infinity", Numeric.infinity, "\xd0\x00" }, .{ "-Infinity", Numeric.negative_infinity, "\xf0\x00" } };
    inline for (specials) |special| {
        const header = "\x00\x00\x00\x00" ++ special[2];
        try testing.expectFmt(special[0], "{f}", .{special[1]});
        try testing.expectEqual(special[1], try Numeric.parse(special[0]));
        try expect_written(special[1], header ++ "\x00\x00");
        // PostgreSQL gives the infinities the scale 32.
        try testing.expectEqual(special[1], try Numeric.from_postgres(header ++ "\x00\x20"));
        // The other fields say nothing then.
        try expect_written(.{ .kind = special[1].kind, .coefficient = -15, .scale = 1 }, header ++ "\x00\x00");
    }
}

test "each scale reads back" {
    var buffer: [longest_bytes]u8 = undefined;
    for ([_]i128{ 1, -7, 10, 9_999, 10_000, 120_000_000, 5_000_000_000_001, std.math.maxInt(i128), std.math.minInt(i128) }) |coefficient| {
        for ([_]u16{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 38, 39, 40, 41, 1_000, limits.numeric_scale_max }) |scale| {
            const numeric: Numeric = .{ .coefficient = coefficient, .scale = scale };
            var writer = core.Writer.init(&buffer);
            try numeric.write(&writer);
            try testing.expectEqual(numeric, try Numeric.from_postgres(writer.written()[@sizeOf(i32)..]));
        }
    }
}

test "a number that is too large is refused, and it is not cut" {
    const too_large = [_][]const u8{ "170141183460469231731687303715884105728", "-170141183460469231731687303715884105729", "1000000000000000000000000000000000000000", "1.00000000000000000000000000000000000000" ++ "0" };
    for (too_large[0..3]) |text| try testing.expectError(error.NumericOutOfRange, Numeric.parse(text));
    try testing.expectError(error.NumericOutOfRange, Numeric.parse(too_large[3]));
    // 1e40, and 1 with the scale 40.
    try testing.expectError(error.NumericOutOfRange, Numeric.from_postgres("\x00\x01\x00\x0a\x00\x00\x00\x00\x00\x01"));
    try testing.expectError(error.NumericOutOfRange, Numeric.from_postgres("\x00\x01\x00\x00\x00\x00\x00\x28\x00\x01"));
    try testing.expectError(error.NumericOutOfRange, Numeric.from_postgres("\x00\x01\x7f\xff\x00\x00\x3f\xff\x00\x01"));
    var buffer: [longest_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    try testing.expectError(error.NumericOutOfRange, (Numeric{ .scale = limits.numeric_scale_max + 1 }).write(&writer));
}

test "a text that is no number is refused" {
    for ([_][]const u8{ "", "-", ".", "-.", "1.2.3", "1e5", "+1", " 1", "1 ", "0x1", "nan", "--1", "1,5" }) |text| {
        try testing.expectError(error.InvalidNumeric, Numeric.parse(text));
    }
    try testing.expectEqual(Numeric{ .coefficient = 5, .scale = 1 }, try Numeric.parse(".5"));
    try testing.expectEqual(Numeric{ .coefficient = -5, .scale = 0 }, try Numeric.parse("-5."));
}

test "a number that breaks its form is malformed" {
    const faults = [_][]const u8{
        "",
        "\x00\x00\x00\x00\x00\x00\x00",
        "\x00\x01\x00\x00\x00\x00\x00\x00", // No digit, and the count is 1.
        "\x00\x01\x00\x00\x00\x00\x00\x00\x00\x01\x00", // One byte more.
        "\x00\x01\x00\x00\x00\x00\x00\x04\x00\x01\x00\x01", // One digit more.
        "\x00\x01\x00\x00\x00\x00\x00\x00\x27\x10", // The digit 10,000.
        "\x00\x01\x00\x00\x80\x00\x00\x00\x00\x01", // A sign that has no meaning.
        "\x00\x01\x00\x00\x00\x00\x40\x00\x00\x01", // The scale 16,384.
        "\x00\x02\x00\x00\x00\x00\x00\x01\x00\x01\x13\x89", // 1.5001 with the scale 1.
        "\x00\x03\x00\x00\x00\x00\x00\x01\x00\x01\x13\x88\x00\x01", // The same, one digit later.
    };
    for (faults) |bytes| try testing.expectError(error.Malformed, Numeric.from_postgres(bytes));
}
