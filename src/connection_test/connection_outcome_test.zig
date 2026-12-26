//! Each scenario comes to what it expects, whether or not the requests of a transaction go out together.
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const core = @import("core");
const link_module = @import("connection_link.zig");
const copy_fixtures = @import("copy_fixtures.zig");
const limits = @import("limits.zig");
const fixtures = @import("fixtures.zig");
const sim = @import("sim");
const wire = @import("wire");
const Link = link_module.Link;
const Scenario = fixtures.Scenario;

/// The startup message is the longest that a scenario sends.
const output_bytes_least: usize = 100;
/// The same for a COPY. Each message of the data holds a few rows.
const copy_output_bytes_least: usize = 118;

fn expect_scenario(scenario: *const Scenario, options: *const link_module.Options) !void {
    errdefer std.debug.print("the scenario is: {s}\n", .{scenario.name});
    var link: Link = undefined;
    try link.run(scenario, options);
    try testing.expectEqual(scenario.is_session_lost, link.closed != null);
    try testing.expectEqual(scenario.expected.len, link.ended);
    for (scenario.expected, link.results[0..link.ended]) |*expected, *result| {
        try testing.expectEqual(expected.outcome, result.outcome);
        try testing.expectEqual(expected.cause, result.cause);
        try testing.expectEqual(expected.sqlstate, result.sqlstate);
        try testing.expectEqual(expected.rows, result.rows);
        try testing.expectEqual(expected.rows_seen, result.rows_seen);
        try testing.expectEqual(expected.warning, result.warning);
        try testing.expectEqualSlices(?core.Cause, expected.parts, result.parts[0..result.part_count]);
        try testing.expectEqual(expected.parts_warned, result.parts_warned);
        try testing.expectEqual(expected.part, result.part);
        try testing.expectEqual(expected.begins_left, result.begins_left);
    }
    try link.check_claims();
}

test "each scenario comes to what it expects" {
    for (&fixtures.scenarios) |*scenario| {
        inline for (.{ false, true }) |is_pipelined| try expect_scenario(scenario, &.{ .is_pipelined = is_pipelined });
    }
}

test "an output that holds one statement at a time changes nothing" {
    for (&fixtures.scenarios) |*scenario| {
        const output_bytes = @max(scenario.output_bytes_least, if (scenario.is_copy()) copy_output_bytes_least else output_bytes_least);
        for (0..4) |bits| {
            try expect_scenario(scenario, &.{ .is_pipelined = bits & 1 != 0, .is_sent_late = bits & 2 != 0, .output_bytes = output_bytes });
        }
    }
}

test "a program that has its data late changes nothing" {
    for (&copy_fixtures.scenarios) |*scenario| {
        for ([_]usize{ limits.output_bytes_max, copy_output_bytes_least }) |output_bytes| {
            try expect_scenario(scenario, &.{ .is_data_late = true, .output_bytes = output_bytes });
        }
    }
}

test "a request that waits for the statements of another does not prepare them again" {
    var link: Link = undefined;
    var sent: [2]usize = undefined;
    inline for (.{ false, true }, &sent) |is_pipelined, *bytes| {
        try link.run(find("a transaction that runs a statement twice"), &.{ .is_pipelined = is_pipelined });
        bytes.* = link.options.to_server.delivered;
    }
    try testing.expectEqual(sent[0], sent[1]);
}

test "messages that the program did not ask for change nothing" {
    const notice = "N\x00\x00\x00\x20SNOTICE\x00VNOTICE\x00C00000\x00Mhi\x00\x00";
    const options: link_module.Options = .{ .server = .{ .interruption = notice ++ wire.fixtures.notification_response ++ wire.fixtures.parameter_status } };
    for (&fixtures.scenarios) |*scenario| try expect_scenario(scenario, &options);
}

test "the end of a session is told once to its request, and again at the close" {
    var link: Link = undefined;
    try link.run(find("the server stops after the commit"), &.{});
    try testing.expectEqual(.admin_shutdown, link.results[0].sqlstate);
    try testing.expectEqual(.server, link.closed);
    try testing.expectEqual(.admin_shutdown, link.closed_by);
}

test "the first request that a lost connection ends has the cause, and the others lost their connection" {
    var link: Link = undefined;
    // A byte of the first statement's answer becomes another message.
    const pipelined: link_module.Options = .{ .is_pipelined = true };
    const scenario = find("a transaction that commits");
    try link.run(scenario, &pipelined);
    const whole = link.options.to_client.delivered;
    try link.run(scenario, &.{ .is_pipelined = true, .changes = &.{.{ .at = whole / 2, .with = 0xff }} });
    try testing.expectEqual(.protocol, link.closed);
    var lost: usize = 0;
    for (link.results[0..link.ended]) |*result| {
        const cause = result.cause orelse continue;
        try testing.expectEqual(if (lost == 0) core.Cause.protocol else core.Cause.connection, cause);
        lost += 1;
    }
    try testing.expect(lost > 1);
}

test "the cause of a lost connection goes to the statement behind the request that reads the position" {
    const scenario = find("a request that reads the position, before a statement and behind it");
    var link: Link = undefined;
    try link.run(scenario, &.{ .is_pipelined = true });
    var lost: usize = 0;
    for (0..link.options.to_client.delivered) |at| {
        link.run(scenario, &.{ .is_pipelined = true, .changes = &.{.{ .at = at, .with = 0xff }} }) catch |err| {
            // A length that grew makes the connection wait for bytes that never come.
            if (err == error.Stuck) continue else return err;
        };
        if (link.ended == 0 or link.results[0].cause != .protocol) continue;
        try testing.expectEqual(.protocol, link.results[1].cause);
        lost += 1;
    }
    try testing.expect(lost > 0);
}

test "a statement that the server lost is prepared again, and one that failed is not" {
    var link: Link = undefined;
    try link.run(find("a statement whose plan changed"), &.{});
    try testing.expect(!link.connection.prepared.isSet(@intFromEnum(fixtures.Declared.select_changed)));
    try link.run(find("a statement that fails, and the one after it"), &.{});
    try testing.expect(link.connection.prepared.isSet(@intFromEnum(fixtures.Declared.insert_twice)));
}

test "a commit that can only roll back is never unknown" {
    var link: Link = undefined;
    for ([_][]const u8{ "a transaction with a statement that did not run does not commit", "a transaction whose BEGIN fails, before the server describes and before it runs" }) |name| {
        const scenario = find(name);
        try link.run(scenario, &.{});
        // The stream of the server ends at each byte, and the connection has sent the end of the transaction.
        for (0..link.options.to_client.delivered) |byte| {
            try link.run(scenario, &.{ .to_client = .{ .end_at = byte } });
            for (link.results[0..link.ended], scenario.requests[0..link.ended]) |*result, *request| {
                if (request.kind == .commit) try testing.expectEqual(.not_committed, result.outcome);
            }
        }
    }
}

test "a statement is never unknown when the end of its transaction can only roll back" {
    const scenario = find("a transaction whose check fails at the commit");
    const last = for (scenario.requests, 0..) |*request, index| {
        if (request.kind == .commit) break index;
    } else unreachable;
    const options: link_module.Options = .{ .is_pipelined = true, .spoils_before = last };
    var link: Link = undefined;
    try link.run(scenario, &options);
    try testing.expectEqual(.transaction_aborted, link.results[last].cause);
    for (0..link.options.to_client.delivered) |byte| {
        var ended = options;
        ended.to_client.end_at = byte;
        try link.run(scenario, &ended);
        for (link.results[0..@min(link.ended, last + 1)]) |*result| try testing.expect(result.outcome != .unknown and result.outcome != .committed);
    }
}

test "a request that reads the position does not bring back a transaction that cannot commit" {
    const scenario = find("a request that reads the position behind a transaction that commits");
    var link: Link = undefined;
    try link.run(scenario, &.{ .is_pipelined = true, .spoils_before = 2 });
    try testing.expectEqual(.transaction_aborted, link.results[2].cause);
    try testing.expectEqual(null, link.results[3].cause);
    try link.check_claims();
}

test "a server that changes its encoding loses the session" {
    const latin = "S\x00\x00\x00\x1bclient_encoding\x00LATIN1\x00";
    var link: Link = undefined;
    try link.run(&fixtures.scenarios[0], &.{ .server = .{ .interruption = latin } });
    try testing.expectEqual(.encoding, link.closed);
    try testing.expectEqual(0, link.submitted);
}

fn find(name: []const u8) *const Scenario {
    for (&fixtures.scenarios) |*scenario| {
        if (std.mem.eql(u8, scenario.name, name)) return scenario;
    }
    unreachable;
}

test "a statement behind a COPY goes out before the refusal, or after it" {
    // The server ends the session when the statement comes before the refusal.
    try expect_scenario(&fixtures.copy_before_statement, &.{});
    // This output holds the COPY alone. The server then drops the statement, up to the Sync.
    var link: Link = undefined;
    try link.run(&fixtures.copy_before_statement, &.{ .is_sent_late = true, .output_bytes = output_bytes_least });
    try testing.expectEqual(null, link.closed);
    try testing.expectEqual(.query_canceled, link.results[0].sqlstate);
    try testing.expectEqual(.not_committed, link.results[0].outcome);
    try testing.expectEqual(.committed, link.results[1].outcome);
    try link.check_claims();
}

test "a connection that runs nothing reads from the server while the stream is open" {
    const messages = [_]struct { bytes: []const u8, cause: ?connection.CloseCause }{
        .{ .bytes = wire.fixtures.notification_response, .cause = null },
        .{ .bytes = "E\x00\x00\x00\x20SFATAL\x00VFATAL\x00C57P01\x00Mgone\x00\x00", .cause = .server },
        .{ .bytes = wire.fixtures.ready_for_query_idle, .cause = .protocol },
        .{ .bytes = wire.fixtures.data_row, .cause = .protocol },
    };
    for (&messages) |*message| {
        var link: Link = undefined;
        try link.run_requests(&fixtures.scenarios[0], &.{});
        const client = &link.connection;
        try testing.expect(client.is_idle() and client.next() == null);
        @memcpy(client.receive_buffer()[0..message.bytes.len], message.bytes);
        client.received(message.bytes.len);
        const event = client.next();
        try testing.expectEqual(message.cause, if (event) |closed| closed.closed.cause else null);
    }
}

test "a connection that has run nothing takes no row" {
    var scenario = fixtures.scenarios[0];
    scenario.requests = &.{};
    var link: Link = undefined;
    try link.run_requests(&scenario, &.{});
    const client = &link.connection;
    try testing.expect(client.is_idle());
    @memcpy(client.receive_buffer()[0..wire.fixtures.data_row.len], wire.fixtures.data_row);
    client.received(wire.fixtures.data_row.len);
    try testing.expectEqual(connection.CloseCause.protocol, client.next().?.closed.cause);
}

/// What the server answers to `SELECT items`: a row, and then something that is no row of it.
const bad_rows = blk: {
    const start = wire.fixtures.bind_complete;
    const row = "D\x00\x00\x00\x17\x00\x02\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x07\x00\x00\x00\x01a";
    break :blk [_]struct { bytes: []const u8, right: usize }{
        // The second value ends behind the row.
        .{ .bytes = start ++ row ++ "D\x00\x00\x00\x17\x00\x02\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x07\x00\x00\x00\x02a", .right = 1 },
        // A byte is left behind the second value.
        .{ .bytes = start ++ row ++ "D\x00\x00\x00\x18\x00\x02\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x07\x00\x00\x00\x01ab", .right = 1 },
        // The row has another count of columns than the statement, and it is whole.
        .{ .bytes = start ++ row ++ "D\x00\x00\x00\x12\x00\x01\x00\x00\x00\x08\x00\x00\x00\x00\x00\x00\x00\x07" ++ row, .right = 1 },
        // There is no place for the count of columns.
        .{ .bytes = start ++ row ++ "D\x00\x00\x00\x05\x00", .right = 1 },
        .{ .bytes = start ++ "D\x00\x00\x00\x04" ++ row, .right = 0 },
    };
};

test "a row that breaks the protocol ends the session, whether or not the program reads it" {
    for (&bad_rows) |*bad| for ([_]bool{ true, false }) |is_read| {
        var link: Link = undefined;
        try link.run_requests(find("a statement, at its first use and at its second"), &.{});
        const client = &link.connection;
        ask_again(client, &link.scenario.requests[0], bad.bytes);
        if (bad.right > 0) {
            try testing.expect(client.next().?.* == .rows);
            if (is_read) try testing.expectEqual(bad.right, count_rows(&client.event.rows));
        }
        try testing.expectEqual(.protocol, client.next().?.ended.cause);
        try testing.expectEqual(.protocol, client.next().?.closed.cause);
    };
}

test "a row that nobody gets must be right too" {
    var link: Link = undefined;
    try link.run_requests(find("a script, and one that fails"), &.{});
    ask_again(&link.connection, &link.scenario.requests[0], wire.fixtures.row_description ++ bad_row);
    try testing.expectEqual(.protocol, link.connection.next().?.ended.cause);
    // Behind a row that is too long, a statement gets no row. This one has one column, and then two.
    const long_bytes = link.connection.input.body_bytes_max() + 1;
    const long_row = wire.fixtures.bind_complete ++ "D\x00\x00\x02\x00" ++ "\x00" ** (0x200 - @sizeOf(i32));
    try testing.expect(long_row.len > long_bytes);
    for ([_][]const u8{ bad_row, "D\x00\x00\x00\x0e\x00\x02\xff\xff\xff\xff\xff\xff\xff\xff" }) |wrong| {
        try link.run_requests(find("a row that is too long"), &.{});
        ask_again(&link.connection, &link.scenario.requests[0], long_row[0 .. long_row.len / 2]);
        try testing.expectEqual(null, link.connection.next());
        give(&link.connection, long_row[long_row.len / 2 ..]);
        try testing.expectEqual(null, link.connection.next());
        give(&link.connection, wrong);
        try testing.expectEqual(.row_too_large, link.connection.next().?.ended.cause);
        try testing.expectEqual(.protocol, link.connection.next().?.closed.cause);
    }
}

test "an answer to a statement that has an unusual end says what is true" {
    const start = wire.fixtures.bind_complete;
    const selected = "C\x00\x00\x00\x0dSELECT 0\x00";
    const idle = "Z\x00\x00\x00\x05I";
    const Expected = struct { bytes: []const u8, cause: ?core.Cause, outcome: core.Outcome };
    for ([_]Expected{
        .{ .bytes = start ++ selected ++ idle, .cause = null, .outcome = .committed },
        // The SQL of the program can have ended another transaction than its own.
        .{ .bytes = start ++ "C\x00\x00\x00\x0dROLLBACK\x00" ++ idle, .cause = null, .outcome = .unknown },
        .{ .bytes = start ++ selected ++ "Z\x00\x00\x00\x05T", .cause = .transaction_left_open, .outcome = .not_committed },
        .{ .bytes = start ++ selected ++ "Z\x00\x00\x00\x05E", .cause = .transaction_left_open, .outcome = .not_committed },
        .{ .bytes = "2\x00\x00\x00\x05I" ++ selected ++ idle, .cause = .protocol, .outcome = .unknown },
        .{ .bytes = start ++ start ++ selected ++ idle, .cause = .protocol, .outcome = .unknown },
        .{ .bytes = start ++ idle, .cause = .protocol, .outcome = .unknown },
        .{ .bytes = start ++ selected ++ selected ++ idle, .cause = .protocol, .outcome = .unknown },
    }, 0..) |expected, index| {
        errdefer std.debug.print("answer {d}\n", .{index});
        var link: Link = undefined;
        try link.run_requests(find("a statement, at its first use and at its second"), &.{});
        ask_again(&link.connection, &link.scenario.requests[0], expected.bytes);
        const ended = link.connection.next().?.ended;
        try testing.expectEqual(expected.cause, ended.cause);
        try testing.expectEqual(expected.outcome, ended.outcome);
    }
}

test "a server that has no transaction, and then goes back in it, commits nothing" {
    const refusal = "E\x00\x00\x00\x1eSERROR\x00C53200\x00Mno memory\x00\x00";
    var link: Link = undefined;
    try link.run_requests(find("a statement fails inside, and the transaction goes on"), &.{});
    const requests = link.scenario.requests;
    ask_again(&link.connection, &requests[0], refusal ++ "Z\x00\x00\x00\x05I");
    try testing.expectEqual(.server, link.connection.next().?.ended.cause);
    ask_again(&link.connection, &requests[1], "C\x00\x00\x00\x0dROLLBACK\x00C\x00\x00\x00\x0cRELEASE\x00Z\x00\x00\x00\x05T");
    try testing.expectEqual(null, link.connection.next().?.ended.cause);
    link.connection.submit(&requests[requests.len - 1]);
    try testing.expect(std.mem.indexOf(u8, link.connection.send_buffer(), "ROLLBACK") != null);
}

test "what is in a row that is too long is no message, whatever it looks like" {
    const like_an_end = "C\x00\x00\x00\x0dSELECT 7\x00";
    const value_bytes = 64 * like_an_end.len;
    const row_start = comptime "D" ++ std.mem.toBytes(std.mem.nativeToBig(i32, 10 + value_bytes)) ++ "\x00\x01" ++
        std.mem.toBytes(std.mem.nativeToBig(i32, value_bytes));
    var link: Link = undefined;
    try link.run_requests(find("a row that is too long"), &.{});
    ask_again(&link.connection, &link.scenario.requests[0], wire.fixtures.bind_complete ++ row_start);
    for (0..value_bytes / like_an_end.len) |_| {
        try testing.expectEqual(null, link.connection.next());
        give(&link.connection, like_an_end);
    }
    try testing.expectEqual(null, link.connection.next());
    give(&link.connection, "C\x00\x00\x00\x0dSELECT 1\x00Z\x00\x00\x00\x05I");
    const ended = link.connection.next().?.ended;
    try testing.expect(ended.cause == .row_too_large and ended.outcome == .committed and ended.rows == 1);
}

/// A row of one column whose value ends behind the row.
const bad_row = "D\x00\x00\x00\x0b\x00\x01\x00\x00\x00\x02a";

/// Runs a request that the connection ran before, and gives it what the server says first.
fn ask_again(client: *connection.Connection, request: *const connection.Request, bytes: []const u8) void {
    client.submit(request);
    client.sent(client.send_buffer().len);
    give(client, bytes);
}

fn give(client: *connection.Connection, bytes: []const u8) void {
    @memcpy(client.receive_buffer()[0..bytes.len], bytes);
    client.received(bytes.len);
}

fn count_rows(rows: *connection.Rows) usize {
    for (0..rows.messages.len + 1) |count| if (rows.next() == null) return count;
    unreachable;
}

test "a server that speaks protocol 3.2 gives a longer key" {
    const options: link_module.Options = .{ .server = .{ .version_max = wire.constants.protocol_3_2, .process_id = 9, .secret = "k" ** 32 } };
    var link: Link = undefined;
    try link.run(&fixtures.scenarios[0], &options);
    try testing.expectEqual(wire.constants.protocol_3_2, link.connection.start.version);
    const key = link.connection.cancel_key().?;
    try testing.expectEqual(9, key.process_id);
    try testing.expectEqualStrings("k" ** 32, key.secret);
}
