//! The work that each program of the comparison does. compare.py makes the rows, and it says the same to the other
//! programs.
const std = @import("std");

/// The keys that a request asks for are 1 to `keys`. The table has more rows, so that each key has 100 rows from it on.
pub const keys: u32 = 10_000;
/// A prime, so that the keys come in no order that the server's memory knows.
pub const key_step: u32 = 7919;
/// The rows of the statement `many`.
pub const many_rows: u32 = 100;
/// The rows of one load of the work `copy`.
pub const copy_rows: u32 = 1000;
/// The email has 22 bytes and the name has 11, in each row.
pub const text_bytes: u64 = 33;
pub const email_bytes: usize = 22;
pub const name_bytes: usize = 11;
/// 2026-01-01 at midnight, in Unix seconds. The row with the id `n` was made `n` seconds later.
pub const first_second: i64 = 1_767_225_600;
/// No request takes as long.
pub const request_timeout: std.Io.Duration = .fromSeconds(60);
/// The connections open within this, or the program ends.
pub const open_ns_max: u64 = 20 * std.time.ns_per_s;
/// A tick ends after this, so that the program sees that time has passed.
pub const open_tick_ns: u64 = 100 * std.time.ns_per_ms;
