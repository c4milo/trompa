//! Rows that lie in the input of a connection (docs/design.md §4, "Events").
const std = @import("std");
const assert = std.debug.assert;
const wire = @import("wire");

pub const Rows = struct {
    /// The statement of the request that gives the rows.
    part: u8,
    /// The type of each column, for SQL that is known only at run time. A declared statement has its own.
    column_type_ids: []const u32,
    /// Whole messages, each a "DataRow" that the connection has checked.
    messages: []const u8,

    /// The next row, or null after the last one.
    pub fn next(self: *Rows) ?wire.row.Row {
        if (self.messages.len == 0) return null;
        const found = wire.frame.next(self.messages, self.messages.len) catch unreachable;
        assert(found.frame.tag == .data_row);
        self.messages = self.messages[found.frame.bytes()..];
        return wire.row.Row.parse(found.frame.body) catch unreachable;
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
