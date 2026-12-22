//! defer-order: a function registers a cleanup before a statement that can fail. A `defer` under such a
//! statement does not run when the statement returns, so what the function took is lost.
//!
//! trompa allocates nothing. So what it can lose is a socket, a buffer of the loop or a request slot.
//! The rule passes a `defer` that names what the statement above it made.
//!
//! The rule is pepegrillo's `defer_order`. This file holds trompa's configuration of it, and the
//! fixtures that pin the configuration.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const lint = pepegrillo.lint;
const defer_order = lint.rules.defer_order;

pub const config: defer_order.Config = .{
    .scope = .{
        .extensions = &.{lint.paths.zig_extension},
        .include_directories = &.{ "src", "io", "examples", "bench", "tools", "build" },
    },
    .message = "a defer under a statement that can fail; what the block took above it" ++
        " is never released when that statement returns",
};

const Rule = defer_order.Rule(config);
pub const name = Rule.name;
pub const check = Rule.check;

// Tests. Each fixture pins one shape from the header.

const testing = std.testing;
const harness = lint.harness;

fn findings_of(
    arena: std.mem.Allocator,
    path: []const u8,
    source: [:0]const u8,
) ![]const lint.report.Finding {
    return harness.run(arena, Rule, path, source);
}

test "defer-order flags a cleanup for something taken further up" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try harness.expect_messages(try findings_of(arena_state.allocator(), "io/io.zig",
        \\pub fn open(loop: *Loop) !void {
        \\    const socket = try first();
        \\    try second(socket);
        \\    defer close_all();
        \\}
        \\
    ), &.{
        "a defer under a statement that can fail; what the block took above it" ++
            " is never released when that statement returns",
    });
}

test "defer-order passes a cleanup for what the statement above it produced" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try harness.expect_messages(try findings_of(arena_state.allocator(), "io/io.zig",
        \\pub fn open() !void {
        \\    const socket = try first();
        \\    defer close(socket);
        \\}
        \\
    ), &.{});
}
