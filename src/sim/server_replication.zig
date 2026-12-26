//! How a session of the simulated server sends the changes of its log to a client. The rules are from PostgreSQL's source,
//! src/backend/replication/walsender.c, and from pgoutput.c in src/backend/replication/pgoutput.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const change_message = @import("change_message.zig");
const client_message = @import("client_message.zig");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const run = @import("server_run.zig");
const script_module = @import("script.zig");
const server_message = @import("server_message.zig");
const Log = @import("replication_log.zig").Log;
const LogChange = @import("replication_log.zig").LogChange;
const LogTable = @import("replication_log.zig").LogTable;
const Slot = @import("replication_log.zig").Slot;
const Name = @import("server_statements.zig").Name;
const Report = script_module.Report;
const Server = @import("server.zig").Server;

/// What a session for a replication has sent and received.
pub const Stream = struct {
    /// Whether the client asked for such a session.
    is_on: bool = false,
    /// The next transaction, and its next message: the start, a change, or the commit.
    transaction: usize = 0,
    step: usize = 0,
    /// Each change before this place is sent.
    sent: u64 = 0,
    /// The last place that the server said when it had nothing to send.
    reported: u64 = 0,
    /// Whether the client must answer. PostgreSQL ends the session when it does not.
    is_reply_due: bool = false,
    described: [limits.tables_max]u32 = undefined,
    described_count: usize = 0,
    /// Whether the client asked for texts, and not for the binary form.
    is_text: bool = false,
    /// The slot that the client asked for, while the server waits for the transactions before it.
    new_slot: ?Name = null,
    /// What the client said last.
    statuses: usize = 0,

    fn has_described(self: *const Stream, id: u32) bool {
        return std.mem.indexOfScalar(u32, self.described[0..self.described_count], id) != null;
    }
};

/// The startup message asks for a session of this kind. Returns whether the user may have one.
pub fn open(server: *Server, value: []const u8) bool {
    if (!std.mem.eql(u8, value, "database")) {
        server.fault("the session is not for the changes of a database");
        return false;
    }
    server.stream.is_on = true;
    if (server.database.log.may_replicate) return true;
    run.fail(server, &.{ .severity = .fatal, .code = "42501", .message = "permission denied to start WAL sender" });
    return false;
}

/// Runs a "Query", which is a command or the SQL of trompa's check.
pub fn query(server: *Server, sql: []const u8) void {
    server.work.request = .query;
    const log = &server.database.log;
    if (std.mem.eql(u8, sql, "IDENTIFY_SYSTEM")) return identify(server, log);
    if (std.mem.startsWith(u8, sql, "SELECT s.slot_name, ")) return check(server, log, sql);
    if (std.mem.startsWith(u8, sql, history_start)) return send_history(server, log, sql[history_start.len..]);
    if (std.mem.startsWith(u8, sql, start_start)) return start(server, log, sql);
    if (std.mem.startsWith(u8, sql, make_start)) return ask_slot(server, log, sql[make_start.len..]);
    server.fault("the server knows no such command");
}

const history_start = "TIMELINE_HISTORY ";
const start_start = "START_REPLICATION SLOT \"";

const make_start = "CREATE_REPLICATION_SLOT \"";

const Digits = [limits.answer_digits_max]u8;

fn identify(server: *Server, log: *const Log) void {
    var system: Digits = undefined;
    var timeline: Digits = undefined;
    var place: Digits = undefined;
    answer(server, &.{ print(&system, "{d}", .{log.system}), print(&timeline, "{d}", .{log.timeline}), print(&place, "0/{X}", .{log.end}), "shop" }, "IDENTIFY_SYSTEM");
}

fn check(server: *Server, log: *const Log, sql: []const u8) void {
    var place: Digits = undefined;
    var limit: Digits = undefined;
    var values: [limits.answer_values_max]?[]const u8 = @splat(null);
    if (named_slot(log, literal_after(sql, "s.slot_name = "))) |slot| {
        const state = if (slot.is_lost) "lost" else "reserved";
        values[0..slot_values].* = .{ slot.name, print(&place, "0/{X}", .{slot.confirmed}), state };
    }
    const has_publication = if (log.publication) |name| std.mem.eql(u8, name, literal_after(sql, "pubname = ")) else false;
    values[slot_values..].* = .{ print(&limit, "{d}", .{log.limit_megabytes}), "0", if (has_publication) "t" else "f" };
    answer(server, &values, "SELECT 1");
}

/// The first values of the answer, which are NULL when there is no such slot.
const slot_values: usize = 3;

fn named_slot(log: *const Log, name: []const u8) ?*const Slot {
    const slot = if (log.slot) |*slot| slot else return null;
    return if (std.mem.eql(u8, slot.name, name)) slot else null;
}

/// The text of a constant such as `E'items'`. A test uses names with no quote.
fn literal_after(sql: []const u8, marker: []const u8) []const u8 {
    const at = std.mem.indexOf(u8, sql, marker) orelse return "";
    var parts = std.mem.splitScalar(u8, sql[at + marker.len ..], '\'');
    _ = parts.next();
    return parts.next() orelse "";
}

fn send_history(server: *Server, log: *const Log, number: []const u8) void {
    const timeline = std.fmt.parseInt(u32, number, constants.decimal) catch return server.fault("a timeline is no number");
    // The first timeline has no history.
    if (timeline != log.timeline or timeline == 1) return run.fail(server, &.{ .code = "58P01", .message = "could not open the history of the timeline" });
    answer(server, &.{ "00000002.history", log.history[0..log.history_len] }, "TIMELINE_HISTORY");
}

fn answer(server: *Server, values: []const ?[]const u8, tag: []const u8) void {
    const text = [_]script_module.Column{.{ .name = "text", .type_id = text_type_id }} ** limits.answer_values_max;
    server.send(server_message.row_description, .{text[0..values.len]});
    server.send(server_message.data_row, .{values});
    server.send(server_message.command_complete, .{tag});
    server.send_ready();
}

const text_type_id: u32 = 25;

/// `CreateReplicationSlot` in walsender.c.
fn ask_slot(server: *Server, log: *const Log, rest: []const u8) void {
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return server.fault("a new slot has no name");
    if (!std.mem.eql(u8, rest[end..], "\" LOGICAL pgoutput (SNAPSHOT 'export')")) return server.fault("an option of a new slot is wrong");
    if (log.slot != null) return run.fail(server, &.{ .code = "42710", .message = "replication slot already exists" });
    server.stream.new_slot = .init(rest[0..end]);
}

fn make_slot(server: *Server) void {
    const new = server.stream.new_slot.?;
    const log = &server.database.log;
    server.stream.new_slot = null;
    log.make_slot(new.bytes[0..new.len]);
    // `ReplicationSlotPersist` in slot.c: the slot stays when its file cannot be written.
    if (log.slot_file_error) |code| {
        run.fail(server, &.{ .code = code, .message = "could not write the file of the slot" });
        return server.flush();
    }
    var place: Digits = undefined;
    answer(server, &.{ log.slot.?.name, print(&place, "0/{X}", .{log.end}), snapshot_name, "pgoutput" }, "CREATE_REPLICATION_SLOT");
    server.flush();
}

/// The one of each new slot.
pub const snapshot_name = "00000003-0000001B-1";

fn print(buffer: []u8, comptime format: []const u8, arguments: anytype) []const u8 {
    return std.fmt.bufPrint(buffer, format, arguments) catch unreachable;
}

/// Checks each part of the command, because a real server refuses another option, and passes over a name in capitals.
fn start(server: *Server, log: *Log, sql: []const u8) void {
    const rest = sql[start_start.len..];
    const name = rest[0 .. std.mem.indexOfScalar(u8, rest, '"') orelse return server.fault("a slot has no name")];
    const place_start = "\" LOGICAL ";
    if (!std.mem.startsWith(u8, rest[name.len..], place_start)) return server.fault("a slot is not for changes");
    const place_text = rest[name.len + place_start.len ..];
    const place = core.Position.parse(place_text[0 .. std.mem.indexOfScalar(u8, place_text, ' ') orelse return server.fault("a slot has no place")]) orelse return server.fault("a place is malformed");
    const is_text = std.mem.indexOf(u8, sql, " (proto_version '1', binary 'false', publication_names '\"") != null;
    if (!is_text and std.mem.indexOf(u8, sql, " (proto_version '1', binary 'true', publication_names '\"") == null) return server.fault("an option is wrong");
    const slot = if (log.slot) |*slot| if (std.mem.eql(u8, slot.name, name)) slot else null else null;
    if (slot == null) return run.fail(server, &.{ .code = "42704", .message = "replication slot does not exist" });
    if (slot.?.owner != null) return run.fail(server, &.{ .code = "55006", .message = "replication slot is active" });
    if (slot.?.is_lost) return run.fail(server, &.{ .code = "55000", .message = "can no longer access replication slot" });
    slot.?.owner = server.options.process_id;
    const from = @max(@intFromEnum(place), slot.?.confirmed);
    server.stream = .{ .is_on = true, .transaction = log.first_after(from), .sent = from, .reported = from, .is_text = is_text };
    server.send(server_message.copy_response, .{ 'W', 0, false });
    server.phase = .streaming;
    server.flush();
}

/// Takes a message of the client while the changes go out.
pub fn handle(server: *Server, request: *const client_message.Request) void {
    switch (request.*) {
        .copy_data => |data| take_status(server, data) catch server.fault("a status is malformed"),
        .terminate => {
            server.has_terminate = true;
            server.end_session();
        },
        else => server.fault("a client sends no such message to a replication"),
    }
}

fn take_status(server: *Server, data: []const u8) core.Reader.Error!void {
    var reader: core.Reader = .init(data);
    if (try reader.int(u8) != 'r') return error.Malformed;
    const written = try reader.int(u64);
    const flushed = try reader.int(u64);
    if (try reader.int(u64) != flushed or written != flushed) return error.Malformed;
    const clock_us = try reader.int(i64);
    const wants_reply = try reader.int(u8);
    try reader.finish();
    if (wants_reply > 1) return error.Malformed;
    const stream = &server.stream;
    if (flushed > stream.sent) return server.fault("the client says that it has what the server did not send");
    const slot = &server.database.log.slot.?;
    slot.confirmed = @max(slot.confirmed, flushed);
    slot.status_at_us = clock_us;
    stream.statuses += 1;
    stream.is_reply_due = false;
    if (wants_reply == 1) say_place(server, false);
}

fn say_place(server: *Server, wants_reply: bool) void {
    server.stream.reported = server.stream.sent;
    server.stream.is_reply_due = wants_reply;
    server.send(change_message.keepalive, .{ server.stream.sent, wants_reply });
    server.flush();
}

/// Asks the client for an answer, as a server does when it received nothing for a while.
pub fn ask_reply(server: *Server) void {
    assert(server.phase == .streaming);
    say_place(server, true);
}

/// Whether the log has something that the client has not got.
pub fn has_pending(server: *const Server) bool {
    const stream = &server.stream;
    const has_space = server.output.len - server.output_len > limits.replication_free_bytes_min;
    return server.phase == .streaming and has_space and stream.reported < server.database.log.end;
}

/// Makes the slot that a client waits for, or sends one message. Returns whether there was one of them.
pub fn go_on(server: *Server, now_ns: u64) bool {
    if (server.stream.new_slot == null) return send_next(server);
    if (now_ns < server.database.log.slot_ready_ns) return false;
    make_slot(server);
    return true;
}

fn send_next(server: *Server) bool {
    if (!has_pending(server)) return false;
    const stream = &server.stream;
    const log = &server.database.log;
    if (stream.transaction == log.transaction_count) {
        // The end of the log passed with no change for the client.
        stream.sent = log.end;
        say_place(server, false);
        return true;
    }
    const transaction = &log.transactions[stream.transaction];
    if (stream.step == 0) {
        stream.sent = transaction.commit;
        server.send(change_message.begin, .{transaction});
    } else if (stream.step <= transaction.changes.len) {
        send_change(server, log, &transaction.changes[stream.step - 1], transaction.commit);
    } else {
        stream.sent = transaction.end;
        stream.reported = transaction.end;
        server.send(change_message.commit, .{transaction});
        stream.transaction += 1;
    }
    if (server.phase != .streaming) return true;
    server.flush();
    stream.step = if (stream.step > transaction.changes.len) 0 else stream.step + 1;
    return true;
}

fn send_change(server: *Server, log: *const Log, change: *const LogChange, place: u64) void {
    if (place < log.published_from) {
        if (log.passes_over) return server.send(server_message.report, .{&skipped_publication});
        end_stream(server);
        return run.fail(server, &.{ .code = "42704", .message = "publication does not exist" });
    }
    for (change.tables) |table| describe(server, table);
    server.send(change_message.change, .{ place, change, server.stream.is_text });
}

/// `LoadPublications` in pgoutput.c.
const skipped_publication: Report = .{ .severity = .warning, .code = "55000", .message = "skipped loading publication" };

fn describe(server: *Server, table: *const LogTable) void {
    const stream = &server.stream;
    if (stream.has_described(table.id)) return;
    stream.described[stream.described_count] = table.id;
    stream.described_count += 1;
    server.send(change_message.table, .{table});
}

/// The session ends or goes back to its commands, and another one can use the slot.
pub fn end_stream(server: *Server) void {
    server.stream.new_slot = null;
    if (server.phase != .streaming) return;
    server.phase = .ready;
    const slot = if (server.database.log.slot) |*slot| slot else return;
    if (slot.owner == server.options.process_id) slot.owner = null;
}
