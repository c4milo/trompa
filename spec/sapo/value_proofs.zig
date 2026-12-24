//! sapo's proofs of `value`: no bytes of a server make a read of a value leave its input, break an
//! assertion or overflow, and each value that is written reads back as itself (docs/design.md §13).
//! CBMC checks each proof for every value of its inputs, up to the bounds below.
//!
//! A text is no part of these proofs: its check is `is_valid` of stdx, which has proofs of its own. The days of the
//! calendar are no part either, because CBMC gave no result in 100 seconds for their divisions. The calendar repeats
//! after 400 years, and a test of `calendar.zig` takes each day of 800.
const std = @import("std");
const sapo = @import("sapo");
const core = @import("core");
const value = @import("value");

/// The longest value. The code has no constant that depends on the length.
const value_bytes_max = 64;

fn any_bytes() []const u8 {
    return sapo.any_new_slice(u8, value_bytes_max);
}

/// Whether `part` lies in `whole`.
fn lies_in(part: []const u8, whole: []const u8) bool {
    const start = @intFromPtr(part.ptr) -% @intFromPtr(whole.ptr);
    return start <= whole.len and part.len <= whole.len - start;
}

// The loop over the count of elements that the server chose. Its invariant is that the reader is in its
// bytes. The pass that lowers `left` shows that the loop ends.

fn is_end_of(rest: []const u8, bytes: []const u8) bool {
    return rest.len <= bytes.len and rest.ptr == bytes[bytes.len - rest.len ..].ptr;
}

fn elements_hold(reader: core.Reader, left: u32, elements: []const u8) bool {
    _ = left;
    return is_end_of(reader.left, elements);
}

fn elements_fall(reader: core.Reader, left: u32, elements: []const u8) u32 {
    _ = reader;
    _ = elements;
    return left;
}

const BytesArray = value.Array(?value.Bytes);

pub const proof_an_array_of_any_count_is_read_in_its_value_options: sapo.Options = .{
    .loop_invariants = &.{sapo.loop_invariant(BytesArray.check_elements, elements_hold, .{
        .values = &.{ "reader", "left", "elements" },
        .decreases = elements_fall,
    })},
};
pub fn proof_an_array_of_any_count_is_read_in_its_value() void {
    const bytes = any_bytes();
    const array = BytesArray.parse(bytes) catch return;
    sapo.assert(lies_in(array.elements, bytes), "the elements lie in the value");
}

// `parse` checks each element once, and `next` then says that no read can fail. This proof reads them
// again. CBMC unwinds the loop, so the array is small.

const element_count = 3;
const element_bytes = 20;

pub const proof_each_element_of_an_array_reads_again_options: sapo.Options = .{ .unwind = element_count + 1 };
pub fn proof_each_element_of_an_array_reads_again() void {
    const elements = sapo.any([element_bytes]u8);
    BytesArray.check_elements(&elements, element_count) catch return;
    const array: BytesArray = .{ .elements = &elements, .count = element_count };
    var iterator = array.iterator();
    while (iterator.next()) |element| {
        if (element) |bytes| sapo.assert(lies_in(bytes.bytes, &elements), "an element lies in its array");
    }
    sapo.assert(iterator.reader.rest().len == 0, "the elements are the whole array");
}

/// Each value of a type with one size reads back as itself, and its write takes its own size.
fn assert_reads_back(comptime Scalar: type) void {
    const Row = struct { column: Scalar };
    const statement = value.Statement("SELECT $1", Row, Row);
    const row: Row = .{ .column = sapo.any(Scalar) };
    var buffer: [value_bytes_max]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    statement.write_parameters(&writer, &row) catch return;
    const back = statement.read_row(writer.written()) catch unreachable;
    sapo.assert(std.meta.eql(row, back), "a value reads back as itself");
}

pub fn proof_each_value_of_one_size_reads_back() void {
    switch (sapo.any(u4)) {
        0 => assert_reads_back(bool),
        1 => assert_reads_back(i16),
        2 => assert_reads_back(?i32),
        3 => assert_reads_back(i64),
        4 => assert_reads_back(?value.Uuid),
        5 => assert_reads_back(u32),
        6 => assert_reads_back(value.Date),
        7 => assert_reads_back(?value.Time),
        8 => assert_reads_back(value.LocalTimestamp),
        9 => assert_reads_back(value.Interval),
        else => assert_reads_back(value.Timestamp),
    }
}

/// A moment fails to write only where PostgreSQL's count cannot hold it.
pub fn proof_a_moment_keeps_its_count_in_both_directions() void {
    const number = sapo.any(i64);
    const timestamp = value.Timestamp.from_postgres(number) catch return;
    sapo.assert((timestamp.to_postgres() catch unreachable) == number, "a moment that was read can be written");
}

/// The places of the hyphens in the text of a UUID (RFC 9562 §4).
const hyphens = [_]usize{ 8, 13, 18, 23 };

pub fn proof_a_uuid_reads_from_any_text() void {
    const text = sapo.any([value.constants.uuid_text_bytes]u8);
    _ = value.Uuid.parse(&text) catch return;
    for (hyphens) |at| sapo.assert(text[at] == '-', "a UUID has each of its hyphens");
}

/// A day fails to write only where PostgreSQL's count cannot hold it.
pub fn proof_a_day_keeps_its_count_in_both_directions() void {
    const number = sapo.any(i32);
    const date = value.Date.from_postgres(number) catch return;
    sapo.assert((date.to_postgres() catch unreachable) == number, "a day that was read can be written");
}

pub fn proof_an_address_reads_from_any_bytes() void {
    const inet = value.Inet.parse(any_bytes()) catch return;
    var buffer: [value_bytes_max]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    inet.write(&writer) catch unreachable;
    const back = value.Inet.parse(writer.written()[@sizeOf(i32)..]) catch unreachable;
    sapo.assert(std.meta.eql(inet, back), "an address that was read can be written");
}

// The loop over the digits of a `numeric`. Its invariant is that the reader is in its bytes, and that `place` went
// down by four decimal digits for each two bytes. So `place` cannot overflow.

fn digits_hold(reader: core.Reader, place: i32, digits: []const u8, weight: i16, scale: u16) bool {
    if (!is_end_of(reader.left, digits)) return false;
    const taken = digits.len - reader.left.len;
    if (taken % value.constants.numeric_digit_bytes != 0) return false;
    const passes: i32 = @intCast(taken / value.constants.numeric_digit_bytes);
    return place == (@as(i32, weight) - passes) * value.constants.numeric_decimals + scale;
}

fn digits_fall(reader: core.Reader, place: i32, digits: []const u8, weight: i16, scale: u16) usize {
    _ = .{ place, digits, weight, scale };
    return reader.left.len;
}

pub const proof_a_number_of_any_count_of_digits_is_read_in_its_value_options: sapo.Options = .{
    .loop_invariants = &.{sapo.loop_invariant(value.numeric.sum_digits, digits_hold, .{
        .values = &.{ "reader", "place", "digits", "weight", "scale" },
        .decreases = digits_fall,
    })},
};
pub fn proof_a_number_of_any_count_of_digits_is_read_in_its_value() void {
    const number = value.Numeric.from_postgres(any_bytes()) catch return;
    sapo.assert(number.scale <= value.limits.numeric_scale_max, "a number that was read can be written");
}

/// One byte more than the longest range of `i32`: a byte of flags, and two bounds with a length.
const int4range_bytes = 18;

/// A range that was read can be written, and it then has as many bytes as before.
pub fn proof_a_range_reads_from_any_bytes() void {
    const bytes = sapo.any([int4range_bytes]u8);
    const len = sapo.any(u8);
    if (len > int4range_bytes) return;
    const range = value.Range(i32).from_postgres(bytes[0..len]) catch return;
    var buffer: [int4range_bytes]u8 = undefined;
    var writer = core.Writer.init(&buffer);
    range.to_postgres(&writer) catch unreachable;
    sapo.assert(writer.index == len, "a range that was read writes as many bytes");
}

const DateMultirange = value.Multirange(value.Date);

pub const proof_a_multirange_of_any_count_is_read_in_its_value_options: sapo.Options = .{
    .loop_invariants = &.{sapo.loop_invariant(DateMultirange.check_ranges, elements_hold, .{
        .values = &.{ "reader", "left", "ranges" },
        .decreases = elements_fall,
    })},
};
pub fn proof_a_multirange_of_any_count_is_read_in_its_value() void {
    const bytes = any_bytes();
    const multirange = DateMultirange.from_postgres(bytes) catch return;
    sapo.assert(lies_in(multirange.internal.bytes, bytes), "the ranges lie in the value");
}

const range_count = 2;
const range_bytes = 26;

pub const proof_each_range_of_a_multirange_reads_again_options: sapo.Options = .{ .unwind = range_count + 1 };
pub fn proof_each_range_of_a_multirange_reads_again() void {
    const ranges = sapo.any([range_bytes]u8);
    DateMultirange.check_ranges(&ranges, range_count) catch return;
    const multirange: DateMultirange = .{ .count = range_count, .internal = .{ .bytes = &ranges } };
    var iterator = multirange.iterator();
    while (iterator.next()) |_| {}
    sapo.assert(iterator.ranges.bytes.len == 0, "the ranges are the whole multirange");
}

/// A vector of any count of numbers. A program then reads the number at any place before the count.
pub fn proof_a_vector_reads_from_any_bytes() void {
    const vector = value.Vector.from_postgres(any_bytes()) catch return;
    const index = sapo.any(usize);
    if (index < vector.count()) _ = vector.at(index);
}

const Pair = struct {
    first: i64,
    second: ?value.Bytes,
    pub const postgres_type = "pair";
};

/// The count of the attributes, their types, their lengths and what is behind them are the server's.
pub fn proof_a_composite_value_reads_from_any_bytes() void {
    const bytes = any_bytes();
    const pair = value.read_column(Pair, bytes) catch return;
    if (pair.second) |second| sapo.assert(lies_in(second.bytes, bytes), "an attribute lies in the value");
}
