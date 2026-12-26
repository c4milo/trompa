//! What a client asks for before a server sends its changes (docs/specs/protocol.sgml, "Streaming Replication Protocol").
//! Each command is a "Query". A connection for replication takes SQL in the same way.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const wire = @import("wire");
const limits = @import("../limits.zig");
const Position = core.Position;
const Writer = core.Writer;

/// The name of a slot or of a publication.
pub const Name = struct {
    bytes: [limits.name_bytes_max]u8,
    count: usize,

    /// The caller has checked the length, and that the text holds no zero byte.
    pub fn of(text: []const u8) Name {
        assert(text.len > 0 and core.reader.string_len(text) == null);
        var name: Name = .{ .bytes = undefined, .count = text.len };
        @memcpy(name.bytes[0..text.len], text);
        return name;
    }

    pub fn view(self: *const Name) []const u8 {
        return self.bytes[0..self.count];
    }
};

/// Asks which server this is, and how far it is.
pub fn identify(writer: *Writer) Writer.Error!void {
    return write(writer, &.{.{ .sql = "IDENTIFY_SYSTEM" }});
}

/// Asks for the slot, for the limit of the log that a slot keeps, and for the publication. The answer has one row, also
/// when the server has none of them. It also turns off `transaction_timeout`, which would end the session in the middle of a long
/// transaction or of a snapshot. PostgreSQL 17 added it, and an older server refuses it in the startup message.
pub fn check(writer: *Writer, slot: *const Name, publication: *const Name) Writer.Error!void {
    return write(writer, &.{
        .{ .sql = "SELECT s.slot_name, s.confirmed_flush_lsn, s.wal_status, " ++
            "(SELECT setting FROM pg_catalog.pg_settings WHERE name = 'max_slot_wal_keep_size'), " ++
            "(SELECT pg_catalog.set_config(name, '0', false) FROM pg_catalog.pg_settings WHERE name = 'transaction_timeout'), " ++
            "EXISTS (SELECT FROM pg_catalog.pg_publication WHERE pubname = " },
        .{ .text = publication.view() },
        .{ .sql = ") FROM (VALUES (1)) AS one LEFT JOIN pg_catalog.pg_replication_slots AS s ON s.slot_name = " },
        .{ .text = slot.view() },
    });
}

/// Asks where the server's log left that of an earlier primary.
pub fn history(writer: *Writer, timeline: u32) Writer.Error!void {
    return write(writer, &.{ .{ .sql = "TIMELINE_HISTORY " }, .{ .number = timeline } });
}

/// Asks for a slot at the end of the log, and for a snapshot of the database at that place. Another transaction can take the
/// snapshot until this session ends or gets its next command. The options came in this form with PostgreSQL 15.
pub fn make_slot(writer: *Writer, slot: *const Name) Writer.Error!void {
    return write(writer, &.{
        .{ .sql = "CREATE_REPLICATION_SLOT " },
        .{ .identifier = slot.view() },
        .{ .sql = " LOGICAL pgoutput (SNAPSHOT 'export')" },
    });
}

/// How the server writes the values of a row.
pub const ValueForm = enum { text, binary };

/// Asks for each change of the publication after `position`. `binary` came with PostgreSQL 14.
pub fn start(writer: *Writer, slot: *const Name, publication: *const Name, position: Position, form: ValueForm) Writer.Error!void {
    return write(writer, &.{
        .{ .sql = "START_REPLICATION SLOT " },
        .{ .identifier = slot.view() },
        .{ .sql = " LOGICAL " },
        .{ .position = position },
        .{ .sql = " (proto_version '1', binary '" },
        .{ .sql = if (form == .binary) "true" else "false" },
        .{ .sql = "', publication_names '" },
        .{ .quoted_identifier = publication.view() },
        .{ .sql = "')" },
    });
}

const Piece = union(enum) {
    sql: []const u8,
    /// A constant of SQL, in the form that reads the same under each setting of the server.
    text: []const u8,
    identifier: []const u8,
    /// An identifier in the constant of a command. The parser of the commands has no backslash (repl_scanner.l).
    quoted_identifier: []const u8,
    number: u32,
    position: Position,
};

fn write(writer: *Writer, pieces: []const Piece) Writer.Error!void {
    const message = try wire.client.Open.begin(writer, .query);
    errdefer message.discard();
    for (pieces) |*piece| try write_piece(writer, piece);
    try writer.int(u8, 0);
    message.end();
}

fn write_piece(writer: *Writer, piece: *const Piece) Writer.Error!void {
    var digits: [limits.position_digits_max]u8 = undefined;
    switch (piece.*) {
        .sql => |sql| try writer.put(sql),
        .text => |text| {
            try writer.put("E'");
            try put_doubled(writer, text, "'\\");
            try writer.put("'");
        },
        .identifier => |text| try put_identifier(writer, text, "\""),
        .quoted_identifier => |text| try put_identifier(writer, text, "\"'"),
        .number => |number| try writer.put(std.fmt.bufPrint(&digits, "{d}", .{number}) catch unreachable),
        .position => |position| try writer.put(std.fmt.bufPrint(&digits, "{f}", .{position}) catch unreachable),
    }
}

fn put_identifier(writer: *Writer, text: []const u8, doubled: []const u8) Writer.Error!void {
    try writer.put("\"");
    try put_doubled(writer, text, doubled);
    try writer.put("\"");
}

/// Writes `text`, with each byte of `doubled` twice.
fn put_doubled(writer: *Writer, text: []const u8, doubled: []const u8) Writer.Error!void {
    for (text) |byte| {
        if (std.mem.indexOfScalar(u8, doubled, byte) != null) try writer.int(u8, byte);
        try writer.int(u8, byte);
    }
}

// Tests.

const testing = std.testing;
const buffer_bytes: usize = 1024;

fn sql_of(writer: *const Writer) []const u8 {
    const message = writer.written();
    assert(message[0] == 'Q' and message[message.len - 1] == 0);
    return message[wire.constants.header_bytes .. message.len - 1];
}

test "a replication starts behind what the program has stored" {
    var buffer: [buffer_bytes]u8 = undefined;
    var writer: Writer = .init(&buffer);
    try start(&writer, &.of("search"), &.of("items"), @enumFromInt(0x16_b374_d848), .binary);
    try testing.expectEqualStrings("START_REPLICATION SLOT \"search\" LOGICAL 16/B374D848 (proto_version '1', binary 'true', publication_names '\"items\"')", sql_of(&writer));
    writer = .init(&buffer);
    try start(&writer, &.of("search"), &.of("items"), @enumFromInt(1), .text);
    try testing.expectEqualStrings("START_REPLICATION SLOT \"search\" LOGICAL 0/1 (proto_version '1', binary 'false', publication_names '\"items\"')", sql_of(&writer));
    writer = .init(&buffer);
    try make_slot(&writer, &.of("search"));
    try testing.expectEqualStrings("CREATE_REPLICATION_SLOT \"search\" LOGICAL pgoutput (SNAPSHOT 'export')", sql_of(&writer));
    writer = .init(&buffer);
    try history(&writer, 3);
    try testing.expectEqualStrings("TIMELINE_HISTORY 3", sql_of(&writer));
    writer = .init(&buffer);
    try identify(&writer);
    try testing.expectEqualStrings("IDENTIFY_SYSTEM", sql_of(&writer));
}

test "a name cannot end the text that holds it" {
    var buffer: [buffer_bytes]u8 = undefined;
    var writer: Writer = .init(&buffer);
    const publication: Name = .of("it's \"a\\b\"");
    try start(&writer, &.of("s"), &publication, @enumFromInt(0), .binary);
    try testing.expect(std.mem.endsWith(u8, sql_of(&writer), "publication_names '\"it''s \"\"a\\b\"\"\"')"));
    writer = .init(&buffer);
    try check(&writer, &.of("s"), &publication);
    try testing.expect(std.mem.indexOf(u8, sql_of(&writer), "pubname = E'it''s \"a\\\\b\"') FROM") != null);
    try testing.expect(std.mem.endsWith(u8, sql_of(&writer), "s.slot_name = E's'"));
}

test "the longest command has its limit, and one with no space writes nothing" {
    var buffer: [limits.replication_command_bytes_max]u8 = undefined;
    const longest: Name = .of("'" ** limits.name_bytes_max);
    var writer: Writer = .init(&buffer);
    try check(&writer, &longest, &longest);
    try testing.expect(writer.written().len > buffer.len / 2);
    writer = .init(&buffer);
    try start(&writer, &longest, &longest, @enumFromInt(std.math.maxInt(u64)), .text);
    var small: Writer = .init(buffer[0..20]);
    try testing.expectError(error.NoSpaceLeft, history(&small, 1));
    try testing.expectEqual(0, small.written().len);
}
