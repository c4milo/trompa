//! unreleased-acquire: a function releases each socket that it opens. The rule reports a socket that a
//! `try` opened, when nothing releases it and a later statement can fail.
//!
//! The calls that open one start with `open_`, as rotor's `open_socket` does, and `close_now` releases
//! it.
//!
//! The rule is pepegrillo's `unreleased_acquire`. This file holds trompa's configuration of it, and the
//! fixtures that pin the configuration.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const lint = pepegrillo.lint;
const unreleased_acquire = lint.rules.unreleased_acquire;

pub const config: unreleased_acquire.Config = .{
    .scope = .{
        .extensions = &.{lint.paths.zig_extension},
        .include_directories = &.{ "src", "io", "examples", "bench" },
    },
    .acquire_prefixes = &.{"open_"},
    .message = "{[acquired]s} is opened here and a statement under it can fail," ++
        " and nothing releases {[acquired]s}",
};

const Rule = unreleased_acquire.Rule(config);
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

test "unreleased-acquire flags a socket nothing releases" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try harness.expect_messages(try findings_of(arena_state.allocator(), "io/io_connect.zig",
        \\pub fn open(family: Family) !void {
        \\    const socket = try open_socket(family);
        \\    try arm(socket);
        \\}
        \\
    ), &.{
        "socket is opened here and a statement under it can fail," ++
            " and nothing releases socket",
    });
}

test "unreleased-acquire passes a socket a defer closes" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try harness.expect_messages(try findings_of(arena_state.allocator(), "io/io_connect.zig",
        \\pub fn open(family: Family) !void {
        \\    const socket = try open_socket(family);
        \\    defer close_now(socket);
        \\    try arm(socket);
        \\}
        \\
    ), &.{});
}
