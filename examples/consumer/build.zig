//! A project of its own that depends on trompa as the README says, with this tree as the dependency. `zig build test`
//! builds it with a nested `zig build`, so the lines of `build.zig` in the README are shown to work. By hand:
//!
//!     cd examples/consumer && zig build && ./zig-out/bin/app
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const exe = b.addExecutable(.{ .name = "app", .root_module = b.createModule(.{
        .root_source_file = .{ .cwd_relative = b.option([]const u8, "program", "The program to build") orelse "../one_query.zig" },
        .target = target,
        .optimize = optimize,
    }) });

    const trompa = b.dependency("trompa", .{ .target = target, .release = optimize != .Debug });
    exe.root_module.addImport("rotor", trompa.module("rotor"));
    exe.root_module.addImport("trompa", trompa.module("trompa"));
    exe.root_module.addImport("trompa_rotor", trompa.module("trompa_rotor"));

    // A program that has a rotor of its own gives it to trompa.
    if (b.option(bool, "own-rotor", "Use the rotor of this project") orelse false) {
        const rotor = b.lazyDependency("rotor", .{ .target = target, .release = optimize != .Debug }) orelse return;
        @import("trompa").use_rotor(trompa.module("trompa_rotor"), rotor.module("rotor"));
        exe.root_module.addImport("rotor", rotor.module("rotor"));
    }
    b.installArtifact(exe);
}
