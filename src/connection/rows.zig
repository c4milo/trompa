//! Rows that lie in the input of a connection (docs/design.md §4, "Events").
const std = @import("std");
const assert = std.debug.assert;
const wire = @import("wire");

pub const Rows = struct {
    /// The statement of the request that gives the rows.
    part: u8,
    /// The type of each column, for SQL that is known only at run time. A declared statement has its own.
    column_type_ids: []const u32,
    /// How many columns each row must have.
    column_count: usize,
    /// Whole messages, each a "DataRow". What a row holds is checked once: when it is taken, or by `finish`.
    messages: []const u8,
    /// Whether a row broke the protocol. No row comes after it, and the connection then closes.
    is_broken: bool = false,

    /// The next row, or null after the last one.
    pub fn next(self: *Rows) ?wire.row.Row {
        const row = self.take() orelse return null;
        return if (self.refuses(&row)) null else row;
    }

    /// The same for a caller that looks at each value itself, and asks `refuses` when one is wrong.
    pub inline fn take(self: *Rows) ?wire.row.Row {
        if (self.messages.len == 0) return null;
        const taken = wire.row.take(self.messages);
        self.messages = taken.rest;
        if (taken.row.column_count == self.column_count) return taken.row;
        self.end_broken();
        return null;
    }

    /// Whether a row that was taken breaks the protocol, and not only the type of a column.
    pub fn refuses(self: *Rows, row: *const wire.row.Row) bool {
        if (row.holds_its_values()) return false;
        self.end_broken();
        return true;
    }

    /// Takes the rows that nobody took. False says that a row broke the protocol.
    pub fn finish(self: *Rows) bool {
        // Each pass takes a byte at least.
        for (0..self.messages.len + 1) |_| {
            if (self.next() == null) return !self.is_broken;
        }
        unreachable;
    }

    fn end_broken(self: *Rows) void {
        self.messages = self.messages[self.messages.len..];
        self.is_broken = true;
    }
};

/// Reads the data that the server sends for a COPY. It lies in the input of a connection.
pub const CopyReader = struct {
    /// For trompa alone. Whole messages, each a "CopyData".
    internal: struct { messages: []const u8 },

    /// The next row in the format of the COPY, or null after the last one of this event. A header of the format, or its
    /// trailer, can come with a row or alone.
    pub fn next(self: *CopyReader) ?[]const u8 {
        const messages = self.internal.messages;
        if (messages.len == 0) return null;
        const found = wire.frame.next(messages, messages.len) catch unreachable;
        assert(found.frame.tag == .copy_data);
        self.internal.messages = messages[found.frame.bytes()..];
        return found.frame.body;
    }
};
