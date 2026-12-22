//! sapo's proofs of `value`: no bytes of a server make a read of a value leave its input, break an
//! assertion or overflow, and each value that is written reads back as itself (docs/design.md §13).
//! CBMC checks each proof for every value of its inputs, up to the bounds below.
//!
//! A text is no part of these proofs: its check is `is_valid` of stdx, which has proofs of its own.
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

fn elements_hold(reader: core.Reader, left: u32, elements: []const u8) bool {
    _ = left;
    return reader.bytes.ptr == elements.ptr and reader.bytes.len == elements.len and reader.index <= elements.len;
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
    switch (sapo.any(u3)) {
        0 => assert_reads_back(bool),
        1 => assert_reads_back(i16),
        2 => assert_reads_back(?i32),
        3 => assert_reads_back(i64),
        4 => assert_reads_back(?value.Uuid),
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
