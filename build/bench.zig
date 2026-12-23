//! `zig build bench`: the times of the cases of bench/. `zig build instructions`: their instructions, held to
//! bench/instructions_decodes.zon and bench/instructions_requests.zon.
//!
//! A benchmark is ReleaseSafe, whatever `-Drelease` says, because that is what a program runs. `zig build test`
//! compiles both programs, and runs each case a few times in Debug.
const std = @import("std");
const modules = @import("modules.zig");

/// The lists of bench/cases.zig that have their own counts.
const groups = [_][]const u8{ "decodes", "requests" };

pub const Options = struct {
    target: std.Build.ResolvedTarget,
    graph: modules.Graph,
    pepegrillo: *std.Build.Module,
    test_step: *std.Build.Step,
    narrow_step: *std.Build.Step,
};

pub fn add(b: *std.Build, options: Options) void {
    const tests = &b.addRunArtifact(b.addTest(.{ .name = "bench", .root_module = create(b, "bench/bench.zig", options.graph, options.target, .Debug) })).step;
    options.test_step.dependOn(tests);
    options.narrow_step.dependOn(tests);

    const timed = b.addExecutable(.{ .name = "bench", .root_module = create(b, "bench/bench.zig", modules.create(b, options.target, .ReleaseSafe), options.target, .ReleaseSafe) });
    options.test_step.dependOn(&timed.step);
    const run = b.addRunArtifact(timed);
    if (b.args) |arguments| run.addArgs(arguments);
    b.step("bench", "Time each case of bench/, or those whose names hold the text: -- [<text>]").dependOn(&run.step);
    add_instructions(b, options);
}

/// The counts are of the oldest processor of the architecture, so that each machine runs the same code.
fn add_instructions(b: *std.Build, options: Options) void {
    const target = b.resolveTargetQuery(.{ .cpu_model = .baseline });
    const program = b.addExecutable(.{ .name = "count", .root_module = create(b, "bench/count.zig", modules.create(b, target, .ReleaseSafe), target, .ReleaseSafe) });
    options.test_step.dependOn(&program.step);
    const host = b.graph.host;
    const cases = create(b, "bench/cases.zig", modules.create(b, host, .Debug), host, .Debug);

    const check = b.step("instructions", "Hold each case of bench/ to its count of instructions (Linux, with valgrind)");
    const rewrite = b.step("instructions-rewrite", "Write the count of each case anew (Linux, with valgrind)");
    for (groups) |group| {
        const module = b.createModule(.{ .root_source_file = b.path("tools/instructions.zig"), .target = host, .optimize = .Debug });
        module.addImport("pepegrillo", options.pepegrillo);
        module.addImport("cases", cases);
        const settings = b.addOptions();
        settings.addOption([]const u8, "group", group);
        module.addOptions("settings", settings);
        const tool = b.addExecutable(.{ .name = b.fmt("instructions_{s}", .{group}), .root_module = module });
        options.test_step.dependOn(&tool.step);
        check.dependOn(add_count(b, tool, program, &.{}));
        rewrite.dependOn(add_count(b, tool, program, &.{"--rewrite"}));
    }
}

fn add_count(b: *std.Build, tool: *std.Build.Step.Compile, program: *std.Build.Step.Compile, arguments: []const []const u8) *std.Build.Step {
    const run = b.addRunArtifact(tool);
    run.addArgs(arguments);
    run.addArtifactArg(program);
    run.setCwd(b.path("."));
    // The counts are no input that the build knows.
    run.has_side_effects = true;
    return &run.step;
}

fn create(b: *std.Build, root: []const u8, graph: modules.Graph, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const module = modules.create_module(b, target, optimize, root);
    inline for (.{ "core", "pool", "sim", "tls", "value", "wire" }) |name| module.addImport(name, @field(graph, name));
    return module;
}
