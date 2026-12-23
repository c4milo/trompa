//! What a connection is asked to run. The caller owns the request and all that it points to, and keeps
//! them until the connection says that the request has ended.
const std = @import("std");
const assert = std.debug.assert;
const value = @import("value");
const limits = @import("limits.zig");

pub const Kind = enum {
    /// One statement, or several that share one Sync. They commit together or not at all.
    statements,
    /// A text of several statements, in the simple protocol.
    script,
    commit,
    rollback,
    /// A Sync alone. The answer shows that the server still works.
    probe,
};

/// The values of the parameters, each with its length before it.
pub const Parameters = struct { count: u16 = 0, bytes: []const u8 = "" };

pub const Part = struct {
    statement: union(enum) {
        /// A statement that the program declares, by its index. The connection prepares it once.
        declared: u8,
        /// SQL that is known only at run time. It holds no zero byte.
        dynamic: Dynamic,
        /// A COPY whose data is for the program or from it. It is the one part of its request.
        copy: Copy,
    },
    parameters: Parameters = .{},

    pub const Dynamic = struct { sql: []const u8, type_ids: []const u32 };
    pub const Copy = struct {
        sql: []const u8,
        /// For a load: a query with the same columns, which the server describes first.
        check: ?*const value.Description = null,
    };
};

pub const Request = struct {
    kind: Kind,
    /// The BEGIN that goes out before the first statement, with its options.
    begin: ?[]const u8 = null,
    is_in_transaction: bool = false,
    /// Whether each part has an end of its own. The parts share one Sync all the same, so the server runs none
    /// after one that fails, nor after a BEGIN that fails.
    is_bundle: bool = false,
    /// Whether it only asks how far the server is in its log. It can go out together with the request before it or behind
    /// it, and each has a transaction of its own.
    reads_position: bool = false,
    parts: []const Part = &.{},
    /// The text of a script. It holds no zero byte.
    script: []const u8 = "",

    /// The COPY that the request is, or null.
    pub fn copy(self: *const Request) ?*const Part.Copy {
        if (self.parts.len != 1) return null;
        return if (self.parts[0].statement == .copy) &self.parts[0].statement.copy else null;
    }

    /// The caller checks what a program gives, so a request that breaks these rules is an error of trompa.
    pub fn check(self: *const Request) void {
        assert(self.parts.len <= limits.batch_statements_max);
        assert((self.kind == .statements) == (self.parts.len > 0));
        assert(!self.is_bundle or (self.is_in_transaction and self.kind == .statements));
        assert(self.begin == null or (self.is_in_transaction and self.kind == .statements));
        assert(!self.is_bundle or self.copy() == null);
        assert(!self.reads_position or (self.kind == .statements and !self.is_in_transaction and self.copy() == null));
        assert(self.is_in_transaction == (self.kind == .commit or self.kind == .rollback) or self.kind == .statements);
    }
};
