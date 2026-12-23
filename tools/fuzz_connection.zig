//! `zig build fuzz-connection -- [<count> [<first seed>]]`: runs a connection against the simulated server,
//! with both streams cut, ended and changed at places that a seed chooses (docs/design.md §13). A seed that
//! fails is a test. `zig build test` runs the first seeds.
const std = @import("std");
const connection_test = @import("connection_test");

const count_default: u64 = 100_000;

pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    const count = if (arguments.len > 1) try std.fmt.parseInt(u64, arguments[1], 10) else count_default;
    const first = if (arguments.len > 2) try std.fmt.parseInt(u64, arguments[2], 10) else 0;
    var fixture: connection_test.random.Fixture = undefined;
    try fixture.load(.good, .web);
    for (first..first + count) |seed| try connection_test.random.run_seed(seed, &fixture);
    std.debug.print("fuzz-connection: {d} seeds from {d}\n", .{ count, first });
}
