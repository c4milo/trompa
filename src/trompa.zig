//! trompa: a PostgreSQL client that owns no socket, clock, thread or allocator (docs/design.md §1).
//!
//! This file exports names and no files. A test lists each name, so a new one is on purpose.
const std = @import("std");
const core = @import("core");

pub const SqlState = core.SqlState;

test "the root exports each name of docs/design.md §4 that a step has built, and nothing else" {
    const expected = [_][]const u8{"SqlState"};
    const declarations = @typeInfo(@This()).@"struct".decls;
    try std.testing.expectEqual(expected.len, declarations.len);
    inline for (declarations, expected) |declaration, name| {
        try std.testing.expectEqualStrings(name, declaration.name);
    }
}
