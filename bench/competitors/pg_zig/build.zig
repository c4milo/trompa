//! Builds pg.zig's side of the comparison with other libraries. pg.zig needs a later Zig than trompa, so this is a
//! project of its own. The program is ReleaseFast, the fastest that Zig makes.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize: std.builtin.OptimizeMode = .ReleaseFast;
    const openssl = b.option(bool, "openssl", "Build pg.zig with TLS") orelse true;
    const pg = b.dependency("pg", .{ .target = target, .optimize = optimize, .openssl = openssl });
    const program = b.addExecutable(.{ .name = "pg_zig_client", .root_module = b.createModule(.{
        .root_source_file = b.path("client.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "pg", .module = pg.module("pg") }},
    }) });
    b.installArtifact(program);
}
