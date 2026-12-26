//! `zig build lint`: the score of cognitive complexity, then the rules of tools/lint over the tree,
//! then the same rules over a canary tree.
//!
//! A clean tree cannot show that a rule runs, because it passes without the rule too. The canary tree
//! shows it. It is in the build cache and breaks each rule once. The lint must exit with 1 over it, and
//! print the name of each rule. So a rule that stops running fails the build.
const std = @import("std");

/// The threshold of CLAUDE.md (Conventions). Split a function over it, and never raise it.
const cognitive_complexity_max = "15";

/// Each rule that tools/lint/main.zig registers. The canary must break each one.
const canary_rules = [_][]const u8{
    "heap",
    "io",
    "determinism",
    "unbounded-loop",
    "relative-import",
    "markdown",
    "file-length",
    "magic-numbers",
    "defer-order",
    "unreleased-acquire",
    "global-state",
    "typed-constants",
    "standard-terms",
};

/// The three findings of the typed-constants rule: a limit in a constants file, a limit in a file that
/// is no limits file, and a constant of a limits file whose name is no limit's.
const canary_messages = [_][]const u8{
    "const canary_bytes_max is a limit",
    "const canary_slots_max is a limit",
    "const canary_chunk_bytes is in a limits file",
};

/// The most lines a hand-written file may hold (tools/lint/file_length.zig).
const file_length_lines_max = 500;

/// One fault for each rule that reads Zig, then enough comments to pass the limit of a file.
const canary_source =
    \\const std = @import("std");
    \\const other = @import("/canary/other.zig");
    \\const canary_slots_max: usize = 4;
    \\var shared: u32 = 0;
    \\threadlocal var silence_ns: u64 = 0;
    \\pub fn canary(allocator: std.mem.Allocator) !void {
    \\    _ = allocator;
    \\    _ = std.posix;
    \\    _ = std.time;
    \\    while (true) {}
    \\    var buffer: [4096]u8 = undefined;
    \\    _ = &buffer;
    \\    if (buffer.len == 0) return error.Empty;
    \\}
    \\pub fn parse(reader: *Reader, buffer: []u8) !void {
    \\    _ = buffer[0..try reader.read_int(u16)];
    \\}
    \\pub fn ordering(path: []const u8) !void {
    \\    const socket = try open(path);
    \\    try bind(socket);
    \\    defer release_everything();
    \\}
    \\pub fn taking(family: u8) !void {
    \\    const taken = try open_socket(family);
    \\    try arm(taken);
    \\}
    \\
++ "//\n" ** file_length_lines_max;

/// A constant with no type, and a limit in a constants file.
const canary_constants =
    \\pub const canary_bytes = 4;
    \\pub const canary_bytes_max: usize = 4;
    \\
;

/// A constant of a limits file whose name is no limit's.
const canary_limits =
    \\pub const canary_chunk_bytes: usize = 4;
    \\
;

/// A fenced code block with no language.
const canary_markdown =
    \\# canary
    \\
    \\```
    \\code
    \\```
    \\
;

pub const Options = struct {
    /// Each directory that the complexity score reads.
    source_directories: []const []const u8,
    /// The files outside those directories that it reads.
    source_files: []const []const u8,
    /// Each directory that the rules read.
    rule_directories: []const []const u8,
    /// The files outside those directories that the rules read.
    rule_files: []const []const u8,
    /// The start of each path that neither reads, on purpose.
    exempt: []const []const u8,
    /// The check that the lint reads each tracked file that it has a rule for.
    coverage: *std.Build.Step.Compile,
    /// The complexity score.
    complexity: *std.Build.Step.Compile,
    /// The rules of tools/lint.
    rules: *std.Build.Step.Compile,
};

pub fn add(b: *std.Build, options: Options) *std.Build.Step {
    const complexity_run = b.addRunArtifact(options.complexity);
    complexity_run.addArgs(&.{ "--max", cognitive_complexity_max });
    for (options.source_files) |file| complexity_run.addFileArg(b.path(file));
    for (options.source_directories) |directory| {
        complexity_run.addDirectoryArg(b.path(directory));
    }

    const tree_run = b.addRunArtifact(options.rules);
    for (options.rule_directories) |directory| tree_run.addDirectoryArg(b.path(directory));
    for (options.rule_files) |file| tree_run.addFileArg(b.path(file));
    tree_run.step.dependOn(&complexity_run.step);

    const canary_run = b.addRunArtifact(options.rules);
    canary_run.addDirectoryArg(add_canary_tree(b));
    canary_run.expectExitCode(1);
    for (canary_rules) |rule| {
        canary_run.addCheck(.{ .expect_stdout_match = b.fmt("[{s}]", .{rule}) });
    }
    for (canary_messages) |message| canary_run.addCheck(.{ .expect_stdout_match = message });
    canary_run.step.dependOn(&tree_run.step);

    // `git ls-files` names the tracked files, so the check runs in the build root.
    const coverage_run = b.addRunArtifact(options.coverage);
    coverage_run.setCwd(b.path("."));
    coverage_run.addArg("--rules");
    coverage_run.addArgs(options.rule_directories);
    coverage_run.addArg("--rule-files");
    coverage_run.addArgs(options.rule_files);
    coverage_run.addArg("--score");
    coverage_run.addArgs(options.source_directories);
    coverage_run.addArg("--score-files");
    coverage_run.addArgs(options.source_files);
    coverage_run.addArg("--exempt");
    coverage_run.addArgs(options.exempt);
    coverage_run.step.dependOn(&canary_run.step);

    const lint_step = b.step("lint", "Score cognitive complexity, run the tools/lint rules, and check they read every file");
    lint_step.dependOn(&coverage_run.step);
    return lint_step;
}

fn add_canary_tree(b: *std.Build) std.Build.LazyPath {
    const tree = b.addWriteFiles();
    _ = tree.add("src/pool/canary.zig", canary_source);
    _ = tree.add("src/pool/constants.zig", canary_constants);
    _ = tree.add("src/pool/limits.zig", canary_limits);
    _ = tree.add("docs/canary.md", canary_markdown);
    return tree.getDirectory();
}
