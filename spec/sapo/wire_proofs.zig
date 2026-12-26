//! sapo's proofs of `wire`: no bytes of a server make a read leave its input, break an assertion or
//! overflow, and each loop ends (docs/design.md §13). CBMC checks each proof for every value of its
//! inputs, up to the bounds below.
const std = @import("std");
const sapo = @import("sapo");
const core = @import("core");
const wire = @import("wire");
const string_len = core.reader.string_len;

/// The longest body. The code has no constant that depends on the length but the limits of `wire`.
const body_bytes_max = 64;

fn any_body() []const u8 {
    return sapo.any_new_slice(u8, body_bytes_max);
}

/// Whether `part` lies in `whole`.
fn lies_in(part: []const u8, whole: []const u8) bool {
    const start = @intFromPtr(part.ptr) -% @intFromPtr(whole.ptr);
    return start <= whole.len and part.len <= whole.len - start;
}

// The contract of `string_len`, which `core_proofs.zig` checks too. A proof can use it in place of the
// scan only when a proof of the same file checks it.

const string_len_contract = sapo.Contract(string_len, struct {
    pub fn ensures(result: ?usize, bytes: []const u8) bool {
        const len = result orelse return true;
        return len < bytes.len and bytes[len] == core.constants.string_end;
    }
});

fn string_len_holds(index: usize, bytes: []const u8) bool {
    return index <= bytes.len;
}

pub const proof_a_string_ends_in_its_body_options: sapo.Options = .{
    .contract = string_len_contract.checked,
    .loop_invariants = &.{sapo.loop_invariant(string_len, string_len_holds, .{ .values = &.{ "index", "bytes" } })},
};
pub fn proof_a_string_ends_in_its_body() void {
    string_len_contract.check(.{any_body()});
}

// The stream.

pub fn proof_a_frame_lies_in_its_input_and_its_limit() void {
    const input = any_body();
    const kept_bytes = sapo.any(usize);
    sapo.assume(kept_bytes <= wire.limits.message_length_max);
    switch (wire.frame.next(input, kept_bytes) catch return) {
        .incomplete => {},
        .frame => |frame| {
            sapo.assert(frame.bytes() <= input.len, "a frame ends in its input");
            sapo.assert(frame.body.ptr == input[wire.constants.header_bytes..].ptr, "a body is after its header");
            sapo.assert(frame.body.len <= kept_bytes, "a body is in its limit");
        },
        .too_long => |long| sapo.assert(long.body_bytes > kept_bytes, "a body is refused only over its limit"),
    }
}

/// The short question of a connection has the answer of `next`, for each tag that a server can send.
pub fn proof_a_whole_message_is_a_frame() void {
    const input = any_body();
    const kept_bytes = sapo.any(usize);
    sapo.assume(kept_bytes <= wire.limits.message_length_max);
    const found = wire.frame.next(input, kept_bytes) catch |err| return sapo.assert(err == error.Malformed, "the only error");
    const len = wire.frame.whole_len(input, kept_bytes);
    sapo.assert((found == .frame) == (len != null), "a message is whole when it is a frame");
    if (found == .frame) sapo.assert(found.frame.bytes() == len.?, "its length is that of the frame");
}

/// The place where a read of the socket ends changes no message: a part of the input gives the answer
/// of the whole input, or it is incomplete.
pub fn proof_a_cut_changes_no_frame() void {
    const input = any_body();
    const cut = sapo.any(usize);
    sapo.assume(cut <= input.len);
    const whole = wire.frame.next(input, body_bytes_max);
    const part = wire.frame.next(input[0..cut], body_bytes_max) catch {
        return sapo.assert(std.meta.isError(whole), "what fails in a part fails in the whole");
    };
    switch (part) {
        .incomplete => {},
        .frame => |frame| {
            const same = (whole catch unreachable).frame;
            sapo.assert(same.tag == frame.tag and same.body.ptr == frame.body.ptr, "a part gives the same frame");
            sapo.assert(same.body.len == frame.body.len, "a part gives the whole frame");
        },
        .too_long => |long| {
            const same = (whole catch unreachable).too_long;
            sapo.assert(same.tag == long.tag and same.body_bytes == long.body_bytes, "a part gives the same length");
        },
    }
}

// The loops over a count that the server chose. The invariant of each one is that the reader is in its
// bytes. The pass that lowers `left` shows that the loop ends.

fn is_end_of(rest: []const u8, bytes: []const u8) bool {
    return rest.len <= bytes.len and rest.ptr == bytes[bytes.len - rest.len ..].ptr;
}

fn reader_is_in(reader: core.Reader, bytes: []const u8) bool {
    return is_end_of(reader.left, bytes);
}

fn counted_holds(reader: core.Reader, left: u16, bytes: []const u8) bool {
    _ = left;
    return reader_is_in(reader, bytes);
}

fn counted_falls(reader: core.Reader, left: u16, bytes: []const u8) u16 {
    _ = reader;
    _ = bytes;
    return left;
}

const counted_values: []const []const u8 = &.{ "reader", "left", "bytes" };

fn values_hold(rest: []const u8, left: u16, bytes: []const u8) bool {
    _ = left;
    return is_end_of(rest, bytes);
}

fn values_fall(rest: []const u8, left: u16, bytes: []const u8) u16 {
    _ = .{ rest, bytes };
    return left;
}

pub const proof_a_row_of_any_count_is_read_in_its_body_options: sapo.Options = .{
    .loop_invariants = &.{sapo.loop_invariant(wire.row.values_are_whole, values_hold, .{
        .values = &.{ "rest", "left", "bytes" },
        .decreases = values_fall,
    })},
};
pub fn proof_a_row_of_any_count_is_read_in_its_body() void {
    const row = wire.row.Row.parse(any_body()) catch return;
    sapo.assert(row.columns().left == row.column_count, "the values are ready to read");
}

pub fn proof_a_whole_row_lies_in_its_input_and_its_limit() void {
    const input = any_body();
    const limit_bytes = sapo.any(usize);
    const len = wire.row.whole_len(input, limit_bytes) orelse return;
    sapo.assert(len <= input.len, "a row ends in its input");
    sapo.assert(len - wire.constants.header_bytes <= limit_bytes, "a row is in its limit");
    const taken = wire.row.take(input);
    sapo.assert(taken.rest.ptr == input[len..].ptr and taken.rest.len == input.len - len, "the rest is what is behind the row");
    sapo.assert(taken.row.values.len + wire.constants.header_bytes + @sizeOf(u16) == len, "the values are what is left of the row");
    sapo.assert(taken.row.values.ptr == input[wire.constants.header_bytes + @sizeOf(u16) ..].ptr, "the values are behind the count");
}

pub const proof_a_row_description_of_any_count_is_read_in_its_body_options: sapo.Options = .{
    .stubs = &.{string_len_contract.stub},
    .loop_invariants = &.{sapo.loop_invariant(wire.description.columns_are_whole, counted_holds, .{
        .values = counted_values,
        .decreases = counted_falls,
    })},
};
pub fn proof_a_row_description_of_any_count_is_read_in_its_body() void {
    const description = wire.description.RowDescription.parse(any_body()) catch return;
    sapo.assert(description.columns().left == description.column_count, "the columns are ready to read");
}

fn options_hold(reader: core.Reader, left: u32, bytes: []const u8) bool {
    _ = left;
    return reader_is_in(reader, bytes);
}

fn options_fall(reader: core.Reader, left: u32, bytes: []const u8) u32 {
    _ = reader;
    _ = bytes;
    return left;
}

pub const proof_a_version_negotiation_of_any_count_is_read_in_its_body_options: sapo.Options = .{
    .stubs = &.{string_len_contract.stub},
    .loop_invariants = &.{sapo.loop_invariant(wire.session.check_options, options_hold, .{
        .values = &.{ "reader", "left", "bytes" },
        .decreases = options_fall,
    })},
};
pub fn proof_a_version_negotiation_of_any_count_is_read_in_its_body() void {
    _ = wire.session.VersionNegotiation.parse(any_body()) catch return;
}

// `parse` checks a row and a description once, and `take` then says that no read can fail. These two
// proofs read them again. CBMC unwinds each loop, so the bodies are small. `take` depends on the reader
// alone, so what holds for one column holds for the next.

const row_columns = 3;
const row_values_bytes = 20;

pub const proof_each_value_of_a_row_reads_again_options: sapo.Options = .{ .unwind = row_columns + 1 };
pub fn proof_each_value_of_a_row_reads_again() void {
    const body = [_]u8{ 0, row_columns } ++ sapo.any([row_values_bytes]u8);
    const row = wire.row.Row.parse(&body) catch return;
    var columns = row.columns();
    while (columns.left > 0) {
        const value = columns.take() orelse continue;
        sapo.assert(lies_in(value, &body), "a value lies in its body");
    }
    sapo.assert(columns.reader.rest().len == 0, "the values are the whole body");
}

/// The bytes of a column after its name, and space for a name of three bytes with its end.
const column_bytes = 18 + 4;

pub const proof_a_column_of_a_description_reads_again_options: sapo.Options = .{ .unwind = column_bytes + 1 };
pub fn proof_a_column_of_a_description_reads_again() void {
    const body = [_]u8{ 0, 1 } ++ sapo.any([column_bytes]u8);
    const description = wire.description.RowDescription.parse(&body) catch return;
    var columns = description.columns();
    sapo.assert(lies_in(columns.take().name, &body), "a name lies in its body");
    sapo.assert(columns.left == 0 and columns.reader.rest().len == 0, "the column is the whole body");
}

pub fn proof_each_parameter_type_lies_in_its_body() void {
    const description = wire.description.ParameterDescription.parse(any_body()) catch return;
    const index = sapo.any(u16);
    sapo.assume(index < description.count());
    _ = description.type_id(index);
}

// The changes of a server.

// The values of a row have a contract that a proof checks. The proof of a whole change then uses the contract, because
// a change can have two rows.

const tuple_len_contract = sapo.Contract(wire.change.tuple_len, struct {
    pub fn ensures(result: ?usize, bytes: []const u8, count: u16) bool {
        _ = count;
        return (result orelse 0) <= bytes.len;
    }
});

pub const proof_the_values_of_a_change_are_read_in_its_body_options: sapo.Options = .{
    .contract = tuple_len_contract.checked,
    .loop_invariants = &.{sapo.loop_invariant(wire.change.tuple_len, counted_holds, .{ .values = counted_values, .decreases = counted_falls })},
};
pub fn proof_the_values_of_a_change_are_read_in_its_body() void {
    tuple_len_contract.check(.{ any_body(), sapo.any(u16) });
}

pub const proof_a_change_is_read_in_its_body_options: sapo.Options = .{
    .stubs = &.{ string_len_contract.stub, tuple_len_contract.stub },
    .loop_invariants = &.{sapo.loop_invariant(wire.change.table_columns_are_whole, counted_holds, .{ .values = counted_values, .decreases = counted_falls })},
};
pub fn proof_a_change_is_read_in_its_body() void {
    const body = any_body();
    switch (wire.change.Change.parse(body) catch return) {
        .begin, .origin, .type_name => {},
        .commit => |commit| sapo.assert(!commit.commit.includes(commit.end), "a transaction ends behind its commit"),
        .table => |table| {
            sapo.assert(lies_in(table.schema, body) and lies_in(table.name, body), "a name lies in its body");
            sapo.assert(table.columns().left == table.column_count, "the columns are ready to read");
        },
        .insert => |insert| sapo.assert(lies_in(insert.new.values, body), "the new row lies in its body"),
        .update => |update| {
            sapo.assert(lies_in(update.new.values, body), "the new row lies in its body");
            if (update.old) |old| sapo.assert(lies_in(old.tuple.values, body), "the old row lies in its body");
        },
        .delete => |delete| sapo.assert(lies_in(delete.old.tuple.values, body), "the old row lies in its body"),
        .truncate => |truncate| {
            const index = sapo.any(usize);
            sapo.assume(index < truncate.table_count);
            _ = truncate.table(index);
        },
    }
}

const tuple_columns = 3;
const tuple_values_bytes = 16;

pub const proof_each_value_of_a_change_reads_again_options: sapo.Options = .{ .unwind = tuple_columns + 1 };
pub fn proof_each_value_of_a_change_reads_again() void {
    const body = [_]u8{ 'I', 0, 0, 0, 1, 'N', 0, tuple_columns } ++ sapo.any([tuple_values_bytes]u8);
    const insert = (wire.change.Change.parse(&body) catch return).insert;
    var columns = insert.new.columns();
    while (columns.left > 0) switch (columns.take()) {
        .null, .unchanged => {},
        .text, .binary => |value| sapo.assert(lies_in(value, &body), "a value lies in its body"),
    };
    sapo.assert(columns.reader.rest().len == 0, "the values are the whole row");
}

/// The bytes of a column with a name of three bytes and its end.
const table_column_bytes = 9 + 4;

pub const proof_a_column_of_a_table_reads_again_options: sapo.Options = .{ .unwind = table_column_bytes + 1 };
pub fn proof_a_column_of_a_table_reads_again() void {
    const body = [_]u8{ 'R', 0, 0, 0, 1, 0, 't', 0, 'd', 0, 1 } ++ sapo.any([table_column_bytes]u8);
    const table = (wire.change.Change.parse(&body) catch return).table;
    var columns = table.columns();
    sapo.assert(lies_in(columns.take().name, &body), "a name lies in its body");
    sapo.assert(columns.left == 0 and columns.reader.rest().len == 0, "the column is the whole description");
}

pub fn proof_what_a_server_streams_lies_in_its_body() void {
    const body = any_body();
    switch (wire.replication.FromServer.parse(body) catch return) {
        .log_data => |found| sapo.assert(lies_in(found.data, body), "a change lies in its body"),
        .keepalive => sapo.assert(body.len == 18, "a keepalive has one length"),
    }
}

// The lists that end with an empty item.

fn fields_hold(reader: core.Reader, count: usize, body: []const u8) bool {
    return reader_is_in(reader, body) and count <= wire.limits.report_fields_max + 1;
}

fn fields_fall(reader: core.Reader, count: usize, body: []const u8) usize {
    _ = reader;
    _ = body;
    return wire.limits.report_fields_max + 1 - count;
}

pub const proof_an_error_is_read_in_its_body_options: sapo.Options = .{
    .stubs = &.{string_len_contract.stub},
    .loop_invariants = &.{sapo.loop_invariant(wire.report.read_fields, fields_hold, .{
        .values = &.{ "reader", "count", "body" },
        .decreases = fields_fall,
    })},
};
pub fn proof_an_error_is_read_in_its_body() void {
    _ = wire.report.read_fields(any_body()) catch return;
}

// The messages with a fixed count of fields.

pub const proof_each_message_of_the_session_is_read_in_its_body_options: sapo.Options = .{
    .stubs = &.{string_len_contract.stub},
};
pub fn proof_each_message_of_the_session_is_read_in_its_body() void {
    const body = any_body();
    if (wire.session.CancelKey.parse(body)) |key| {
        sapo.assert(lies_in(key.secret, body), "a secret lies in its body");
        sapo.assert(key.secret.len >= wire.limits.cancel_key_bytes_min, "a secret has its least length");
    } else |_| {}
    if (wire.session.Setting.parse(body)) |setting| {
        sapo.assert(lies_in(setting.name, body) and lies_in(setting.value, body), "a setting lies in its body");
        sapo.assert(setting.name.len + setting.value.len + 2 == body.len, "a setting is its whole body");
    } else |_| {}
    if (wire.session.Notification.parse(body)) |notification| {
        sapo.assert(lies_in(notification.payload, body), "a payload lies in its body");
    } else |_| {}
    _ = wire.session.TransactionStatus.parse(body) catch {};
    _ = wire.copy.CopyStart.parse(body) catch {};
}

fn number_holds(left: usize, number: u64, unit: ?u64, text: []const u8) bool {
    _ = .{ number, unit };
    return left <= text.len;
}

fn number_falls(left: usize, number: u64, unit: ?u64, text: []const u8) usize {
    _ = .{ number, unit, text };
    return left;
}

pub const proof_the_count_of_a_tag_never_overflows_options: sapo.Options = .{
    .loop_invariants = &.{sapo.loop_invariant(wire.command_tag.last_number, number_holds, .{
        .values = &.{ "left", "number", "unit", "text" },
        .decreases = number_falls,
    })},
};
pub fn proof_the_count_of_a_tag_never_overflows() void {
    _ = wire.command_tag.last_number(any_body()) catch return;
}

// What a client writes.

/// The length of a message counts itself and the body, wherever the message starts.
pub fn proof_a_message_counts_its_length() void {
    var buffer: [body_bytes_max]u8 = undefined;
    var writer: core.Writer = .{ .buffer = &buffer, .index = sapo.any(usize) };
    sapo.assume(writer.index <= buffer.len);
    const start = writer.index;
    const message = wire.client.Open.begin(&writer, .query) catch {
        return sapo.assert(writer.index == start, "a message with no space writes nothing");
    };
    const body_bytes = sapo.any(usize);
    _ = writer.reserve(body_bytes) catch {
        message.discard();
        return sapo.assert(writer.index == start, "a message that is taken back leaves nothing");
    };
    message.end();
    var reader = core.Reader.init(writer.written()[start..]);
    sapo.assert((reader.int(u8) catch unreachable) == 'Q', "a message starts with its tag");
    sapo.assert((reader.int(i32) catch unreachable) == body_bytes + wire.constants.length_bytes, "a length counts the body");
    sapo.assert(reader.rest().len == body_bytes, "a message ends with its body");
}
