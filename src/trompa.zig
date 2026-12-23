//! trompa: a PostgreSQL client that owns no socket, clock, thread or allocator (docs/design.md §1).
//!
//! This file exports names and no files. A test lists each name, so a new one is on purpose.
const std = @import("std");
const connection = @import("connection");
const core = @import("core");
const value = @import("value");

pub const Cause = core.Cause;
pub const Outcome = core.Outcome;
pub const ServerError = connection.ServerError;
pub const SqlState = core.SqlState;

pub const Statement = value.Statement;
pub const Value = value.Value;
pub const Array = value.Array;
pub const Bytes = value.Bytes;
pub const Jsonb = value.Jsonb;
pub const Timestamp = value.Timestamp;
pub const Uuid = value.Uuid;

comptime {
    // This runs the comptime block of `value`, whatever the program uses.
    _ = value;
}

test "the root exports each name of docs/design.md §4 that a step has built, and nothing else" {
    const expected = [_][]const u8{ "Cause", "Outcome", "ServerError", "SqlState", "Statement", "Value", "Array", "Bytes", "Jsonb", "Timestamp", "Uuid" };
    const declarations = @typeInfo(@This()).@"struct".decls;
    try std.testing.expectEqual(expected.len, declarations.len);
    inline for (declarations, expected) |declaration, name| {
        try std.testing.expectEqualStrings(name, declaration.name);
    }
}
