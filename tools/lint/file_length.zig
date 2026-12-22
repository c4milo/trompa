//! file-length: a hand-written file has 500 lines at most, its tests included (CLAUDE.md, Conventions).
//! Split a longer file, and name each piece after the first: `pool.zig`, then `pool_submit.zig`.
//!
//! The rule reads the Zig files, the shell scripts and the TLA+ models. It reads no Markdown.
//!
//! The rule is pepegrillo's `file_length`. This file holds trompa's configuration of it, and the
//! fixtures that pin the configuration.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const lint = pepegrillo.lint;
const file_length = lint.rules.file_length;

/// The most lines a hand-written file may hold.
pub const lines_max: u32 = 500;

pub const config: file_length.Config = .{
    .scope = .{
        .extensions = &.{ ".zig", ".sh", ".tla" },
        .include_directories = &.{ "src", "tools", "build", "examples", "bench", "io", "spec" },
    },
    .lines_max = lines_max,
    .message_suffix = "; split the file",
};

const Rule = file_length.Rule(config);
pub const name = Rule.name;
pub const check = Rule.check;

// Tests. Each fixture pins one shape from the header.

const testing = std.testing;
const harness = lint.harness;

/// One line of a fixture. A comment line, so the passing fixture is also a file that compiles.
const fixture_line = "//\n";

const passing_fixture: [:0]const u8 = fixture_line ** lines_max;
const failing_fixture: [:0]const u8 = fixture_line ** (lines_max + 1);

test "file-length passes a file at the limit and flags one line over it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try harness.expect_messages(
        try harness.run(arena, Rule, "src/wire/wire.zig", passing_fixture),
        &.{},
    );
    const findings = try harness.run(arena, Rule, "src/wire/wire.zig", failing_fixture);
    try harness.expect_messages(findings, &.{"501 lines, over the 500-line limit; split the file"});
    try testing.expectEqual(lines_max + 1, findings[0].line);
}

test "file-length reads the code directories and leaves the documents alone" {
    try testing.expect(config.scope.applies("src/wire/wire.zig"));
    try testing.expect(config.scope.applies("tools/lint/main.zig"));
    try testing.expect(config.scope.applies("build/modules.zig"));
    try testing.expect(config.scope.applies("examples/one_query.zig"));
    try testing.expect(config.scope.applies("bench/bench.zig"));
    try testing.expect(!config.scope.applies("docs/design.md"));
    try testing.expect(!config.scope.applies("build.zig"));
}

test "file-length reads the models and the proofs, and flags one over the limit" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expect(config.scope.applies("spec/tla/Commit.tla"));
    try testing.expect(config.scope.applies("spec/sapo/wire_proofs.zig"));
    try testing.expect(!config.scope.applies("spec/tla/Commit.cfg"));
    try testing.expect(!config.scope.applies("spec/README.md"));
    const findings = try harness.run(arena, Rule, "spec/tla/Commit.tla", failing_fixture);
    try harness.expect_messages(findings, &.{"501 lines, over the 500-line limit; split the file"});
}
