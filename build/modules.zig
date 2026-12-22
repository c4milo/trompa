//! The module graph of docs/design.md §3. A module can import only what this file gives it, so the
//! build enforces the direction of each import.
const std = @import("std");

/// Each module of the library. A program imports `trompa` alone.
pub const Graph = struct {
    core: *std.Build.Module,
    wire: *std.Build.Module,
    trompa: *std.Build.Module,
};

pub fn add(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) Graph {
    const core = b.createModule(.{
        .root_source_file = b.path("src/core/core.zig"),
        .target = target,
        .optimize = optimize,
    });
    const wire = b.createModule(.{
        .root_source_file = b.path("src/wire/wire.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "core", .module = core }},
    });
    const trompa = b.addModule("trompa", .{
        .root_source_file = b.path("src/trompa.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "core", .module = core }},
    });
    return .{ .core = core, .wire = wire, .trompa = trompa };
}
