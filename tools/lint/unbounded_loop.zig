//! unbounded-loop: each loop and each queue has a bound (CLAUDE.md, non-negotiable 4). A server's bytes
//! are untrusted. A loop that runs as often as a message says can hang the program.
//!
//! The rule reports two shapes:
//!
//! - `while (true)` with no `break`, or with a `break` that no named limit governs;
//! - a condition that reads a length against an integer literal, while the loop names no limit.
//!
//! A limit is a chain with the segment `limits`, such as `limits.columns_max`, or a name that ends in
//! `_max`.
//!
//! The rule is pepegrillo's `unbounded_loop`. This file holds trompa's configuration of it, and the
//! fixtures that pin the configuration.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const lint = pepegrillo.lint;
const unbounded_loop = lint.rules.unbounded_loop;

/// The names of a call or a field that reads a length.
const length_reader_names = [_][]const u8{
    "remaining",
    "len",
    "size",
    "count",
    "bytes_remaining",
    "bytes_left",
};

pub const config: unbounded_loop.Config = .{
    .scope = .{ .extensions = &.{lint.paths.zig_extension}, .include_directories = &.{ "src", "io" } },
    .forever = .unless_bounded_break,
    .length_read = true,
    .bound = .{ .segments = &.{"limits"}, .last_segment_suffixes = &.{"_max"} },
    .length_reader_names = &length_reader_names,
    .messages = .{
        .forever_without_break = "while (true) has no break; nothing ends the loop" ++
            " (non-negotiable 4)",
        .forever_without_bound = "while (true) breaks on no named limit;" ++
            " bound it with a limits.zig value (non-negotiable 4)",
        .length_read = "the condition reads {[read]s} against a literal" ++
            " and the loop names no limit (non-negotiable 4)",
    },
};

const Rule = unbounded_loop.Rule(config);
pub const name = Rule.name;
pub const check = Rule.check;

// Tests. Each fixture pins one shape from the header.

const testing = std.testing;
const harness = lint.harness;

/// The arena owns the findings, so the caller holds it: a helper that freed its own arena would
/// return a slice into memory it had just released.
fn findings_of(
    arena: std.mem.Allocator,
    path: []const u8,
    source: [:0]const u8,
) ![]const lint.report.Finding {
    return harness.run(arena, Rule, path, source);
}

test "unbounded-loop flags a forever loop that no limit ends" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try harness.expect_messages(try findings_of(arena_state.allocator(), "src/wire/row.zig",
        \\pub fn decode() void {
        \\    while (true) {}
        \\}
        \\
    ), &.{"while (true) has no break; nothing ends the loop (non-negotiable 4)"});
}

test "unbounded-loop passes a loop bounded by a named limit" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try harness.expect_messages(try findings_of(arena_state.allocator(), "src/wire/row.zig",
        \\const limits = @import("limits.zig");
        \\pub fn decode(message: []const u8) void {
        \\    var columns: u32 = 0;
        \\    while (true) {
        \\        if (columns == limits.columns_max) break;
        \\        columns += 1;
        \\        _ = message;
        \\    }
        \\}
        \\
    ), &.{});
}

test "unbounded-loop passes a loop bounded by a limit with no suffix" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try harness.expect_messages(try findings_of(arena_state.allocator(), "io/io_send.zig",
        \\const limits = @import("limits.zig");
        \\pub fn fill(taken: usize) void {
        \\    var bytes: usize = taken;
        \\    while (true) {
        \\        if (bytes >= limits.chunk_bytes) break;
        \\        bytes += 1;
        \\    }
        \\}
        \\
    ), &.{});
}

test "unbounded-loop flags a loop bounded by a protocol size of a constants file" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try harness.expect_messages(try findings_of(arena_state.allocator(), "src/wire/row.zig",
        \\const constants = @import("constants.zig");
        \\pub fn decode(offset: usize) void {
        \\    var at: usize = offset;
        \\    while (true) {
        \\        if (at >= constants.header_bytes) break;
        \\        at += 1;
        \\    }
        \\}
        \\
    ), &.{"while (true) breaks on no named limit; bound it with a limits.zig value" ++
        " (non-negotiable 4)"});
}
