//! What a request costs a program: from `submit` to the last event, with the rows read. The pool has its default
//! sizes and eight idle connections, in cleartext. A session over TLS also pays stdx for each byte.
const std = @import("std");
const pool = @import("pool");
const sim = @import("sim");
const value = @import("value");
const constants = @import("constants.zig");
const Case = @import("case.zig").Case;
const Program = @import("program.zig").Program;
const recorded_link = @import("recorded_link.zig");
const request = recorded_link.request;

const Account = struct { id: i64, name: []const u8, balance: ?f64, created_at: value.Timestamp };
const One = value.Statement("SELECT one", struct { id: i64 }, Account);
const Hundred = value.Statement("SELECT hundred", struct { limit: i64 }, Account);
const Update = value.Statement("UPDATE", struct { id: i64, name: []const u8 }, struct {});
const dynamic_sql = "SELECT dynamic";

pub const Link = recorded_link.RecordedLink(.{ .statements = &.{ One, Hundred, Update } });

pub const all = [_]Case{
    .{ .name = "query-0-rows", .iterations = 10_000, .setup = Setup(update).setup, .run = update },
    .{ .name = "query-1-row", .iterations = 10_000, .setup = Setup(one).setup, .run = one },
    .{ .name = "query-100-rows", .iterations = 1000, .setup = Setup(hundred).setup, .run = hundred },
    .{ .name = "query-dynamic", .iterations = 10_000, .setup = Setup(dynamic).setup, .run = dynamic },
    .{ .name = "batch-of-3", .iterations = 5000, .setup = Setup(batch).setup, .run = batch },
    .{ .name = "transaction", .iterations = 5000, .setup = Setup(transaction).setup, .run = transaction },
    .{ .name = "transaction-nested", .iterations = 5000, .setup = Setup(nested_transaction).setup, .run = nested_transaction },
};

const int8_id: u32 = @intFromEnum(value.TypeId.int8);
const text_id: u32 = @intFromEnum(value.TypeId.text);
const columns: []const sim.script.Column = &.{
    .{ .name = "id", .type_id = int8_id },
    .{ .name = "name", .type_id = text_id },
    .{ .name = "balance", .type_id = @intFromEnum(value.TypeId.float8) },
    .{ .name = "created_at", .type_id = @intFromEnum(value.TypeId.timestamptz) },
};
const row: []const ?[]const u8 = &.{ "\x00\x00\x00\x00\x00\x00\x00\x07", "a name of 24 characters.", null, "\x00\x02\x9f\x00\x00\x00\x00\x00" };
const rows: [constants.rows_count][]const ?[]const u8 = @splat(row);
const answers: []const sim.Answer = &.{
    .{ .sql = One.description.sql, .parameter_type_ids = &.{int8_id}, .columns = columns, .rows = rows[0..1], .tag = "SELECT 1" },
    .{ .sql = Hundred.description.sql, .parameter_type_ids = &.{int8_id}, .columns = columns, .rows = &rows, .tag = "SELECT 100" },
    .{ .sql = Update.description.sql, .parameter_type_ids = &.{ int8_id, text_id }, .tag = "UPDATE 1" },
    .{ .sql = dynamic_sql, .parameter_type_ids = &.{int8_id}, .columns = columns, .rows = rows[0..1], .tag = "SELECT 1" },
};

/// The first round prepares the statement, and the second one is recorded. Each later round reads the recording.
fn Setup(comptime run: *const fn (*Program) void) type {
    return struct {
        fn setup(program: *Program) void {
            const link = &program.queries;
            link.init(&recorded_link.trusted);
            link.servers.start(answers, .{}, null);
            link.connect();
            run(program);
            link.servers.record();
            run(program);
            link.servers.replay();
        }
    };
}

fn update(program: *Program) void {
    const link = &program.queries;
    link.start_round();
    _ = link.pool.submit(Update, .{ .id = 7, .name = "a name" }, &request, 0) catch unreachable;
    finish(link, 1, 0);
}

fn one(program: *Program) void {
    const link = &program.queries;
    link.start_round();
    _ = link.pool.submit(One, .{ .id = 7 }, &request, 0) catch unreachable;
    finish(link, 1, 1);
}

fn hundred(program: *Program) void {
    const link = &program.queries;
    link.start_round();
    _ = link.pool.submit(Hundred, .{ .limit = constants.rows_count }, &request, 0) catch unreachable;
    finish(link, 1, constants.rows_count);
}

/// SQL that is known only at run time has no place in the connection, so the server parses it each time.
fn dynamic(program: *Program) void {
    const link = &program.queries;
    link.start_round();
    _ = link.pool.submit_dynamic(dynamic_sql, &.{.{ .int8 = 7 }}, &request, 0) catch unreachable;
    finish(link, 1, 1);
}

fn batch(program: *Program) void {
    const link = &program.queries;
    link.start_round();
    _ = link.pool.submit_batch(.{ .{ One, .{ .id = 7 } }, .{ Update, .{ .id = 7, .name = "a name" } }, .{ One, .{ .id = 7 } } }, &request, 0) catch unreachable;
    finish(link, 1, 2);
}

/// Three round trips, as in a program that decides on what it reads: a SELECT, an UPDATE and the COMMIT.
fn transaction(program: *Program) void {
    const link = &program.queries;
    link.start_round();
    const begun = link.pool.begin(&.{ .deadline_ns = constants.deadline_ns }, 0) catch unreachable;
    _ = link.pool.submit_in(begun, One, .{ .id = 7 }, &request, 0) catch unreachable;
    link.finish(1, &.{ .read = read });
    _ = link.pool.submit_in(begun, Update, .{ .id = 7, .name = "a name" }, &request, 0) catch unreachable;
    link.finish(1, &.{ .read = read });
    _ = link.pool.commit(begun, &request, 0) catch unreachable;
    finish(link, 1, 1);
}

/// A SELECT in the outer transaction, and an UPDATE in the one inside. The program submits all of it at once.
fn nested_transaction(program: *Program) void {
    const link = &program.queries;
    link.start_round();
    const outer = link.pool.begin(&.{ .deadline_ns = constants.deadline_ns }, 0) catch unreachable;
    _ = link.pool.submit_in(outer, One, .{ .id = 7 }, &request, 0) catch unreachable;
    const inner = link.pool.begin_in(outer, 0) catch unreachable;
    _ = link.pool.submit_in(inner, Update, .{ .id = 7, .name = "a name" }, &request, 0) catch unreachable;
    _ = link.pool.commit(inner, &request, 0) catch unreachable;
    _ = link.pool.commit(outer, &request, 0) catch unreachable;
    finish(link, 4, 1);
}

fn finish(link: *Link, finals: usize, rows_count: usize) void {
    link.finish(finals, &.{ .read = read });
    std.debug.assert(link.rows == rows_count);
}

/// Reads each row of an event, and returns their count.
fn read(event_rows: *pool.Rows) usize {
    const statement = event_rows.internal.statement orelse return read_dynamic(event_rows);
    return if (statement.sql.ptr == One.description.sql.ptr) read_all(One, event_rows) else read_all(Hundred, event_rows);
}

/// Reads each row and each column, as a program does.
fn read_all(comptime S: type, event_rows: *pool.Rows) usize {
    var count: usize = 0;
    while (event_rows.next(S) catch unreachable) |found_row| {
        count += 1;
        var sum: usize = 0;
        inline for (@typeInfo(S.Row).@"struct".fields) |field| sum +%= number_of(@field(found_row, field.name));
        std.mem.doNotOptimizeAway(sum);
        if (count > constants.rows_count) unreachable;
    }
    return count;
}

fn number_of(column: anytype) usize {
    return switch (@typeInfo(@TypeOf(column))) {
        .float => @intFromFloat(column),
        .int => @truncate(@as(u64, @bitCast(@as(i64, column)))),
        .pointer => column.len +% column[column.len - 1],
        .optional => if (column) |found| number_of(found) else 0,
        .@"struct" => number_of(@field(column, @typeInfo(@TypeOf(column)).@"struct".fields[0].name)),
        else => @compileError(@typeName(@TypeOf(column))),
    };
}

fn read_dynamic(event_rows: *pool.Rows) usize {
    for (0..constants.rows_count + 1) |count| {
        if (!event_rows.advance()) return count;
        std.mem.doNotOptimizeAway(event_rows.get(i64, 0) catch unreachable);
    }
    unreachable;
}
