//! Finds the messages of a server in a stream of bytes. A message is a tag, a length and a body
//! (protocol.sgml, "Messaging Overview").
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const constants = @import("constants.zig");
const limits = @import("limits.zig");

pub const Error = core.Reader.Error;

/// The first byte of each message that a server can send to this library. "FunctionCallResponse" and
/// the GSSAPI messages answer requests that it never sends, so they are not here.
pub const Tag = enum(u8) {
    authentication = 'R',
    backend_key_data = 'K',
    bind_complete = '2',
    close_complete = '3',
    command_complete = 'C',
    copy_both_response = 'W',
    copy_data = 'd',
    copy_done = 'c',
    copy_in_response = 'G',
    copy_out_response = 'H',
    data_row = 'D',
    empty_query_response = 'I',
    error_response = 'E',
    negotiate_protocol_version = 'v',
    no_data = 'n',
    notice_response = 'N',
    notification_response = 'A',
    parameter_description = 't',
    parameter_status = 'S',
    parse_complete = '1',
    portal_suspended = 's',
    ready_for_query = 'Z',
    row_description = 'T',
};

/// What each byte says as a tag. A search through the names costs more than the rest of a small message.
const tags: [std.math.maxInt(u8) + 1]?Tag = blk: {
    var known: [std.math.maxInt(u8) + 1]?Tag = @splat(null);
    for (std.enums.values(Tag)) |tag| known[@intFromEnum(tag)] = tag;
    break :blk known;
};

/// One whole message. `body` is in the input.
pub const Frame = struct {
    tag: Tag,
    body: []const u8,

    /// The bytes of the message in the input, with its tag and its length.
    pub fn bytes(self: *const Frame) usize {
        return constants.header_bytes + self.body.len;
    }
};

/// A message whose body is longer than the caller keeps whole.
pub const TooLong = struct {
    tag: Tag,
    body_bytes: usize,
};

pub const Next = union(enum) {
    /// The input ends before the message does.
    incomplete,
    frame: Frame,
    /// The caller decides: it drops a row, and it closes the connection for any other message
    /// (docs/design.md §6 rules 3 and 5).
    too_long: TooLong,
};

/// The message at the start of `input`. A shorter part of the same input gives the same answer or
/// `incomplete`, so the place where a read ends changes nothing.
pub fn next(input: []const u8, body_bytes_max: usize) Error!Next {
    assert(body_bytes_max <= limits.message_length_max);
    if (input.len < constants.tag_bytes) return .incomplete;
    const tag = tags[input[0]] orelse return error.Malformed;
    if (input.len < constants.header_bytes) return .incomplete;
    const length = std.mem.readInt(i32, input[constants.tag_bytes..constants.header_bytes], .big);
    if (length < constants.length_bytes) return error.Malformed;
    const body_bytes = @as(usize, @intCast(length)) - constants.length_bytes;
    if (body_bytes > body_bytes_max) return .{ .too_long = .{ .tag = tag, .body_bytes = body_bytes } };
    const after = input[constants.header_bytes..];
    if (after.len < body_bytes) return .incomplete;
    const frame: Frame = .{ .tag = tag, .body = after[0..body_bytes] };
    assert(frame.bytes() <= input.len);
    return .{ .frame = frame };
}

/// The bytes of the message at the start of `input`, when it has arrived whole. It does not look at the tag, and it says less
/// than `next`: null for a message that is not whole, too long or malformed.
pub fn whole_len(input: []const u8, body_bytes_max: usize) ?usize {
    if (input.len < constants.header_bytes) return null;
    const length = std.mem.readInt(i32, input[constants.tag_bytes..constants.header_bytes], .big);
    if (length < constants.length_bytes) return null;
    const body_bytes = @as(usize, @intCast(length)) - constants.length_bytes;
    if (body_bytes > body_bytes_max or body_bytes > input.len - constants.header_bytes) return null;
    return constants.header_bytes + body_bytes;
}

// Tests.

const testing = std.testing;

test "a message that is whole has its length, and each other start of a stream has none" {
    const message = "Z\x00\x00\x00\x05I";
    for (0..message.len) |cut| try testing.expectEqual(null, whole_len(message[0..cut], 1));
    try testing.expectEqual(message.len, whole_len(message ++ "Z", 1));
    try testing.expectEqual(null, whole_len(message, 0));
    try testing.expectEqual(constants.header_bytes, whole_len("2\x00\x00\x00\x04", 0));
    for ([_][]const u8{ "Z\x00\x00\x00\x03I", "Z\x80\x00\x00\x05I", "Z\xff\xff\xff\xffI" }) |wrong| {
        try testing.expectEqual(null, whole_len(wrong, limits.message_length_max));
    }
}
const fixtures = @import("fixtures.zig");
const kept_bytes: usize = 1024;

test "a frame is found when its last byte arrives, and not before" {
    const message = fixtures.command_complete_insert;
    const input = message ++ fixtures.ready_for_query_idle;
    for (0..message.len) |cut| {
        try testing.expectEqual(Next.incomplete, try next(input[0..cut], kept_bytes));
    }
    for (message.len..input.len + 1) |cut| {
        const found = try next(input[0..cut], kept_bytes);
        try testing.expectEqual(Tag.command_complete, found.frame.tag);
        try testing.expectEqualStrings("INSERT 0 2\x00", found.frame.body);
        try testing.expectEqual(message.len, found.frame.bytes());
    }
}

test "a body over the limit is reported as soon as its length is known" {
    const input = "D\x00\x00\x00\x0f";
    const at_limit = try next(input, 11);
    try testing.expectEqual(Next.incomplete, at_limit);
    const over = try next(input, 10);
    try testing.expectEqual(Tag.data_row, over.too_long.tag);
    try testing.expectEqual(@as(usize, 11), over.too_long.body_bytes);
}

test "an unknown tag and a length that is too short break the protocol" {
    for ([_][]const u8{ "?", "\x00", "V\x00\x00\x00\x04", "Z\x00\x00\x00\x03", "Z\x00\x00\x00\x00", "Z\xff\xff\xff\xff\xff" }) |input| {
        try testing.expectError(error.Malformed, next(input, kept_bytes));
    }
}

test "the longest length that the protocol can count is no overflow" {
    const found = try next("D\x7f\xff\xff\xff", 0);
    try testing.expectEqual(limits.message_length_max - constants.length_bytes, found.too_long.body_bytes);
}
