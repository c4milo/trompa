//! `zig build fuzz`: the fuzzer of `wire` and `value` (tools/fuzz.zig). `zig build fuzz-connection`: that of
//! `connection` (tools/fuzz_connection.zig). `zig build fuzz-pool`: that of `pool` (tools/fuzz_pool.zig). `zig build
//! test` runs the first seeds of each.
const std = @import("std");
const modules = @import("modules.zig");

pub fn add(b: *std.Build, target: std.Build.ResolvedTarget, test_step: *std.Build.Step) void {
    // ReleaseSafe, whatever `-Drelease` says: each check stays on, and a long range runs fast. A
    // sanitizer of C has nothing to do here.
    const optimize: std.builtin.OptimizeMode = .ReleaseSafe;
    const graph = modules.create(b, target, optimize);
    const module = b.createModule(.{
        .root_source_file = b.path("tools/fuzz.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "core", .module = graph.core },
            .{ .name = "value", .module = graph.value },
            .{ .name = "wire", .module = graph.wire },
        },
    });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "fuzz", .root_module = module })).step);
    const run = b.addRunArtifact(b.addExecutable(.{ .name = "fuzz", .root_module = module }));
    run.has_side_effects = true;
    if (b.args) |arguments| run.addArgs(arguments);
    b.step("fuzz", "Give the decoder broken messages: -- [<count> [<first seed>]]").dependOn(&run.step);

    add_streams(b, target, optimize, "fuzz-connection", "tools/fuzz_connection.zig", .{ .name = "connection_test", .module = graph.connection_test }, "Run connections whose streams break: -- [<count> [<first seed>]]");
    add_streams(b, target, optimize, "fuzz-pool", "tools/fuzz_pool.zig", .{ .name = "pool_test", .module = graph.pool_test }, "Run programs on a pool whose network breaks: -- [<count> [<first seed>]]");
}

/// A step that runs the seeds of one module of tests.
fn add_streams(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, name: []const u8, path: []const u8, tests: std.Build.Module.Import, description: []const u8) void {
    const module = b.createModule(.{ .root_source_file = b.path(path), .target = target, .optimize = optimize, .imports = &.{tests} });
    const run = b.addRunArtifact(b.addExecutable(.{ .name = name, .root_module = module }));
    run.has_side_effects = true;
    if (b.args) |arguments| run.addArgs(arguments);
    b.step(name, description).dependOn(&run.step);
}
