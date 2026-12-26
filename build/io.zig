//! What runs trompa on real sockets in trompa's own build: the tests of `trompa_rotor`, and the example programs.
const std = @import("std");
const modules = @import("modules.zig");
const Import = std.Build.Module.Import;

/// The example programs. `zig build examples` installs them, and a check runs each one.
const examples = [_][]const u8{ "one_query", "answer_later", "compare_and_swap", "load_items", "job_queue", "logs_and_traces", "token_login", "certificate_login", "read_from_replica", "follow_changes", "run_migrations", "nearest_shops", "order_with_coupon", "attached_client" };

/// Each Zig file of `examples/`. The README shows pieces of them alone (tools/readme_examples.zig).
pub const example_files = [_][]const u8{
    "examples/answer_later.zig",
    "examples/certificate_login.zig",
    "examples/common.zig",
    "examples/compare_and_swap.zig",
    "examples/follow_changes.zig",
    "examples/job_queue.zig",
    "examples/load_items.zig",
    "examples/logs_and_traces.zig",
    "examples/nearest_shops.zig",
    "examples/one_query.zig",
    "examples/order_with_coupon.zig",
    "examples/read_from_replica.zig",
    "examples/run_migrations.zig",
    "examples/attached_client.zig",
    "examples/token_login.zig",
    "examples/consumer/build.zig",
};

/// Each backend of rotor that a machine can have. A process runs one, so each has its own test program.
const linux_backends = [_][]const u8{ "io_uring", "epoll" };
const darwin_backends = [_][]const u8{"kqueue"};

pub const Options = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    graph: modules.Graph,
    client: modules.Client,
    /// The step that runs each test.
    test_step: *std.Build.Step,
    /// The step that runs the tests of this file alone.
    narrow_step: *std.Build.Step,
};

pub fn add(b: *std.Build, options: Options) void {
    const rotor = options.client.rotor;
    const driver = options.client.trompa_rotor;
    const stdx = modules.stdx(b, options.target, options.optimize);
    const loopback = modules.create_module(b, options.target, options.optimize, "io/loopback/loopback.zig");
    add_imports(loopback, &.{ .{ .name = "rotor", .module = rotor }, .{ .name = "sim", .module = options.graph.sim } });
    const imports: []const Import = &.{
        .{ .name = "cocuyo", .module = options.client.cocuyo },
        .{ .name = "cocuyo_rotor", .module = options.client.cocuyo_rotor },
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
    add_imports(check_module, &.{ .{ .name = "loopback", .module = loopback }, .{ .name = "rotor", .module = rotor }, .{ .name = "sim", .module = options.graph.sim }, .{ .name = "stdx", .module = stdx }, .{ .name = "trompa", .module = options.graph.trompa } });
    const check = b.addExecutable(.{ .name = "check_examples", .root_module = check_module });
    const programs = add_examples(b, options, imports);
    add_server_check(b, options, imports);
    if (options.target.result.os.tag == .linux) add_competitors(b, options, imports);
    add_consumer(b, options);
    add_excerpts(b, options);
    for (backends) |backend| {
        const run = b.addRunArtifact(check);
        run.addArg(backend);
        run.addFileArg(b.path("src/sim/certificates/root.pem"));
        for (programs) |program| run.addArtifactArg(program);
        // The files of the program that logs in with a certificate.
        for ([_][]const u8{ "for_a_client.pem", "for_a_client.key.pem" }) |name| run.addFileArg(b.path(b.fmt("src/sim/certificates/{s}", .{name})));
        // The file of the program that logs in with a token. tools/check_examples.zig has the same text.
        run.addFileArg(b.addWriteFiles().add("token", "ZXhhbXBsZQ.dG9rZW4\n"));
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

/// trompa's side of the comparison with other libraries, and the load generator. bench/competitors/compare.py runs
/// them, on Linux alone.
fn add_competitors(b: *std.Build, options: Options, imports: []const Import) void {
    const common = modules.create_module(b, options.target, options.optimize, "examples/common.zig");
    add_imports(common, imports);
    const client = modules.create_module(b, options.target, options.optimize, "bench/competitors/trompa/client.zig");
    add_imports(client, imports);
    client.addImport("common", common);
    const load = modules.create_module(b, options.target, options.optimize, "bench/competitors/load/load.zig");
    const install = b.step("competitors", "Build trompa's side of bench/competitors/compare.py, into zig-out/bin");
    for ([_][]const u8{ "trompa_client", "load" }, [_]*std.Build.Module{ client, load }) |name, module| {
        const program = b.addExecutable(.{ .name = name, .root_module = module });
        // A change that a program does not compile with is found without a comparison.
        options.test_step.dependOn(&program.step);
        install.dependOn(&b.addInstallArtifact(program, .{}).step);
    }
}

/// Follows the README's steps to install trompa: examples/consumer depends on this tree and builds an example, once
/// with trompa's rotor and once with its own. The nested build reads the tree through its dependency, which this build
/// does not see, so it runs each time.
fn add_consumer(b: *std.Build, options: Options) void {
    for ([_][]const u8{ "-Down-rotor=false", "-Down-rotor=true" }) |option| add_consumer_build(b, options, option);
}

fn add_consumer_build(b: *std.Build, options: Options, option: []const u8) void {
    const run = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "--build-file" });
    run.addFileArg(b.path("examples/consumer/build.zig"));
    run.addArg("--cache-dir");
    _ = run.addOutputDirectoryArg("consumer_cache");
    run.addArg("--prefix");
    _ = run.addOutputDirectoryArg("consumer");
    run.addPrefixedFileArg("-Dprogram=", b.path("examples/one_query.zig"));
    run.addArg(option);
    run.has_side_effects = true;
    options.test_step.dependOn(&run.step);
    options.narrow_step.dependOn(&run.step);
}

/// The test that holds the README's code to the programs of `examples/`.
fn add_excerpts(b: *std.Build, options: Options) void {
    const module = b.createModule(.{ .root_source_file = b.path("tools/readme_examples.zig"), .target = b.graph.host, .optimize = .Debug });
    for (example_files ++ [_][]const u8{"README.md"}) |file| module.addAnonymousImport(file, .{ .root_source_file = b.path(file) });
    add_test(b, options, "readme_examples", module);
}

fn add_imports(module: *std.Build.Module, imports: []const Import) void {
    for (imports) |import| module.addImport(import.name, import.module);
}

fn add_test(b: *std.Build, options: Options, name: []const u8, module: *std.Build.Module) void {
    const run = &b.addRunArtifact(b.addTest(.{ .name = name, .root_module = module })).step;
    options.test_step.dependOn(run);
    options.narrow_step.dependOn(run);
}
