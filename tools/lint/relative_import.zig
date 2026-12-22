//! relative-import: a file imports another module by the name that `build/modules.zig` declares, and
//! never by a path (CLAUDE.md, Layout). A path out of the module would escape the module graph of
//! docs/design.md §3. It would also give the program a second copy of each type.
//!
//! Inside one module, a file imports another by its path.
//!
//! The rule is pepegrillo's `relative_import`. This file holds trompa's configuration of it, and the
//! fixtures that pin the configuration.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const lint = pepegrillo.lint;
const relative_import = lint.rules.relative_import;

pub const config: relative_import.Config = .{
    .scope = .{ .extensions = &.{lint.paths.zig_extension}, .include_directories = &.{ "src", "io" } },
    .mode = .leaves_subsystem,
    .message = "@import(\"{[path]s}\") reaches out of the module by path;" ++
        " import the module name build/modules.zig declares",
};

const Rule = relative_import.Rule(config);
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

test "relative-import flags a path that climbs out of the module" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try harness.expect_messages(try findings_of(arena_state.allocator(), "src/wire/frame.zig",
        \\const name = @import("../core/reader.zig");
        \\comptime {
        \\    _ = name;
        \\}
        \\
    ), &.{
        "@import(\"../core/reader.zig\") reaches out of the module by path;" ++
            " import the module name build/modules.zig declares",
    });
}

test "relative-import passes a file assembling its own module" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    try harness.expect_messages(try findings_of(arena_state.allocator(), "src/wire/wire.zig",
        \\pub const frame = @import("frame.zig");
        \\
    ), &.{});
}
