//! `zig build fuzz`: the fuzzer of `wire` and `value` (tools/fuzz.zig). `zig build test` runs its first seeds.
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
}
