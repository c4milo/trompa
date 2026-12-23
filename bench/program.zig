//! The memory of the cases. Each program that runs them has one, and it is static, as in a program that uses trompa.
const limits = @import("limits.zig");
const query_cases = @import("query_cases.zig");
const connect_cases = @import("connect_cases.zig");

pub const Program = struct {
    row: [limits.row_bytes_max]u8,
    row_len: usize,
    /// The pool of the queries and of the load.
    queries: query_cases.Link,
    connects: connect_cases.Connects,
};
