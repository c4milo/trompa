//! `zig build fuzz-pool -- [<count> [<first seed>]]`: runs programs that a seed chooses on a pool, with a network
//! that a seed breaks (docs/design.md §13). A seed that fails is a test. `zig build test` runs the first seeds.
const std = @import("std");
const pool_test = @import("pool_test");

const count_default: u64 = 10_000;

pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    const count = if (arguments.len > 1) try std.fmt.parseInt(u64, arguments[1], 10) else count_default;
    const first = if (arguments.len > 2) try std.fmt.parseInt(u64, arguments[2], 10) else 0;
    var trusted: pool_test.random.Trusted = undefined;
    try trusted.load(.good);
    for (first..first + count) |seed| _ = try pool_test.random.run_seed(seed, &trusted);
    std.debug.print("fuzz-pool: {d} seeds from {d}\n", .{ count, first });
}
