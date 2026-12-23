//! The COPYs of the tests of a pool: what a program loads, and what the simulated servers answer.
const std = @import("std");
const pool = @import("pool");
const sim = @import("sim");
const value = @import("value");
const fixtures = @import("fixtures.zig");
const Answer = sim.Answer;
const Column = sim.script.Column;

const int8_id: u32 = 20;
const int4_id: u32 = 23;
const id_columns: []const Column = &.{.{ .name = "id", .type_id = int8_id }};

/// The COPYs from the client. A test runs each of them once, as it does each write.
const copies = [_]Copy{ .plain, .plain, .plain, .plain, .text, .text, .slow, .slow, .at_once, .at_end, .mismatched, .guarded };
pub const copies_count: usize = copies.len;

/// What the server makes of a COPY.
pub const Copy = enum {
    plain,
    /// The program gives text, and no rows of a type.
    text,
    /// The server checks the data for `fixtures.slow_ns`.
    slow,
    /// It fails at its first row.
    at_once,
    /// It fails at the end of its data.
    at_end,
    /// The table has other columns than the program declares.
    mismatched,
    /// It fails before the server reads any data.
    guarded,

    pub fn of(index: usize) Copy {
        return copies[index % copies_count];
    }
};

pub fn LoadInto(comptime index: usize) type {
    return value.Load(std.fmt.comptimePrint("items{d}", .{index}), struct { id: i64 });
}

/// The COPY of the text form at this index.
pub fn text_sql(comptime index: usize) []const u8 {
    return std.fmt.comptimePrint("COPY items{d} FROM STDIN", .{index});
}

pub const copy_out = "COPY items TO STDOUT";

/// Submits the COPY at `index`.
pub fn submit(client: anytype, index: usize, options: *const pool.CopyOptions, now_ns: u64) pool.SubmitError!pool.Handle {
    switch (index) {
        inline 0...copies_count - 1 => |known| {
            if (comptime Copy.of(known) == .text) return client.submit_copy(text_sql(known), options, now_ns);
            return client.submit_load(LoadInto(known), options, now_ns);
        },
        else => unreachable,
    }
}

/// Puts one row of the COPY at `index`.
pub fn put(writer: *pool.CopyWriter, index: usize) pool.CopyWriterError!bool {
    switch (index) {
        inline 0...copies_count - 1 => |known| {
            if (comptime Copy.of(known) == .text) return try writer.write("1\n") > 0;
            return writer.put(LoadInto(known), .{ .id = known });
        },
        else => unreachable,
    }
}

/// What each row of a load holds: the length of its one field.
const each_row = "\x00\x00\x00\x08";

fn copy_answer(comptime index: usize) Answer {
    const sql = if (Copy.of(index) == .text) text_sql(index) else LoadInto(index).sql;
    var answer: Answer = .{ .sql = sql, .copy = .from_client, .columns = id_columns, .writes = true };
    switch (Copy.of(index)) {
        .plain, .text, .mismatched => {},
        .slow => answer.data_delay_ns = fixtures.slow_ns,
        .at_once, .at_end => |kind| answer.data_failures = &.{.{ .text = each_row, .is_at_once = kind == .at_once, .report = fixtures.violation }},
        .guarded => answer.failure = .{ .stage = .before_data, .report = fixtures.violation },
    }
    return answer;
}

/// The answer to each COPY has its place among them.
pub const answers = list: {
    var found: [copies_count]Answer = undefined;
    for (&found, 0..) |*answer, index| answer.* = copy_answer(index);
    break :list found;
};

/// The answers to the queries that describe the columns of the loads, and to the COPY to the client.
pub const other_answers = list: {
    var found: [copies_count + 1]Answer = undefined;
    for (found[0..copies_count], 0..) |*answer, index| {
        const columns: []const Column = if (Copy.of(index) == .mismatched) &.{.{ .name = "id", .type_id = int4_id }} else id_columns;
        answer.* = .{ .sql = LoadInto(index).check.sql, .columns = columns };
    }
    found[copies_count] = .{ .sql = copy_out, .copy = .to_client, .columns = id_columns, .rows = &(.{&.{"1\n"}} ** fixtures.rows_count), .tag = "COPY 3" };
    break :list found;
};
