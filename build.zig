//! The build of trompa (docs/design.md §14 step 1).
//!
//! - `zig build test` runs the lint, then each module's tests, the tools' tests, the hook check and
//!   the format check.
//! - `zig build test-<module>` runs the tests of one module alone. A mutation is measured against it.
//! - `zig build test-io` runs the driver on real sockets, and the example programs against a simulated server.
//! - `zig build examples` builds the example programs into zig-out/bin.
//! - `zig build server-check` builds what tools/check_servers.py runs against real servers.
//! - `zig build lint` scores each function's cognitive complexity and runs the rules of tools/lint.
//! - `zig build fuzz` gives the decoder broken messages.
//! - `zig build fuzz-connection` and `zig build fuzz-pool` run random sessions and random programs.
//! - `zig build verify` proves the sapo proofs of spec/sapo.
//! - `zig build bench` times a query, a row and a connection, and `zig build instructions` holds each to its count of
//!   instructions. The count needs Linux and valgrind.
//! - `zig build tla` checks the TLA+ models of spec/tla. It needs Java.
//! - `zig build lint-commits` checks the commit messages that this branch adds, and `zig build hooks`
//!   makes git run that check before each push.
//!
//! The module graph is build/modules.zig. pepegrillo and sapo are tools. They are lazy, and only the root build asks for
//! them. rotor and cocuyo are lazy too, for a program that has another event loop.
const std = @import("std");
const assert = std.debug.assert;
const modules = @import("build/modules.zig");
const bench = @import("build/bench.zig");
const lint = @import("build/lint.zig");
const commits = @import("build/commits.zig");
const fuzz = @import("build/fuzz.zig");
const io = @import("build/io.zig");
const refused_statements = @import("build/refused_statements.zig");
const verify = @import("build/verify.zig");

/// What a program with a rotor of its own calls from its `build.zig`, with the module `trompa_rotor` and its own `rotor`.
pub const use_rotor = modules.use_rotor;

/// Each directory that the complexity score reads and `zig build fmt` checks, beside `source_files`.
const source_directories = [_][]const u8{ "bench", "build", "io", "src", "tools", "spec" };

/// The files outside those directories that they read. The examples are named one by one, because a build of
/// examples/consumer leaves the packages that it fetched beside it, and those are not trompa's to check.
const source_files = [_][]const u8{"build.zig"} ++ io.example_files;

/// Each directory that the rules of tools/lint read.
const lint_rule_directories = source_directories ++ [_][]const u8{"docs"};

/// The files outside those directories that the rules read.
const lint_rule_files = [_][]const u8{
    "README.md",
    "CLAUDE.md",
    "REVIEW.md",
    "CONTRIBUTING.md",
    "SECURITY.md",
    "CODE_OF_CONDUCT.md",
    ".github/pull_request_template.md",
} ++ source_files;

/// Each tool whose own tests `zig build test` runs, so a rule cannot lose its test silently.
const tool_test_roots = [_][]const u8{
    "tools/lint/main.zig",
    "tools/cognitive_complexity.zig",
    "tools/commit_lint.zig",
    "tools/lint_coverage.zig",
    "tools/tla.zig",
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    // Assertions stay on in production (CLAUDE.md, non-negotiable 5). So the build offers Debug and
    // ReleaseSafe alone, and it declares no `-Doptimize`.
    const release = b.option(bool, "release", "Build ReleaseSafe rather than Debug") orelse false;
    const optimize: std.builtin.OptimizeMode = if (release) .ReleaseSafe else .Debug;
    assert(optimize == .Debug or optimize == .ReleaseSafe);

    const graph = modules.add(b, target, optimize);
    // A program with another event loop turns this off, and then fetches neither rotor nor cocuyo.
    const has_client = b.option(bool, "client", "Build the module trompa_rotor, with rotor and cocuyo") orelse true;
    const client = if (has_client) modules.add_client(b, graph.trompa, target, optimize) else null;

    // The rest is trompa's own build. A program that depends on trompa stops here.
    if (b.pkg_hash.len != 0) return;
    const pepegrillo_dependency = b.lazyDependency("pepegrillo", .{}) orelse return;
    const pepegrillo = pepegrillo_dependency.module("pepegrillo");

    const test_step = b.step("test", "Run the lint, then every check and every unit test");
    const lint_step = add_lint_step(b, pepegrillo);
    test_step.dependOn(lint_step);
    add_module_tests(b, graph, test_step);
    const refused_step = add_narrow_test_step(b, "refused-statements");
    refused_statements.add(b, graph.value, refused_step);
    test_step.dependOn(refused_step);
    add_tool_tests(b, pepegrillo, test_step);
    if (client) |found| io.add(b, .{ .target = target, .optimize = optimize, .graph = graph, .client = found, .test_step = test_step, .narrow_step = add_narrow_test_step(b, "io") });
    bench.add(b, .{ .target = target, .graph = graph, .pepegrillo = pepegrillo, .test_step = test_step, .narrow_step = add_narrow_test_step(b, "bench") });
    add_tla_step(b, tool_module(b, pepegrillo, "tools/tla.zig"));
    fuzz.add(b, target, test_step);
    test_step.dependOn(commits.add_hook_check(b, pepegrillo_dependency));
    commits.add_lint(b, tool_module(b, pepegrillo, "tools/commit_lint.zig"));
    commits.add_hooks(b);

    const fmt = &b.addFmt(.{ .paths = &(source_files ++ source_directories), .check = true }).step;
    b.step("fmt", "Check the format of every Zig file").dependOn(fmt);
    test_step.dependOn(fmt);
    const pre_push = b.step("pre-push", "Run the quick checks that .githooks/pre-push runs");
    pre_push.dependOn(fmt);
    pre_push.dependOn(lint_step);

    // Last, because it returns early until Zig has fetched sapo.
    verify.add(b, @This(), graph);
}

fn add_lint_step(b: *std.Build, pepegrillo: *std.Build.Module) *std.Build.Step {
    return lint.add(b, .{
        .source_directories = &source_directories,
        .source_files = &source_files,
        .rule_directories = &lint_rule_directories,
        .rule_files = &lint_rule_files,
        .exempt = &.{},
        .coverage = b.addExecutable(.{ .name = "lint_coverage", .root_module = host_module(b, "tools/lint_coverage.zig") }),
        .complexity = b.addExecutable(.{ .name = "cognitive_complexity", .root_module = tool_module(b, pepegrillo, "tools/cognitive_complexity.zig") }),
        .rules = b.addExecutable(.{ .name = "lint", .root_module = tool_module(b, pepegrillo, "tools/lint/main.zig") }),
    });
}

/// Each module's tests, in the gate and in a step of their own.
fn add_module_tests(b: *std.Build, graph: modules.Graph, test_step: *std.Build.Step) void {
    inline for (@typeInfo(modules.Graph).@"struct".fields) |field| {
        const tests = b.addTest(.{ .name = field.name, .root_module = @field(graph, field.name) });
        b.getInstallStep().dependOn(&tests.step);
        const run = &b.addRunArtifact(tests).step;
        test_step.dependOn(run);
        add_narrow_test_step(b, field.name).dependOn(run);
    }
}

fn add_tool_tests(b: *std.Build, pepegrillo: *std.Build.Module, test_step: *std.Build.Step) void {
    const narrow = add_narrow_test_step(b, "tools");
    for (tool_test_roots) |root| {
        const tests = b.addTest(.{ .name = std.fs.path.stem(root), .root_module = tool_module(b, pepegrillo, root) });
        const run = &b.addRunArtifact(tests).step;
        test_step.dependOn(run);
        narrow.dependOn(run);
    }
}

fn add_narrow_test_step(b: *std.Build, name: []const u8) *std.Build.Step {
    return b.step(b.fmt("test-{s}", .{name}), b.fmt("Run the tests of {s} alone", .{name}));
}

/// TLC over each configuration of spec/tla, or over those that the arguments name.
fn add_tla_step(b: *std.Build, module: *std.Build.Module) void {
    const run = b.addRunArtifact(b.addExecutable(.{ .name = "tla", .root_module = module }));
    run.setCwd(b.path("."));
    // The models are no input that the build knows.
    run.has_side_effects = true;
    if (b.args) |arguments| run.addArgs(arguments);
    b.step("tla", "Check the TLA+ models with TLC, which needs Java").dependOn(&run.step);
}

/// A module for the machine that builds, in Debug: a tool.
fn host_module(b: *std.Build, root_source_file: []const u8) *std.Build.Module {
    return b.createModule(.{ .root_source_file = b.path(root_source_file), .target = b.graph.host, .optimize = .Debug });
}

fn tool_module(b: *std.Build, pepegrillo: *std.Build.Module, root_source_file: []const u8) *std.Build.Module {
    const module = host_module(b, root_source_file);
    module.addImport("pepegrillo", pepegrillo);
    return module;
}
