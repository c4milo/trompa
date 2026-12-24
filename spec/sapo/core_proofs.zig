//! sapo's proofs of `core`: the reader and the writer that each codec of `wire` uses. CBMC checks each
//! proof for every value of its inputs, up to the bounds below. Each safety check and each assertion
//! that a proof reaches is a property too.
const sapo = @import("sapo");
const core = @import("core");
const string_len = core.reader.string_len;

/// The longest input. The code has no constant that depends on the length, and docs/design.md §13 says
/// what longer inputs cost.
const input_bytes_max = 64;

/// The size of an `int8`. The code compares with it and does nothing else with it.
const sized_bytes = @sizeOf(i64);

fn string_len_holds(index: usize, bytes: []const u8) bool {
    return index <= bytes.len;
}

fn string_len_falls(index: usize, bytes: []const u8) usize {
    return bytes.len - index;
}

const string_len_contract = sapo.Contract(string_len, struct {
    pub fn ensures(result: ?usize, bytes: []const u8) bool {
        const len = result orelse return true;
        return len < bytes.len and bytes[len] == core.constants.string_end;
    }
});

pub const proof_a_string_ends_at_a_zero_byte_options: sapo.Options = .{
    .contract = string_len_contract.checked,
    .loop_invariants = &.{sapo.loop_invariant(string_len, string_len_holds, .{
        .values = &.{ "index", "bytes" },
        .decreases = string_len_falls,
    })},
};
/// The end of a string is a zero byte of the input, and the scan ends.
pub fn proof_a_string_ends_at_a_zero_byte() void {
    string_len_contract.check(.{sapo.any_new_slice(u8, input_bytes_max)});
}

fn any_reader() core.Reader {
    return .init(sapo.any_new_slice(u8, input_bytes_max));
}

/// The reader took the first `count` bytes that were left.
fn assert_took(before: core.Reader, after: core.Reader, count: usize) void {
    sapo.assert(count <= before.left.len, "a read stays in its input");
    sapo.assert(after.left.ptr == before.left.ptr + count, "a read takes the bytes of its field");
    sapo.assert(after.left.len == before.left.len - count, "a read leaves the other bytes");
}

pub fn proof_take_gives_the_next_bytes_or_takes_nothing() void {
    var reader = any_reader();
    const before = reader;
    const count = sapo.any(usize);
    const bytes = reader.take(count) catch {
        sapo.assert(count > before.rest().len, "a read fails only at the end");
        return assert_took(before, reader, 0);
    };
    sapo.assert(bytes.ptr == before.rest().ptr and bytes.len == count, "the bytes are the next ones");
    assert_took(before, reader, count);
}

pub const proof_string_gives_the_next_string_or_takes_nothing_options: sapo.Options = .{
    .stubs = &.{string_len_contract.stub},
};
pub fn proof_string_gives_the_next_string_or_takes_nothing() void {
    var reader = any_reader();
    const before = reader;
    const text = reader.string() catch return assert_took(before, reader, 0);
    sapo.assert(text.ptr == before.rest().ptr, "the text is the next bytes");
    assert_took(before, reader, text.len + 1);
}

/// A value of one size is what `value` gives, or it takes nothing.
pub fn proof_a_value_of_one_size_is_the_next_value() void {
    var reader = any_reader();
    const before = reader;
    var other = reader;
    const bytes = reader.sized_value(sized_bytes) orelse return assert_took(before, reader, 0);
    const same = (other.value() catch unreachable).?;
    sapo.assert(same.ptr == bytes and same.len == sized_bytes, "both ways give the same bytes");
    assert_took(before, reader, @sizeOf(i32) + sized_bytes);
    assert_took(before, other, @sizeOf(i32) + sized_bytes);
}

/// An integer that a writer wrote reads back as itself, wherever the writer was.
fn assert_int_reads_back(comptime Int: type) void {
    var buffer: [input_bytes_max]u8 = undefined;
    var writer: core.Writer = .{ .buffer = &buffer, .index = sapo.any(usize) };
    sapo.assume(writer.index <= buffer.len);
    const start = writer.index;
    const value = sapo.any(Int);
    writer.int(Int, value) catch {
        sapo.assert(writer.index == start, "a write that fails writes nothing");
        return;
    };
    var reader = core.Reader.init(writer.written()[start..]);
    sapo.assert((reader.int(Int) catch unreachable) == value, "an integer reads back as itself");
    sapo.assert(reader.rest().len == 0, "an integer reads back to its last byte");
}

pub fn proof_each_width_of_integer_reads_back() void {
    switch (sapo.any(u2)) {
        0 => assert_int_reads_back(u8),
        1 => assert_int_reads_back(i16),
        2 => assert_int_reads_back(i32),
        3 => assert_int_reads_back(i64),
    }
}

pub fn proof_a_code_of_five_characters_keeps_its_text() void {
    const text = sapo.any([core.constants.sql_state_bytes]u8);
    const state = core.SqlState.from_text(&text) orelse return;
    const back = state.to_text();
    const index = sapo.any(usize);
    sapo.assume(index < text.len);
    sapo.assert(back[index] == text[index], "a code gives the text that it came from");
}
