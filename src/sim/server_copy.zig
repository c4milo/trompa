//! How a session of the simulated server runs a COPY from the client. The rules are from PostgreSQL's source,
//! src/backend/commands/copyfrom.c (`CopyFrom`) and copyfromparse.c (`CopyGetData`).
const std = @import("std");
const core = @import("core");
const client_message = @import("client_message.zig");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const run = @import("server_run.zig");
const script_module = @import("script.zig");
const server_message = @import("server_message.zig");
const Answer = script_module.Answer;
const Reader = core.Reader;
const Report = script_module.Report;
const Server = @import("server.zig").Server;

/// A COPY that waits for its data.
pub const Copy = struct {
    /// The answer of the script.
    index: usize = 0,
    place: run.Place = .extended,
    data: [limits.stream_bytes_max]u8 = undefined,
    data_len: usize = 0,
    /// A cancel came. The server sees it when the next data has come, or when it puts the rows into the table.
    is_canceled: bool = false,
    tag: [limits.tag_bytes_max]u8 = undefined,

    fn received(self: *const Copy) []const u8 {
        return self.data[0..self.data_len];
    }
};

/// Asks for the data. A trigger can fail before the server reads any of it.
pub fn start(server: *Server, index: usize, place: run.Place) void {
    const answer = &server.script[index];
    run.end_query(server);
    server.send(server_message.copy_response, .{ 'G', answer.columns.len, answer.is_binary() });
    if (run.failure_of(answer, .before_data)) |report| return run.fail(server, report);
    server.phase = .copying;
    server.copy.index = index;
    server.copy.place = place;
    server.copy.data_len = 0;
    server.copy.is_canceled = false;
}

/// A server that waits for data drops each Sync and each Flush, because a client can have sent them before it knew of
/// the COPY. A message that is not about the COPY ends the session.
pub fn handle(server: *Server, request: *const client_message.Request, now_ns: u64) void {
    switch (request.*) {
        .sync, .flush => {},
        .copy_data => |data| take(server, data),
        .copy_done => if (server.copy.is_canceled and server.copy.data_len > 0) give_up(server, &run.user_cancel) else finish(server, now_ns),
        .copy_fail => give_up(server, &.{ .code = "57014", .message = "COPY from stdin failed" }),
        else => {
            const report: Report = .{ .code = "08P01", .message = "unexpected message type during COPY from stdin" };
            run.fail(server, &report);
            run.fail(server, &.{ .severity = .fatal, .code = report.code, .message = "protocol synchronization was lost" });
        },
    }
}

fn give_up(server: *Server, report: *const Report) void {
    server.phase = .ready;
    run.fail(server, report);
}

fn take(server: *Server, data: []const u8) void {
    const copy = &server.copy;
    if (copy.is_canceled) return give_up(server, &run.user_cancel);
    if (data.len > copy.data.len - copy.data_len) return server.fault("a COPY has more data than a test needs");
    @memcpy(copy.data[copy.data_len..][0..data.len], data);
    copy.data_len += data.len;
    if (failure_in(&server.script[copy.index], copy.received(), true)) |report| give_up(server, report);
}

fn failure_in(answer: *const Answer, data: []const u8, is_at_once: bool) ?*const Report {
    for (answer.data_failures) |*failure| {
        if (failure.is_at_once == is_at_once and std.mem.indexOf(u8, data, failure.text) != null) return &failure.report;
    }
    return null;
}

/// The data has ended, and the server checks it.
fn finish(server: *Server, now_ns: u64) void {
    const copy = &server.copy;
    const answer = &server.script[copy.index];
    server.phase = .ready;
    if (answer.data) |expected| if (!std.mem.eql(u8, expected, copy.received())) return server.fault("the data is not what the script expects");
    if (failure_in(answer, copy.received(), false)) |report| return run.fail(server, report);
    if (answer.data_delay_ns == 0) return complete(server, now_ns);
    server.work.wait = .{ .until_ns = now_ns + answer.data_delay_ns, .then = .copy };
}

pub fn complete(server: *Server, now_ns: u64) void {
    const copy = &server.copy;
    const answer = &server.script[copy.index];
    const rows = if (answer.is_binary()) count_binary(copy.received(), answer.columns.len) catch
        return server.fault("the data of a COPY is not in the binary format") else std.mem.count(u8, copy.received(), "\n");
    run.note_changes(server, copy.index, rows > 0);
    const tag = std.fmt.bufPrint(&copy.tag, "COPY {d}", .{rows}) catch unreachable;
    run.complete(server, tag, copy.place, now_ns);
}

/// The rows of data in the binary format (docs/specs/copy.sgml, "Binary Format"). The server takes data with no trailer,
/// but the document asks for one.
fn count_binary(data: []const u8, columns: usize) Reader.Error!usize {
    var reader: Reader = .init(data);
    if (!std.mem.eql(u8, try reader.take(constants.copy_signature.len), constants.copy_signature)) return error.Malformed;
    if (try reader.int(u32) != 0) return error.Malformed;
    if (try reader.int(u32) != 0) return error.Malformed;
    for (0..data.len) |rows| {
        const count = try reader.int(i16);
        if (count == constants.copy_trailer) {
            try reader.finish();
            return rows;
        }
        if (count != columns) return error.Malformed;
        for (0..columns) |_| _ = try reader.value();
    }
    return error.Malformed;
}

// Tests. `server_recording_test.zig` compares a COPY with those of a real server.

const testing = std.testing;

test "the rows of binary data are counted, and data that is cut is refused" {
    const header = "PGCOPY\n\xff\r\n\x00" ++ "\x00" ** 8;
    const row = "\x00\x01\x00\x00\x00\x02ab";
    const whole = header ++ row ++ "\x00\x01\xff\xff\xff\xff" ++ "\xff\xff";
    try testing.expectEqual(2, try count_binary(whole, 1));
    try testing.expectEqual(0, try count_binary(header ++ "\xff\xff", 1));
    try testing.expectError(error.Malformed, count_binary(whole, 2));
    // A row with one field too many, whose bytes would read as another row.
    try testing.expectError(error.Malformed, count_binary(header ++ "\x00\x01" ++ "\xff\xff", 0));
    // No flag is known, and no extension.
    for ([_]usize{ constants.copy_signature.len, header.len - 1 }) |place| {
        var changed = whole.*;
        changed[place] = 1;
        try testing.expectError(error.Malformed, count_binary(&changed, 1));
    }
    try testing.expectError(error.Malformed, count_binary(whole ++ "\x00", 1));
    for (0..whole.len) |end| try testing.expectError(error.Malformed, count_binary(whole[0..end], 1));
}
