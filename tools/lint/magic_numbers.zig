//! magic-numbers: each number has a name (CLAUDE.md, non-negotiable 4). A limit has its name in a
//! `limits.zig`, and a size of the protocol or a default has its name in a `constants.zig`. The comment
//! of the name says why it has that value.
//!
//! The width of a byte is `@bitSizeOf(u8)`, never 8.
//!
//! The rule does not read three file names. `limits.zig` and `constants.zig` hold the names.
//! `fixtures.zig` holds the messages that a module's tests compare with, and their bytes are the format.
//!
//! The typed-constants rule checks that a limit is in a limits file.
//!
//! The rule is pepegrillo's `magic_numbers`. This file holds trompa's configuration of it, and the
//! fixtures that pin the configuration.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const lint = pepegrillo.lint;
const magic_numbers = lint.rules.magic_numbers;

pub const config: magic_numbers.Config = .{
    .scope = .{
        .extensions = &.{lint.paths.zig_extension},
        .include_directories = &.{ "src", "io" },
        .exclude_basenames = &.{ "limits.zig", "constants.zig", "fixtures.zig" },
    },
};

const Rule = magic_numbers.Rule(config);
pub const name = Rule.name;
pub const check = Rule.check;

// Tests. Each fixture pins one shape from the header.

const testing = std.testing;
const harness = lint.harness;

test "magic-numbers flags a literal shift and a literal buffer length" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const findings = try harness.run(arena_state.allocator(), Rule, "src/wire/frame.zig",
        \\pub fn decode(bytes: []const u8) u64 {
        \\    var value: u64 = 0;
        \\    for (bytes) |byte| value = (value << 8) | byte;
        \\    var buffer: [16]u8 = @splat(0);
        \\    _ = &buffer;
        \\    return value;
        \\}
        \\
    );
    try testing.expect(findings.len >= 1);
}

test "magic-numbers exempts the limits, the constants and the fixtures, and nothing else" {
    try testing.expect(!config.scope.applies("src/core/limits.zig"));
    try testing.expect(!config.scope.applies("io/limits.zig"));
    try testing.expect(config.scope.applies("io/io_limits.zig"));
    try testing.expect(!config.scope.applies("src/core/constants.zig"));
    try testing.expect(!config.scope.applies("src/wire/constants.zig"));
    try testing.expect(!config.scope.applies("src/wire/fixtures.zig"));
    try testing.expect(config.scope.applies("src/wire/frame.zig"));
    try testing.expect(config.scope.applies("src/wire/fixtures_extra.zig"));
}
