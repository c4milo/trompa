//! What the load generator and compare.py agree on.
const std = @import("std");

/// The keys of the requests, which are those of ../trompa/constants.zig.
pub const keys: u32 = 10_000;
pub const key_step: u32 = 7919;
/// The bins of a decade of time.
pub const bins_per_decade: f64 = 20;
/// The first part of a run is not counted.
pub const warm_ns: u64 = std.time.ns_per_s;
/// How long the generator waits for the last answers, and for the program to be ready.
pub const patience_ns: u64 = 10 * std.time.ns_per_s;
pub const ns_per_us: f64 = 1000;
