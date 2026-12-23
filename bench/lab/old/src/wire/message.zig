//! Each message of a server as a value (protocol.sgml, "Message Formats"). The slices of a value are in
//! the input, so they are valid as long as the input is.
const std = @import("std");
const core = @import("core");
const constants = @import("constants.zig");
const frame_module = @import("frame.zig");
const session = @import("session.zig");
const description = @import("description.zig");
const Authentication = @import("authentication.zig").Authentication;
const CommandTag = @import("command_tag.zig").CommandTag;
const CopyStart = @import("copy.zig").CopyStart;
const Report = @import("report.zig").Report;
const Row = @import("row.zig").Row;

pub const Error = core.Reader.Error;

pub const Message = union(frame_module.Tag) {
    authentication: Authentication,
    backend_key_data: session.CancelKey,
    bind_complete,
    close_complete,
    command_complete: CommandTag,
    copy_both_response: CopyStart,
    copy_data: []const u8,
    copy_done,
    copy_in_response: CopyStart,
    copy_out_response: CopyStart,
    data_row: Row,
    empty_query_response,
    error_response: Report,
    negotiate_protocol_version: session.VersionNegotiation,
    no_data,
    notice_response: Report,
    notification_response: session.Notification,
    parameter_description: description.ParameterDescription,
    parameter_status: session.Setting,
    parse_complete,
    portal_suspended,
    ready_for_query: session.TransactionStatus,
    row_description: description.RowDescription,

    pub fn parse(frame: *const frame_module.Frame) Error!Message {
        switch (frame.tag) {
            .copy_data => return .{ .copy_data = frame.body },
            inline else => |tag| {
                const Payload = @FieldType(Message, @tagName(tag));
                if (Payload != void) return @unionInit(Message, @tagName(tag), try Payload.parse(frame.body));
                if (frame.body.len != 0) return error.Malformed;
                return @unionInit(Message, @tagName(tag), {});
            },
        }
    }
};

// Tests. Each reads a message that PostgreSQL sent (`fixtures.zig`).

const testing = std.testing;
const fixtures = @import("fixtures.zig");

fn parse_fixture(bytes: []const u8) !Message {
    const found = try frame_module.next(bytes, bytes.len);
    try testing.expectEqual(bytes.len, found.frame.bytes());
    return Message.parse(&found.frame);
}

test "PostgreSQL's messages of a login" {
    const negotiation = (try parse_fixture(fixtures.negotiate_protocol_version)).negotiate_protocol_version;
    try testing.expectEqual(constants.protocol_3_0, negotiation.version);
    try testing.expectEqual(@as(u32, 1), negotiation.option_count);
    const cleartext = (try parse_fixture(fixtures.authentication_sasl)).authentication.sasl;
    try testing.expect(cleartext.scram_sha_256 and !cleartext.scram_sha_256_plus);
    const over_tls = (try parse_fixture(fixtures.authentication_sasl_over_tls)).authentication.sasl;
    try testing.expect(over_tls.scram_sha_256 and over_tls.scram_sha_256_plus);
    const challenge = (try parse_fixture(fixtures.authentication_sasl_continue)).authentication.sasl_continue;
    try testing.expectStringStartsWith(challenge, "r=");
    try testing.expectStringEndsWith(challenge, ",i=4096");
    const final = (try parse_fixture(fixtures.authentication_sasl_final)).authentication.sasl_final;
    try testing.expectStringStartsWith(final, "v=");
    try testing.expectEqual(Authentication.ok, (try parse_fixture(fixtures.authentication_ok)).authentication);
}

test "PostgreSQL's messages of a session" {
    const setting = (try parse_fixture(fixtures.parameter_status)).parameter_status;
    try testing.expectEqualStrings("in_hot_standby", setting.name);
    try testing.expectEqualStrings("off", setting.value);
    const key = (try parse_fixture(fixtures.backend_key_data)).backend_key_data;
    try testing.expectEqual(@as(usize, 4), key.secret.len);
    const notification = (try parse_fixture(fixtures.notification_response)).notification_response;
    try testing.expectEqualStrings("changes", notification.channel);
    try testing.expectEqualStrings("item 1", notification.payload);
    try testing.expectEqual(session.TransactionStatus.idle, (try parse_fixture(fixtures.ready_for_query_idle)).ready_for_query);
    try testing.expectEqual(session.TransactionStatus.in_transaction, (try parse_fixture(fixtures.ready_for_query_in_transaction)).ready_for_query);
    try testing.expectEqual(session.TransactionStatus.failed, (try parse_fixture(fixtures.ready_for_query_failed)).ready_for_query);
}

test "PostgreSQL's messages of a statement" {
    const parameters = (try parse_fixture(fixtures.parameter_description)).parameter_description;
    try testing.expectEqual(@as(u16, 1), parameters.count());
    try testing.expectEqual(@as(u32, 20), parameters.type_id(0));
    const row_description = (try parse_fixture(fixtures.row_description)).row_description;
    var columns = row_description.columns();
    for ([_][]const u8{ "id", "name", "other" }, [_]u32{ 20, 25, 2950 }) |name, type_id| {
        const column = columns.take();
        try testing.expectEqualStrings(name, column.name);
        try testing.expectEqual(type_id, column.type_id);
    }
    const row = (try parse_fixture(fixtures.data_row)).data_row;
    var values = row.columns();
    try testing.expectEqualStrings("\x00\x00\x00\x00\x00\x00\x00\x01", values.take().?);
    try testing.expectEqualStrings("first", values.take().?);
    try testing.expectEqual(@as(?[]const u8, null), values.take());
    try testing.expectEqual(@as(u64, 2), (try parse_fixture(fixtures.command_complete_insert)).command_complete.rows);
    try testing.expectEqual(@as(u64, 1), (try parse_fixture(fixtures.command_complete_select)).command_complete.rows);
    try testing.expectEqualStrings("BEGIN", (try parse_fixture(fixtures.command_complete_begin)).command_complete.text);
}

test "PostgreSQL's errors and notices" {
    const violation = (try parse_fixture(fixtures.error_response_unique_violation)).error_response;
    try testing.expectEqual(@as(@TypeOf(violation.severity), .failure), violation.severity);
    try testing.expectEqual(core.SqlState.unique_violation, violation.state);
    try testing.expectEqualStrings("Key (id)=(1) already exists.", violation.detail.?);
    try testing.expectEqualStrings("public", violation.schema.?);
    try testing.expectEqualStrings("item", violation.table.?);
    try testing.expectEqualStrings("item_pkey", violation.constraint.?);
    const fatal = (try parse_fixture(fixtures.error_response_fatal)).error_response;
    try testing.expectEqual(@as(@TypeOf(fatal.severity), .fatal), fatal.severity);
    try testing.expectEqual(core.SqlState.admin_shutdown, fatal.state);
    const notice = (try parse_fixture(fixtures.notice_response)).notice_response;
    try testing.expectEqual(@as(@TypeOf(notice.severity), .warning), notice.severity);
    try testing.expectEqualStrings("a hint", notice.hint.?);
}

test "PostgreSQL's messages of a copy" {
    try testing.expectEqual(@as(u16, 2), (try parse_fixture(fixtures.copy_out_response)).copy_out_response.column_count);
    try testing.expectEqual(description.Format.binary, (try parse_fixture(fixtures.copy_in_response)).copy_in_response.format);
    try testing.expectEqual(@as(u16, 0), (try parse_fixture(fixtures.copy_both_response)).copy_both_response.column_count);
    try testing.expectEqualStrings("1\tfirst\n", (try parse_fixture(fixtures.copy_data)).copy_data);
}

test "a message with no fields has no body" {
    const names = [_][]const u8{
        fixtures.parse_complete,       fixtures.bind_complete, fixtures.close_complete,   fixtures.no_data,
        fixtures.empty_query_response, fixtures.copy_done,     fixtures.portal_suspended,
    };
    for (names) |bytes| {
        const message = try parse_fixture(bytes);
        try testing.expectEqual(bytes[0], @intFromEnum(message));
        const longer: frame_module.Frame = .{ .tag = message, .body = "x" };
        try testing.expectError(error.Malformed, Message.parse(&longer));
    }
}

test "the fixtures hold a message of each tag" {
    var seen = std.EnumSet(frame_module.Tag).initEmpty();
    inline for (@typeInfo(fixtures).@"struct".decls) |declaration| {
        seen.insert(try parse_fixture(@field(fixtures, declaration.name)));
    }
    try testing.expectEqual(std.EnumSet(frame_module.Tag).initFull(), seen);
}
