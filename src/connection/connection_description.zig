//! Whether the types that a server describes are those that the program declares (docs/design.md §6 and §11).
const std = @import("std");
const assert = std.debug.assert;
const value = @import("value");
const wire = @import("wire");
const Connection = @import("connection.zig").Connection;
const ParameterDescription = wire.description.ParameterDescription;
const RowDescription = wire.description.RowDescription;

/// The statement that the server describes or runs, or null for SQL that is known only at run time.
pub fn description_of(self: *const Connection) ?*const value.Description {
    const pending = &self.queue[0];
    const parts = pending.request.parts;
    if (pending.progress.part >= parts.len) return null;
    return switch (parts[pending.progress.part].statement) {
        .declared => |index| &self.statements[index],
        .dynamic => null,
        .copy => |*copy| copy.check,
    };
}

pub fn are_parameters_right(self: *const Connection, described: *const ParameterDescription) bool {
    // The query with the names has no parameter.
    if (self.queue[0].progress.expects == .names_parameters) return described.count() == 0;
    const description = description_of(self) orelse return true;
    if (described.count() != description.parameters.len) return false;
    for (description.parameters, 0..) |*parameter, index| {
        if (!parameter.accepts(described.type_id(@intCast(index)), &self.named_ids)) return false;
    }
    return true;
}

pub fn are_columns_right(self: *Connection, described: *const RowDescription) bool {
    var columns = described.columns();
    const description = description_of(self) orelse {
        self.column_count = described.column_count;
        for (0..@min(described.column_count, self.column_type_ids.len)) |index| self.column_type_ids[index] = columns.take().type_id;
        return true;
    };
    if (self.queue[0].progress.expects == .names_columns) return take_names(self, description.named, &columns);
    if (described.column_count != description.columns.len) return false;
    for (description.columns) |*column| {
        if (!column.accepts(columns.take().type_id, &self.named_ids)) return false;
    }
    return true;
}

/// Keeps the id of each name. The columns are those of `value`'s `names_sql`: one for each name, and behind that of a composite
/// type one for each of its attributes.
fn take_names(self: *Connection, named: []const value.NamedType, columns: *wire.description.Columns) bool {
    assert(named.len <= self.named_ids.len);
    for (named, 0..) |*one, place| {
        if (columns.left <= one.attributes.len) return false;
        self.named_ids[place] = columns.take().type_id;
        for (one.attributes) |*attribute| {
            const column = columns.take();
            // The names of the types before this one have their ids.
            if (!std.mem.eql(u8, column.name, attribute.name) or !attribute.accepts(column.type_id, self.named_ids[0..place])) return false;
        }
    }
    return columns.left == 0;
}
