//! Compares the simulated server with a real one. Each recorded conversation holds what a client sent
//! and what PostgreSQL answered. The simulated server must send the same messages in the same order,
//! and commit the same change. The texts of the errors may differ, and so may the places in a table.
const std = @import("std");
const testing = std.testing;
const core = @import("core");
const wire = @import("wire");
const constants = @import("constants.zig");
const Conversation = @import("conversation.zig").Conversation;
const limits = @import("limits.zig");
const recorded_copies = @import("recorded_copies.zig");
const recorded_listens = @import("recorded_listens.zig");
const recorded_requests = @import("recorded_requests.zig");
const recorded_savepoints = @import("recorded_savepoints.zig");
const recorded_waits = @import("recorded_waits.zig");
const script_module = @import("script.zig");
const Server = @import("server.zig").Server;
const Stream = @import("stream.zig").Stream;
const Answer = script_module.Answer;

const conversations = recorded_requests.conversations ++ recorded_savepoints.conversations ++ recorded_copies.conversations ++ recorded_listens.conversations ++ recorded_waits.conversations;
const minute_ns: u64 = 60_000_000_000;
const int4_id: u32 = 23;
const int8_id: u32 = 20;
const text_id: u32 = 25;
const void_id: u32 = 2278;
const bool_id: u32 = 16;
const first_id = "\x00\x00\x00\x00\x00\x00\x00\x01";
const second_id = "\x00\x00\x00\x00\x00\x00\x00\x02";
const insert = "INSERT INTO item VALUES (3, 'three')";

fn unique_violation(stage: script_module.Stage, constraint: []const u8) script_module.Failure {
    return .{ .stage = stage, .report = .{ .code = "23505", .message = "duplicate key", .constraint = constraint } };
}

const item_columns = [_]script_module.Column{ .{ .name = "id", .type_id = int8_id }, .{ .name = "name", .type_id = text_id } };

/// What the tables of `record_conversations.py` make the server answer.
const answers = [_]Answer{
    .{ .sql = insert, .tag = "INSERT 0 1", .writes = true },
    .{ .sql = "INSERT INTO item VALUES (1, 'again')", .failure = unique_violation(.execute, "item_pkey") },
    .{ .sql = "INSERT INTO later VALUES (1)", .tag = "INSERT 0 1", .failure = unique_violation(.commit, "later_once") },
    .{ .sql = "INSERT INTO later VALUES (2)", .tag = "INSERT 0 1" },
    .{ .sql = "INSERT INTO later VALUES (3)", .tag = "INSERT 0 1" },
    .{
        .sql = "SELECT id, name FROM item WHERE id >= $1 ORDER BY id",
        .parameter_type_ids = &.{int8_id},
        .parameters = "\x00\x00\x00\x08" ++ first_id,
        .columns = &item_columns,
        .rows = &.{ &.{ first_id, "one" }, &.{ second_id, null } },
        .tag = "SELECT 2",
    },
    .{ .sql = "SELECT nothing", .failure = .{ .stage = .parse, .report = .{ .code = "42703", .message = "no such column" } } },
    .{
        .sql = "SELECT 1 / (3 - g) AS part FROM generate_series(1, 5) g",
        .columns = &.{.{ .name = "part", .type_id = int4_id }},
        .rows = &.{ &.{"\x00\x00\x00\x00"}, &.{"\x00\x00\x00\x01"} },
        .failure = .{ .stage = .after_rows, .report = .{ .code = "22012", .message = "division by zero" } },
    },
    .{
        .sql = "DO $$ BEGIN RAISE WARNING 'careful' USING DETAIL = 'a detail'; END $$",
        .warning = .{ .severity = .warning, .code = "01000", .message = "careful", .detail = "a detail" },
        .tag = "DO",
    },
    .{ .sql = "SELECT 1::int8 AS one", .columns = &.{.{ .name = "one", .type_id = int8_id }}, .rows = &.{&.{"1"}}, .tag = "SELECT 1" },
    .{
        .sql = "COPY item FROM STDIN",
        .columns = &item_columns,
        .copy = .from_client,
        .data_failures = &.{
            .{ .text = "one\t", .is_at_once = true, .report = .{ .code = "22P02", .message = "invalid input syntax" } },
            .{ .text = "1\tagain\n", .is_at_once = false, .report = .{ .code = "23505", .message = "duplicate key", .constraint = "item_pkey" } },
        },
        .writes = true,
    },
    .{ .sql = "SELECT \"id\", \"name\" FROM item", .columns = &item_columns },
    .{ .sql = "COPY item (\"id\", \"name\") FROM STDIN (FORMAT binary)", .columns = &item_columns, .copy = .from_client, .writes = true },
    .{ .sql = "COPY nothing FROM STDIN", .failure = .{ .stage = .execute, .report = .{ .code = "42P01", .message = "no such table" } } },
    .{
        .sql = "COPY refusing FROM STDIN",
        .columns = item_columns[0..1],
        .copy = .from_client,
        .failure = .{ .stage = .before_data, .report = .{ .code = "P0001", .message = "refused" } },
    },
    .{ .sql = "COPY item TO STDOUT", .columns = &item_columns, .copy = .to_client, .rows = &.{ &.{"1\tone\n"}, &.{"2\t\\N\n"} }, .tag = "COPY 2" },
    .{
        .sql = "SELECT pg_terminate_backend(pg_backend_pid())",
        .columns = &.{.{ .name = "pg_terminate_backend", .type_id = bool_id }},
        .rows = &.{&.{"\x01"}},
        .failure = .{ .stage = .after_rows, .report = .{ .severity = .fatal, .code = "57P01", .message = "terminating connection" } },
    },
    .{ .sql = "NOTIFY changes, 'item 1'", .tag = "NOTIFY", .notifies = .{ .channel = "changes", .payload = "item 1" } },
    .{ .sql = "SELECT pg_sleep(60)", .columns = &.{.{ .name = "pg_sleep", .type_id = void_id }}, .delay_ns = minute_ns },
};

/// The same, where each change waits for a standby that does not answer.
const standby_answers = blk: {
    var changed = answers;
    for (&changed) |*answer| {
        if (answer.writes) answer.standby_ns = minute_ns;
    }
    break :blk changed;
};

/// How a test gives the bytes of the client to the server.
const Pieces = union(enum) { as_recorded, one_byte, all_at_once, random: u64 };

const seeds: u64 = 64;

const Replay = struct {
    database: script_module.Database = .{},
    server: Server = undefined,
    now_ns: u64 = 0,
    wait: Conversation.Wait,
    output: [limits.stream_bytes_max]u8 = undefined,

    fn start(self: *Replay, conversation: *const Conversation) !void {
        self.* = .{ .wait = conversation.wait };
        const script: []const Answer = if (self.wait == .standby_canceled) &standby_answers else &answers;
        self.server.init(script, &self.database, .{});
        var buffer: [limits.report_text_bytes_max]u8 = undefined;
        var writer: core.Writer = .init(&buffer);
        try writer.int(i32, 0);
        try writer.int(u32, constants.protocol_3_0);
        const settings: []const []const u8 = if (self.wait == .timeout) &.{ "user", "u", "statement_timeout", "100" } else &.{ "user", "u" };
        for (settings) |text| try writer.string(text);
        try writer.int(u8, 0);
        writer.overwrite_int(i32, 0, @intCast(writer.index));
        self.server.receive(writer.written(), self.now_ns);
        _ = self.server.take_output(&self.output);
    }

    fn give(self: *Replay, bytes: []const u8) void {
        self.server.receive(bytes, self.now_ns);
        // Each end of a wait can let the next message start one.
        for (0..limits.stream_bytes_max) |_| {
            const until_ns = self.server.deadline() orelse return;
            if (self.wait != .timeout) return;
            self.now_ns = until_ns;
            self.server.turn(self.now_ns);
        }
    }

    fn give_part(self: *Replay, part: []const u8, pieces: Pieces) void {
        switch (pieces) {
            .as_recorded => self.give(part),
            .one_byte => for (part) |*byte| self.give(byte[0..1]),
            .all_at_once => self.server.receive(part, self.now_ns),
            .random => |seed| {
                var stream: Stream = .{ .seed = seed };
                while (stream.delivered < part.len) self.give(stream.next(part[stream.delivered..]));
            },
        }
    }

    /// Whether a statement or a COPY put the row of `insert` into the table. No other row of a COPY commits alone.
    fn has_row(self: *const Replay) bool {
        for (&answers, 0..) |*answer, index| {
            if (answer.writes and self.database.committed[index] > 0) return true;
        }
        return false;
    }

    /// What another session does behind the first part.
    fn act(self: *Replay) void {
        switch (self.wait) {
            .copy_canceled => self.server.cancel(self.now_ns),
            .notified => {
                self.database.notify("changes", "item 1", self.server.options.process_id);
                self.server.turn(self.now_ns);
            },
            .none, .timeout, .canceled, .standby_canceled => {},
        }
    }

    fn give_all(self: *Replay, conversation: *const Conversation, pieces: Pieces) void {
        for (conversation.client, 0..) |part, index| {
            self.give_part(part, pieces);
            if (index == 0) self.act();
        }
        self.give("");
        if (self.server.deadline() != null) self.server.cancel(self.now_ns);
    }
};

/// Compares two messages field by field, and leaves out what only a real server can say.
fn expect_same_message(expected: *const wire.Frame, actual: *const wire.Frame) !void {
    try testing.expectEqual(expected.tag, actual.tag);
    switch (try wire.Message.parse(expected)) {
        .error_response => |report| try expect_same_report(&report, &(try wire.Message.parse(actual)).error_response),
        .notice_response => |report| try expect_same_report(&report, &(try wire.Message.parse(actual)).notice_response),
        .row_description => |description| try expect_same_columns(&description, &(try wire.Message.parse(actual)).row_description),
        else => try testing.expectEqualSlices(u8, expected.body, actual.body),
    }
}

fn expect_same_report(expected: anytype, actual: @TypeOf(expected)) !void {
    try testing.expectEqual(expected.severity, actual.severity);
    try testing.expectEqual(expected.state, actual.state);
    try testing.expectEqualDeep(expected.constraint, actual.constraint);
}

fn expect_same_columns(expected: anytype, actual: @TypeOf(expected)) !void {
    var expected_columns = expected.columns();
    var actual_columns = actual.columns();
    try testing.expectEqual(expected_columns.left, actual_columns.left);
    while (expected_columns.left > 0) {
        const column = expected_columns.take();
        const other = actual_columns.take();
        try testing.expectEqualStrings(column.name, other.name);
        try testing.expectEqual(column.type_id, other.type_id);
        try testing.expectEqual(column.format, other.format);
    }
}

fn expect_same_messages(expected: []const u8, actual: []const u8) !void {
    var expected_rest = expected;
    var actual_rest = actual;
    while (expected_rest.len > 0) {
        const frame = (try wire.frame.next(expected_rest, limits.stream_bytes_max)).frame;
        const other = switch (try wire.frame.next(actual_rest, limits.stream_bytes_max)) {
            .frame => |other| other,
            else => return error.MissingMessage,
        };
        try expect_same_message(&frame, &other);
        expected_rest = expected_rest[frame.bytes()..];
        actual_rest = actual_rest[other.bytes()..];
    }
    try testing.expectEqual(0, actual_rest.len);
}

fn expect_same_conversation(conversation: *const Conversation) !void {
    var replay: Replay = undefined;
    try replay.start(conversation);
    replay.give_all(conversation, .as_recorded);
    try testing.expectEqual(null, replay.server.violation);
    const output = replay.server.output[0..replay.server.output_len];
    try expect_same_messages(conversation.server, output);
    try testing.expectEqual(conversation.has_row, replay.has_row());
    // What the client can get is all that the server wrote, unless a message is missing that makes it send.
    try testing.expectEqual(replay.server.output_len, replay.server.flushed_len);
}

test "the simulated server answers as PostgreSQL does" {
    for (&conversations) |*conversation| {
        errdefer std.debug.print("the conversation is: {s}\n", .{conversation.name});
        try expect_same_conversation(conversation);
    }
}

/// Replays a conversation in pieces, and expects the bytes and the changes of `first`.
fn expect_same_replay(conversation: *const Conversation, pieces: Pieces, first: *const Replay) !void {
    var second: Replay = undefined;
    try second.start(conversation);
    second.give_all(conversation, pieces);
    const expected = first.server.output[0..first.server.output_len];
    try testing.expectEqualSlices(u8, expected, second.server.output[0..second.server.output_len]);
    try testing.expectEqual(first.database.committed, second.database.committed);
}

test "the answers do not depend on how the client's bytes are split" {
    var first: Replay = undefined;
    for (&conversations) |*conversation| {
        errdefer std.debug.print("the conversation is: {s}\n", .{conversation.name});
        try first.start(conversation);
        first.give_all(conversation, .as_recorded);
        try expect_same_replay(conversation, .one_byte, &first);
        try expect_same_replay(conversation, .all_at_once, &first);
        for (0..seeds) |seed| try expect_same_replay(conversation, .{ .random = seed }, &first);
    }
}
