//! One case of the benchmark. `bench.zig` times it, and `count.zig` runs it for a counter of instructions.
const Program = @import("program.zig").Program;

pub const Case = struct {
    name: []const u8,
    /// How often one sample runs it, so that a sample takes milliseconds.
    iterations: u32,
    /// Runs once, before all.
    setup: *const fn (*Program) void,
    run: *const fn (*Program) void,
};
