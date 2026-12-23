//! The module graph of docs/design.md §3. A module can import only what this file gives it, so the
//! build enforces the direction of each import.
const std = @import("std");

/// Each module of the library. A program imports `trompa` alone.
pub const Graph = struct {
    core: *std.Build.Module,
    wire: *std.Build.Module,
    value: *std.Build.Module,
    scram: *std.Build.Module,
    tls: *std.Build.Module,
    connection: *std.Build.Module,
    pool: *std.Build.Module,
    /// The simulated server, for tests alone. No other module imports it.
    sim: *std.Build.Module,
    /// The tests of `connection` against the simulated server.
    connection_test: *std.Build.Module,
    /// The tests of `pool` against simulated servers on a simulated network.
    pool_test: *std.Build.Module,
    trompa: *std.Build.Module,
};

/// The graph of a build. A program that depends on trompa finds the modules `trompa` and `trompa_rotor` by
/// their names.
pub fn add(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) Graph {
    const graph = create(b, target, optimize);
    b.modules.put(b.graph.arena, "trompa", graph.trompa) catch @panic("OOM");
    b.modules.put(b.graph.arena, "trompa_rotor", create_driver(b, graph.trompa, target, optimize)) catch @panic("OOM");
    return graph;
}

/// The driver of a pool on a rotor loop. The build that uses it adds its own `rotor`, so that the program has
/// one rotor (docs/design.md §2).
pub fn create_driver(b: *std.Build, trompa: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const driver = create_module(b, target, optimize, "io/trompa_rotor.zig");
    driver.addImport("trompa", trompa);
    return driver;
}

/// The same graph with no name, for a tool that needs a mode of its own.
pub fn create(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) Graph {
    const core = create_module(b, target, optimize, "src/core/core.zig");
    const wire = create_module(b, target, optimize, "src/wire/wire.zig");
    wire.addImport("core", core);
    const value = create_module(b, target, optimize, "src/value/value.zig");
    value.addImport("core", core);
    value.addImport("stdx", stdx(b, target, optimize));
    const scram = create_module(b, target, optimize, "src/scram/scram.zig");
    scram.addImport("core", core);
    scram.addImport("stdx", stdx(b, target, optimize));
    const tls = create_module(b, target, optimize, "src/tls/tls.zig");
    tls.addImport("stdx", stdx(b, target, optimize));
    const connection = create_module(b, target, optimize, "src/connection/connection.zig");
    connection.addImport("core", core);
    connection.addImport("wire", wire);
    connection.addImport("value", value);
    connection.addImport("scram", scram);
    connection.addImport("tls", tls);
    const pool = create_module(b, target, optimize, "src/pool/pool.zig");
    inline for (.{ .{ "core", core }, .{ "wire", wire }, .{ "value", value }, .{ "scram", scram }, .{ "tls", tls }, .{ "stdx", stdx(b, target, optimize) }, .{ "connection", connection } }) |import| {
        pool.addImport(import[0], import[1]);
    }
    const sim = create_module(b, target, optimize, "src/sim/sim.zig");
    sim.addImport("core", core);
    sim.addImport("wire", wire);
    sim.addImport("stdx", stdx(b, target, optimize));
    const connection_test = create_module(b, target, optimize, "src/connection_test/connection_test.zig");
    inline for (.{ .{ "core", core }, .{ "wire", wire }, .{ "value", value }, .{ "scram", scram }, .{ "tls", tls }, .{ "stdx", stdx(b, target, optimize) }, .{ "connection", connection }, .{ "sim", sim } }) |import| {
        connection_test.addImport(import[0], import[1]);
    }
    const pool_test = create_module(b, target, optimize, "src/pool_test/pool_test.zig");
    inline for (.{ .{ "core", core }, .{ "value", value }, .{ "tls", tls }, .{ "stdx", stdx(b, target, optimize) }, .{ "pool", pool }, .{ "sim", sim } }) |import| {
        pool_test.addImport(import[0], import[1]);
    }
    const trompa = create_module(b, target, optimize, "src/trompa.zig");
    trompa.addImport("connection", connection);
    trompa.addImport("core", core);
    trompa.addImport("pool", pool);
    trompa.addImport("tls", tls);
    trompa.addImport("value", value);
    return .{ .core = core, .wire = wire, .value = value, .scram = scram, .tls = tls, .connection = connection, .pool = pool, .sim = sim, .connection_test = connection_test, .pool_test = pool_test, .trompa = trompa };
}

/// The one module of stdx. The options are those that colibri passes. Zig then builds one stdx for a
/// program that links both libraries (docs/design.md §2).
pub fn stdx(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const release = optimize == .ReleaseSafe;
    return b.dependency("stdx", .{ .target = target, .release = release, .crypto = true }).module("stdx");
}

pub fn create_module(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, root: []const u8) *std.Build.Module {
    return b.createModule(.{ .root_source_file = b.path(root), .target = target, .optimize = optimize });
}
