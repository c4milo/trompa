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

    const release = optimize != .Debug;
    const rotor = b.dependency("rotor", .{ .target = target, .release = release }).module("rotor");
    const stdx = b.dependency("stdx", .{ .target = target, .release = release, .crypto = true }).module("stdx");
    const trompa = b.dependency("trompa", .{ .target = target, .release = release });

    // The driver runs on the rotor of this program, so the program links one rotor.
    const trompa_rotor = trompa.module("trompa_rotor");
    trompa_rotor.addImport("rotor", rotor);

    exe.root_module.addImport("rotor", rotor);
    exe.root_module.addImport("stdx", stdx);
    exe.root_module.addImport("trompa", trompa.module("trompa"));
    exe.root_module.addImport("trompa_rotor", trompa_rotor);

    // The examples read the address of a server with cocuyo. A program that has none of that needs no cocuyo.
    exe.root_module.addImport("cocuyo", b.dependency("cocuyo", .{ .target = target, .release = release }).module("cocuyo"));
    b.installArtifact(exe);
}
