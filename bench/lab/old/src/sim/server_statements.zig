//! The prepared statements of a session of the simulated server, by their names. The empty name is one too.
const std = @import("std");
const assert = std.debug.assert;
const limits = @import("limits.zig");
const run = @import("server_run.zig");

/// A text that the server keeps after the message that held it.
pub const Name = struct {
    bytes: [limits.statement_name_bytes_max]u8 = undefined,
    len: usize = 0,

    pub fn init(text: []const u8) Name {
        assert(text.len <= limits.statement_name_bytes_max);
        var name: Name = .{ .len = text.len };
        @memcpy(name.bytes[0..text.len], text);
        return name;
    }

    pub fn is(self: *const Name, text: []const u8) bool {
        return std.mem.eql(u8, self.bytes[0..self.len], text);
    }
};

pub const Statements = struct {
    list: [limits.statements_max]Prepared = undefined,
    count: usize = 0,

    const Prepared = struct { name: Name, command: run.Command };

    pub fn add(self: *Statements, name: []const u8, command: run.Command) void {
        assert(self.count < self.list.len and self.find(name) == null);
        self.list[self.count] = .{ .name = .init(name), .command = command };
        self.count += 1;
    }

    pub fn find(self: *const Statements, name: []const u8) ?run.Command {
        return self.list[self.place(name) orelse return null].command;
    }

    pub fn remove(self: *Statements, name: []const u8) void {
        const index = self.place(name) orelse return;
        self.count -= 1;
        self.list[index] = self.list[self.count];
    }

    fn place(self: *const Statements, name: []const u8) ?usize {
        for (self.list[0..self.count], 0..) |*item, index| {
            if (item.name.is(name)) return index;
        }
        return null;
    }
};
