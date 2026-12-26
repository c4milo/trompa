//! Programs that a seed chooses, on a network that a seed breaks. `tools/fuzz_pool.zig` runs more seeds.
const std = @import("std");
const testing = std.testing;
const constants = @import("constants.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const Program = @import("random_program.zig").Program;
pub const Trusted = @import("trusted.zig").Trusted;

/// Fails when a program learns something false, or when it waits for ever. It must also learn the same when each turn of the
/// pool looks at each connection. If not, the pool did not see that a connection changed.
pub fn run_seed(seed: u64, trusted: *Trusted) !void {
    errdefer std.debug.print("the seed is {d}\n", .{seed});
    try testing.expectEqual(try run_program(seed, true, trusted), try run_program(seed, false, trusted));
}

/// Returns the trace of the run.
fn run_program(seed: u64, is_thorough: bool, trusted: *Trusted) !u64 {
    var program: Program = undefined;
    try program.init(seed, is_thorough, trusted);
    // The time between two calls is short in some programs, and long in others.
    const paces_ns = [_]u64{ 1, limits.delay_ns_max, fixtures.second_ns, limits.think_ns_max };
    // With another pace, a transaction ends before the network has its first bytes, or after its time.
    const think_ns = if (program.is_nested) fixtures.second_ns else paces_ns[program.draw.below(paces_ns.len)];
    for (0..program.draw.below(limits.program_steps_max)) |_| {
        try program.act();
        try program.source.act(&program.pool, &program.network, &program.draw, &program.log);
        try program.replication.act(&program.pool, &program.network.database.log, &program.draw, program.now());
        program.network.is_quiet = false;
        _ = try program.network.step(program.now() + program.draw.below(think_ns));
        try program.take_events();
        try program.check_handshakes();
    }
    if (!program.draw.once_in(constants.few)) {
        program.heal();
        try program.settle();
    }
    try program.close();
    try program.check();
    return std.hash.int(program.ledger.trace ^ program.network.steps);
}

const seeds: u64 = 1_000;
const repeated_seeds: u64 = 20;

test "no program learns something false, and each request ends" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    for (0..seeds) |seed| try run_seed(seed, &trusted);
}

test "one seed gives one run" {
    var trusted: Trusted = undefined;
    try trusted.load(.good);
    for (0..repeated_seeds) |seed| try testing.expectEqual(try run_program(seed, false, &trusted), try run_program(seed, false, &trusted));
}
