//! What a load costs a program: a COPY of rows that the program gives, from `submit_load` to its last event.
const std = @import("std");
const pool = @import("pool");
const sim = @import("sim");
const value = @import("value");
const constants = @import("constants.zig");
const Case = @import("case.zig").Case;
const Program = @import("program.zig").Program;
const recorded_link = @import("recorded_link.zig");

const Item = struct { id: i32, email: []const u8, name: []const u8, is_active: bool, created_at: value.Timestamp };
const Items = value.Load("items", Item);
const item: Item = .{ .id = 7, .email = "user000007@example.com", .name = "User 000007", .is_active = true, .created_at = .{ .unix_microseconds = 1_700_000_000_000_000 } };

pub const all = [_]Case{
    .{ .name = "load-500-rows", .iterations = 100, .setup = setup, .run = load },
};

const columns: []const sim.script.Column = &.{
    .{ .name = "id", .type_id = @intFromEnum(value.TypeId.int4) },
    .{ .name = "email", .type_id = @intFromEnum(value.TypeId.text) },
    .{ .name = "name", .type_id = @intFromEnum(value.TypeId.text) },
    .{ .name = "is_active", .type_id = @intFromEnum(value.TypeId.bool) },
    .{ .name = "created_at", .type_id = @intFromEnum(value.TypeId.timestamptz) },
};
const answers: []const sim.Answer = &.{
    .{ .sql = Items.check.sql, .columns = columns },
    .{ .sql = Items.sql, .copy = .from_client, .columns = columns, .writes = true },
};

fn setup(program: *Program) void {
    const link = &program.queries;
    link.init(&recorded_link.trusted);
    link.servers.start(answers, .{}, null);
    link.connect();
    load(program);
    link.servers.record();
    load(program);
    link.servers.replay();
}

fn load(program: *Program) void {
    const link = &program.queries;
    link.start_round();
    _ = link.pool.submit_load(Items, &.{ .deadline_ns = constants.deadline_ns }, 0) catch unreachable;
    link.finish(1, &.{ .give = give });
    std.debug.assert(link.rows == constants.load_rows_count);
}

/// Gives rows until the pool has no space for the next one, and returns how many it gave.
fn give(writer: *pool.CopyWriter, given: usize) usize {
    var row = item;
    // The compiler must not know the lengths of the texts.
    std.mem.doNotOptimizeAway(&row);
    for (given..constants.load_rows_count) |count| {
        if (!(writer.put(Items, row) catch unreachable)) return count - given;
    }
    writer.finish();
    return constants.load_rows_count - given;
}
