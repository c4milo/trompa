//! What runs trompa on real sockets: the tests of `trompa_rotor`, and the example programs. trompa's own build
//! asks for rotor and for cocuyo here alone, and it gives `trompa_rotor` its rotor as a program does.
const std = @import("std");
const modules = @import("modules.zig");
const Import = std.Build.Module.Import;

/// The example programs. `zig build examples` installs them, and a check runs each one.
const examples = [_][]const u8{ "one_query", "answer_later", "compare_and_swap" };

/// Each backend of rotor that a machine can have. A process runs one, so each has its own test program.
const linux_backends = [_][]const u8{ "io_uring", "epoll" };
const darwin_backends = [_][]const u8{"kqueue"};

pub const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    graph: modules.Graph,
    /// The step that runs each test.
    test_step: *std.Build.Step,
    /// The step that runs the tests of this file alone.
    narrow_step: *std.Build.Step,
};

pub fn add(b: *std.Build, options: Options) void {
    const release = options.optimize == .ReleaseSafe;
    const rotor_dependency = b.lazyDependency("rotor", .{ .target = options.target, .release = release });
    const cocuyo_dependency = b.lazyDependency("cocuyo", .{ .target = options.target, .release = release });
    // Zig fetches what is missing, and then runs the build again.
    const rotor = (rotor_dependency orelse return).module("rotor");
    const cocuyo = cocuyo_dependency orelse return;
    const resolver = cocuyo.module("cocuyo_rotor");
    resolver.addImport("rotor", rotor);
    const driver = b.modules.get("trompa_rotor").?;
    driver.addImport("rotor", rotor);

    const stdx = modules.stdx(b, options.target, options.optimize);
    const loopback = modules.create_module(b, options.target, options.optimize, "io/loopback/loopback.zig");
    add_imports(loopback, &.{ .{ .name = "rotor", .module = rotor }, .{ .name = "sim", .module = options.graph.sim } });
    const imports: []const Import = &.{
        .{ .name = "cocuyo", .module = cocuyo.module("cocuyo") },
        .{ .name = "cocuyo_rotor", .module = resolver },
        .{ .name = "rotor", .module = rotor },
        .{ .name = "stdx", .module = stdx },
        .{ .name = "trompa", .module = options.graph.trompa },
        .{ .name = "trompa_rotor", .module = driver },
    };

    add_test(b, options, "trompa_rotor", driver);
    add_test(b, options, "loopback", loopback);
    const backends: []const []const u8 = if (options.target.result.os.tag == .linux) &linux_backends else &darwin_backends;
    for (backends) |backend| {
        const driver_test = modules.create_module(b, options.target, options.optimize, "io/driver_test/driver_test.zig");
        add_imports(driver_test, imports);
        add_imports(driver_test, &.{ .{ .name = "loopback", .module = loopback }, .{ .name = "sim", .module = options.graph.sim } });
        const settings = b.addOptions();
        settings.addOption([]const u8, "backend", backend);
        driver_test.addOptions("settings", settings);
        add_test(b, options, b.fmt("driver_test_{s}", .{backend}), driver_test);
    }

    const check_module = modules.create_module(b, options.target, options.optimize, "tools/check_examples.zig");
    add_imports(check_module, &.{ .{ .name = "loopback", .module = loopback }, .{ .name = "rotor", .module = rotor }, .{ .name = "sim", .module = options.graph.sim }, .{ .name = "stdx", .module = stdx } });
    const check = b.addExecutable(.{ .name = "check_examples", .root_module = check_module });
    const programs = add_examples(b, options, imports);
    add_server_check(b, options, imports);
    for (backends) |backend| {
        const run = b.addRunArtifact(check);
        run.addArg(backend);
        run.addFileArg(b.path("src/sim/certificates/root.pem"));
        for (programs) |program| run.addArtifactArg(program);
        run.expectExitCode(0);
        options.test_step.dependOn(&run.step);
        options.narrow_step.dependOn(&run.step);
    }
}

fn add_examples(b: *std.Build, options: Options, imports: []const Import) [examples.len]*std.Build.Step.Compile {
    const install = b.step("examples", "Build the example programs into zig-out/bin");
    var programs: [examples.len]*std.Build.Step.Compile = undefined;
    for (examples, &programs) |name, *program| {
        const module = modules.create_module(b, options.target, options.optimize, b.fmt("examples/{s}.zig", .{name}));
        add_imports(module, imports);
        program.* = b.addExecutable(.{ .name = name, .root_module = module });
        install.dependOn(&b.addInstallArtifact(program.*, .{}).step);
    }
    return programs;
}

/// The program that tools/check_servers.py runs against real servers. It has the loop and the configuration of the
/// examples.
fn add_server_check(b: *std.Build, options: Options, imports: []const Import) void {
    const common = modules.create_module(b, options.target, options.optimize, "examples/common.zig");
    add_imports(common, imports);
    const module = modules.create_module(b, options.target, options.optimize, "tools/server_check/server_check.zig");
    add_imports(module, imports);
    module.addImport("common", common);
    const program = b.addExecutable(.{ .name = "server_check", .root_module = module });
    // A change that the checks do not compile with is found without a server.
    options.test_step.dependOn(&program.step);
    b.step("server-check", "Build the program that tools/check_servers.py runs, into zig-out/bin").dependOn(&b.addInstallArtifact(program, .{}).step);
}

fn add_imports(module: *std.Build.Module, imports: []const Import) void {
    for (imports) |import| module.addImport(import.name, import.module);
}

fn add_test(b: *std.Build, options: Options, name: []const u8, module: *std.Build.Module) void {
    const run = &b.addRunArtifact(b.addTest(.{ .name = name, .root_module = module })).step;
    options.test_step.dependOn(run);
    options.narrow_step.dependOn(run);
}
