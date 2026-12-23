//! A name server on the loopback. It knows one name, and it answers with the addresses that a test gives it.
const std = @import("std");
const assert = std.debug.assert;
const rotor = @import("rotor");
const constants = @import("constants.zig");
const limits = @import("limits.zig");

pub const Options = struct {
    name: []const u8,
    ipv4: ?[rotor.Address.ipv4_bytes]u8 = null,
    ipv6: ?[rotor.Address.ipv6_bytes]u8 = null,
    /// Whether it answers nothing, as a server that is not there.
    is_silent: bool = false,
};

const Reply = struct { bytes: [limits.message_bytes_max]u8 = undefined, to: rotor.datagram.Outbound = undefined, is_sending: bool = false };

pub const NameServer = struct {
    loop: *rotor.Loop,
    options: Options,
    descriptor: rotor.Descriptor,
    port: u16,
    group: rotor.BufferGroup,
    replies: [limits.questions_max]Reply,
    questions: usize,
    is_stopping: bool,
    in_flight: usize,
    /// The buffers of the loop. The part that rotor gets starts where its alignment asks.
    memory: [group_bytes + rotor.buffers.group_alignment]u8,

    const group_bytes = rotor.buffers.group_bytes(limits.questions_max, limits.buffer_bytes_max);
    const receive_user_data: u64 = @as(u64, constants.name_server_tag) << constants.tag_shift | limits.questions_max;
    const close_user_data: u64 = receive_user_data + 1;

    /// Listens on a port that the kernel chooses. The name server does not move after this.
    pub fn init(self: *NameServer, loop: *rotor.Loop, options: Options) !void {
        const address: rotor.Address = .ipv4(constants.loopback_ipv4, 0);
        self.loop = loop;
        self.options = options;
        self.replies = @splat(.{});
        self.questions = 0;
        self.is_stopping = false;
        self.in_flight = 0;
        self.descriptor = try rotor.sync.open_datagram(.ipv4, &address, .{ .coalesce = false });
        errdefer rotor.sync.close_now(self.descriptor);
        self.port = (try rotor.sync.local_address(self.descriptor)).port;
        self.group = try loop.reserve_buffer_group();
        const start = std.mem.alignForward(usize, @intFromPtr(&self.memory), rotor.buffers.group_alignment) - @intFromPtr(&self.memory);
        try loop.provide_datagram_buffers(self.group, @alignCast(self.memory[start..][0..group_bytes]), limits.questions_max, limits.buffer_bytes_max, .{});
        try self.submit(.receive_from(receive_user_data, self.descriptor, self.group));
    }

    pub fn stop(self: *NameServer) !void {
        self.is_stopping = true;
        try self.submit(.close(close_user_data, self.descriptor));
    }

    pub fn has_stopped(self: *const NameServer) bool {
        return self.is_stopping and self.in_flight == 0;
    }

    fn submit(self: *NameServer, operation: rotor.Operation) !void {
        if (self.loop.submit(&.{operation}, &.{}) != 1) return error.LoopFull;
        self.in_flight += 1;
    }

    /// Takes one event of the loop. False when it is not of this server.
    pub fn apply(self: *NameServer, event: rotor.Event) !bool {
        if (event.user_data >> constants.tag_shift != constants.name_server_tag) return false;
        if (event.is_final()) self.in_flight -= 1;
        if (event.user_data == receive_user_data) {
            if (event.flags.buffer) try self.receive(event);
            if (event.is_final() and !self.is_stopping) try self.submit(.receive_from(receive_user_data, self.descriptor, self.group));
        } else if (event.user_data != close_user_data) {
            self.replies[@as(u32, @truncate(event.user_data))].is_sending = false;
        }
        return true;
    }

    fn receive(self: *NameServer, event: rotor.Event) !void {
        defer self.loop.give_back_buffer(self.group, event.flags.buffer_id);
        const delivery = self.loop.datagram(self.group, event);
        self.questions += 1;
        if (self.options.is_silent or self.is_stopping) return;
        const index = for (&self.replies, 0..) |*reply, index| {
            if (!reply.is_sending) break index;
        } else return error.TooManyQuestions;
        const reply = &self.replies[index];
        const bytes = answer(&self.options, delivery.bytes, &reply.bytes) orelse return error.BadQuestion;
        reply.to = .reply_to(&delivery.from);
        reply.is_sending = true;
        const user_data = @as(u64, constants.name_server_tag) << constants.tag_shift | index;
        try self.submit(.send_to(user_data, self.descriptor, bytes, &reply.to));
    }
};

/// Writes the answer to a question into `buffer`, or returns null for a message that is no question.
fn answer(options: *const Options, question: []const u8, buffer: *[limits.message_bytes_max]u8) ?[]const u8 {
    var text: [limits.name_bytes_max]u8 = undefined;
    const name = read_name(question, &text) orelse return null;
    const end = constants.header_bytes + name.bytes + constants.question_end_bytes;
    if (question.len < end) return null;
    var writer: std.Io.Writer = .fixed(buffer);
    write_answer(options, question[0..end], name.text, &writer) catch return null;
    return writer.buffered();
}

/// The name of the question as text, and its bytes in the message (RFC 1035 §4.1.2).
fn read_name(message: []const u8, text: *[limits.name_bytes_max]u8) ?struct { text: []const u8, bytes: usize } {
    var at = constants.header_bytes;
    var len: usize = 0;
    for (0..limits.name_bytes_max) |_| {
        if (at >= message.len) return null;
        const label_len: usize = message[at];
        at += 1;
        if (label_len == 0) return .{ .text = text[0..len -| 1], .bytes = at - constants.header_bytes };
        if (at + label_len > message.len or len + label_len >= text.len) return null;
        @memcpy(text[len..][0..label_len], message[at..][0..label_len]);
        text[len + label_len] = '.';
        len += label_len + 1;
        at += label_len;
    }
    return null;
}

fn write_answer(options: *const Options, question: []const u8, name: []const u8, writer: *std.Io.Writer) !void {
    const is_known = std.ascii.eqlIgnoreCase(name, options.name);
    const type_id = std.mem.readInt(u16, question[question.len - constants.question_end_bytes ..][0..@sizeOf(u16)], .big);
    const address: ?[]const u8 = switch (type_id) {
        constants.type_a => if (options.ipv4) |*bytes| bytes else null,
        constants.type_aaaa => if (options.ipv6) |*bytes| bytes else null,
        else => null,
    };
    const asked = std.mem.readInt(u16, question[constants.flags_at..][0..@sizeOf(u16)], .big);
    const has_answer = is_known and address != null;
    // The header: the number and the question of the client, and no more than one answer.
    try writer.writeAll(question[0..constants.flags_at]);
    const code: u16 = if (is_known) 0 else constants.no_such_name;
    try writer.writeInt(u16, constants.response_flags | (asked & constants.recursion_flag) | code, .big);
    try writer.writeAll(question[constants.flags_at + @sizeOf(u16) .. constants.answer_count_at]);
    try writer.writeInt(u16, @intFromBool(has_answer), .big);
    try writer.splatByteAll(0, constants.header_bytes - constants.authority_count_at);
    try writer.writeAll(question[constants.header_bytes..]);
    if (!has_answer) return;
    try writer.writeInt(u16, constants.question_name_pointer, .big);
    try writer.writeInt(u16, type_id, .big);
    try writer.writeInt(u16, constants.class_internet, .big);
    try writer.writeInt(u32, constants.ttl_seconds, .big);
    try writer.writeInt(u16, @intCast(address.?.len), .big);
    try writer.writeAll(address.?);
}

const testing = std.testing;

test "the name server answers the one name that it knows, and says that there is no other" {
    const options: Options = .{ .name = "db.test", .ipv4 = .{ 127, 0, 0, 1 } };
    var buffer: [limits.message_bytes_max]u8 = undefined;
    const question = "\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x02DB\x04test\x00\x00\x01\x00\x01";
    const expected = "\x12\x34\x85\x00\x00\x01\x00\x01\x00\x00\x00\x00\x02DB\x04test\x00\x00\x01\x00\x01\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x01\x00\x04\x7f\x00\x00\x01";
    try testing.expectEqualStrings(expected, answer(&options, question, &buffer).?);
    // It has no IPv6 address.
    const other = "\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x02db\x04test\x00\x00\x1c\x00\x01";
    try testing.expectEqualStrings("\x12\x34\x85\x00\x00\x01" ++ "\x00" ** 6 ++ other[12..], answer(&options, other, &buffer).?);
    const unknown = "\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x02no\x04test\x00\x00\x01\x00\x01";
    try testing.expectEqualStrings("\x12\x34\x85\x03\x00\x01" ++ "\x00" ** 6 ++ unknown[12..], answer(&options, unknown, &buffer).?);
    for (0..question.len) |len| try testing.expectEqual(null, answer(&options, question[0..len], &buffer));
}
