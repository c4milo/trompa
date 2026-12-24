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

/// What runs trompa on a rotor loop, with the modules of the other libraries that it takes.
pub const Client = struct {
    trompa_rotor: *std.Build.Module,
    rotor: *std.Build.Module,
    cocuyo: *std.Build.Module,
    cocuyo_rotor: *std.Build.Module,
};

/// The graph of a build. A program that depends on trompa finds the module `trompa` by its name.
pub fn add(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) Graph {
    const graph = create(b, target, optimize);
    put(b, "trompa", graph.trompa);
    return graph;
}

/// The modules `trompa_rotor` and `rotor`, which a program finds by their names. Null until Zig has fetched rotor and
/// cocuyo.
pub fn add_client(b: *std.Build, trompa: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) ?Client {
    const release = optimize == .ReleaseSafe;
    // Both are asked for before either is looked at, so that Zig fetches them at once.
    const rotor_dependency = b.lazyDependency("rotor", .{ .target = target, .release = release });
    const cocuyo_dependency = b.lazyDependency("cocuyo", .{ .target = target, .release = release });
    if (rotor_dependency == null or cocuyo_dependency == null) return put_empty_client(b);
    const rotor = rotor_dependency.?.module("rotor");
    const cocuyo = cocuyo_dependency.?;
    const client: Client = .{
        .trompa_rotor = create_module(b, target, optimize, "io/trompa_rotor.zig"),
        .rotor = rotor,
        .cocuyo = cocuyo.module("cocuyo"),
        .cocuyo_rotor = cocuyo.module("cocuyo_rotor"),
    };
    const imports = [_]std.Build.Module.Import{ .{ .name = "cocuyo", .module = client.cocuyo }, .{ .name = "cocuyo_rotor", .module = client.cocuyo_rotor }, .{ .name = "stdx", .module = stdx(b, target, optimize) }, .{ .name = "trompa", .module = trompa } };
    for (imports) |import| client.trompa_rotor.addImport(import.name, import.module);
    use_rotor(client.trompa_rotor, rotor);
    put(b, "trompa_rotor", client.trompa_rotor);
    put(b, "rotor", rotor);
    return client;
}

/// The client's modules with nothing in them. Zig fetches a lazy package only after every `build.zig` has run, and the one
/// of the program asks for these modules by name. Zig then runs each `build.zig` again, with the packages.
fn put_empty_client(b: *std.Build) ?Client {
    for ([_][]const u8{ "trompa_rotor", "rotor" }) |name| put(b, name, b.createModule(.{}));
    return null;
}

/// Gives `trompa_rotor` and the resolver in it the rotor of the program, so that the program has one.
pub fn use_rotor(trompa_rotor: *std.Build.Module, rotor: *std.Build.Module) void {
    trompa_rotor.addImport("rotor", rotor);
    // The module is empty until Zig has fetched the resolver.
    if (trompa_rotor.import_table.get("cocuyo_rotor")) |resolver| resolver.addImport("rotor", rotor);
}

fn put(b: *std.Build, name: []const u8, module: *std.Build.Module) void {
    b.modules.put(b.graph.arena, name, module) catch @panic("OOM");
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
    inline for (.{ .{ "core", core }, .{ "value", value }, .{ "tls", tls }, .{ "stdx", stdx(b, target, optimize) }, .{ "connection", connection }, .{ "connection_test", connection_test }, .{ "pool", pool }, .{ "sim", sim } }) |import| {
        pool_test.addImport(import[0], import[1]);
    }
    const trompa = create_module(b, target, optimize, "src/trompa.zig");
    trompa.addImport("connection", connection);
    trompa.addImport("core", core);
    trompa.addImport("pool", pool);
    trompa.addImport("scram", scram);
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
