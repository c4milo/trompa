//! One session of a simulated PostgreSQL server (docs/design.md §13). It reads the bytes of a client,
//! answers from a script, and counts the changes that commit. It has no clock: each call says the time.
//!
//! The order of the messages follows `PostgresMain` in PostgreSQL's source, src/backend/tcop/postgres.c.
//! `server_recording_test.zig` compares it with a real server, message by message.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const client_message = @import("client_message.zig");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const run = @import("server_run.zig");
const script_module = @import("script.zig");
const server_copy = @import("server_copy.zig");
const server_listen = @import("server_listen.zig");
const server_login = @import("server_login.zig");
const server_message = @import("server_message.zig");
const server_statements = @import("server_statements.zig");
const server_token = @import("server_token.zig");
const Answer = script_module.Answer;
const Database = script_module.Database;

pub const Options = struct {
    /// The newest version of the protocol that the server speaks.
    version_max: u32 = constants.protocol_3_0,
    process_id: u32 = 1,
    secret: []const u8 = "secr",
    /// Whether the server says that it is a standby.
    is_standby: bool = false,
    /// Messages that the server sends before each of its own, once the session has started. A server can
    /// send a notice, a setting or a notification between any two messages.
    interruption: []const u8 = "",
    /// Null for a server that takes each login.
    login: ?server_login.Options = null,
    /// A server that asks for a token or a password as it is, in place of a login with SCRAM.
    token: ?server_token.Options = null,
};

pub const Server = struct {
    script: []const Answer,
    database: *Database,
    options: Options,
    phase: enum { opening, login_first, login_final, token, token_refused, ready, copying, ended } = .opening,
    /// What the client did that a real client must not do. A test expects null.
    violation: ?[]const u8 = null,

    input: [limits.stream_bytes_max]u8 = undefined,
    input_len: usize = 0,
    /// All bytes that the client sent.
    input_bytes: usize = 0,
    output: [limits.stream_bytes_max]u8 = undefined,
    output_len: usize = 0,
    /// The bytes of it that the server has sent. It keeps the others until it has a reason to send.
    flushed_len: usize = 0,
    /// The bytes of the output that the caller has taken.
    taken: usize = 0,
    /// The bytes up to the end of "AuthenticationOk".
    login_bytes: usize = 0,

    login: server_login.Login = undefined,
    /// The tokens and passwords that the client showed.
    tokens_shown: usize = 0,
    client_encoding: server_statements.Name = .init("UTF8"),
    prepared: server_statements.Statements = .{},
    portal: ?run.Command = null,
    /// After an error, the server drops each message until a Sync.
    is_skipping: bool = false,
    work: run.Work = .{},
    copy: server_copy.Copy = .{},
    channels: server_listen.Channels = .{},
    statement_timeout_ns: ?u64 = null,
    is_client_gone: bool = false,
    /// Whether the client said that it goes.
    has_terminate: bool = false,
    /// The transactions that the client started inside another one. PostgreSQL only warns of that.
    nested_begins: usize = 0,
    /// The messages of a COPY that came outside one. PostgreSQL drops them, because a client can have sent them before
    /// it knew that its COPY failed. trompa sends none after that.
    stray_data: usize = 0,
    /// The key of a cancel that this connection carried. The caller gives it to the session it names.
    cancel_request: ?u32 = null,

    pub fn init(self: *Server, script: []const Answer, database: *Database, options: Options) void {
        assert(script.len <= limits.answers_max);
        self.* = .{ .script = script, .database = database, .options = options };
    }

    /// Takes bytes of the client, and runs what they ask for.
    pub fn receive(self: *Server, bytes: []const u8, now_ns: u64) void {
        assert(bytes.len <= self.input.len - self.input_len);
        @memcpy(self.input[self.input_len..][0..bytes.len], bytes);
        self.input_len += bytes.len;
        self.input_bytes += bytes.len;
        self.turn(now_ns);
    }

    /// Runs until the server waits for the client or for the time.
    pub fn turn(self: *Server, now_ns: u64) void {
        // Each pass takes a message, a piece of a query or a wait, so what has arrived bounds the loop.
        for (0..limits.steps_max) |_| {
            if (self.phase == .ended or !self.step(now_ns)) return;
        }
        unreachable;
    }

    /// The time when a statement or a commit ends its wait, or null. A notification is due at once.
    pub fn deadline(self: *const Server) ?u64 {
        if (self.work.wait) |*wait| return wait.until_ns;
        return if (server_listen.has_news(self)) 0 else null;
    }

    /// Another connection asked to cancel what this session runs. A session that runs nothing drops it.
    pub fn cancel(self: *Server, now_ns: u64) void {
        if (self.work.wait) |*wait| wait.is_canceled = true;
        if (self.phase == .copying) self.copy.is_canceled = true;
        self.turn(now_ns);
    }

    /// The client is gone. The server still runs each message that it has, so a statement can commit
    /// after this. Then it rolls back what has not committed.
    pub fn end_of_input(self: *Server, now_ns: u64) void {
        self.is_client_gone = true;
        self.turn(now_ns);
    }

    /// The session ends at once, as when the server crashes. What has not committed is lost.
    pub fn end_session(self: *Server) void {
        self.work.abort();
        self.phase = .ended;
    }

    /// Takes the bytes that the server sent.
    pub fn take_output(self: *Server, buffer: []u8) []const u8 {
        const count = @min(buffer.len, self.flushed_len);
        @memcpy(buffer[0..count], self.output[0..count]);
        std.mem.copyForwards(u8, &self.output, self.output[count..self.output_len]);
        self.output_len -= count;
        self.flushed_len -= count;
        self.taken += count;
        return buffer[0..count];
    }

    /// Returns whether the server did something.
    fn step(self: *Server, now_ns: u64) bool {
        if (self.work.wait) |wait| {
            if (now_ns < wait.until_ns and !wait.is_canceled) return false;
            run.end_wait(self, now_ns);
            return true;
        }
        if (self.work.query != null) {
            run.next_piece(self, now_ns);
            return true;
        }
        return self.read_message(now_ns);
    }

    fn read_message(self: *Server, now_ns: u64) bool {
        const tag_bytes: usize = @intFromBool(self.phase != .opening);
        const input = self.input[0..self.input_len];
        const len = client_message.whole_len(input, tag_bytes) catch return self.violate("a length is too short");
        const message = input[0 .. len orelse {
            if (self.is_client_gone) self.end_session();
            return server_listen.tell_at_once(self);
        }];
        if (self.phase != .copying) self.work.request = .extended;
        self.handle(message, now_ns);
        // The server runs a query piece by piece. So its text stays until the last piece.
        if (self.work.query == null) self.drop_input(message.len) else self.work.query_bytes = message.len;
        return true;
    }

    pub fn drop_input(self: *Server, count: usize) void {
        assert(count <= self.input_len);
        std.mem.copyForwards(u8, &self.input, self.input[count..self.input_len]);
        self.input_len -= count;
    }

    fn handle(self: *Server, message: []const u8, now_ns: u64) void {
        if (self.phase == .opening) {
            const opening = client_message.parse_opening(message) catch return self.fault("an opening is malformed");
            return self.open(&opening);
        }
        if (self.phase == .login_first or self.phase == .login_final) return self.log_in(message);
        if (self.phase == .token or self.phase == .token_refused) return server_token.handle(self, message);
        const request = client_message.parse_request(message) catch return self.fault("a request is malformed");
        if (self.phase == .copying) return server_copy.handle(self, &request, now_ns);
        if (request == .terminate) {
            self.has_terminate = true;
            return self.end_session();
        }
        if (request == .sync) {
            self.is_skipping = false;
            return run.sync(self, now_ns);
        }
        if (self.is_skipping) return;
        self.answer(&request, now_ns);
    }

    fn open(self: *Server, opening: *const client_message.Opening) void {
        switch (opening.*) {
            // This server has no TLS, and the client may go on without it.
            .tls_request => self.put_byte(constants.refuse_tls),
            .cancel_request => |request| {
                self.cancel_request = request.process_id;
                self.phase = .ended;
            },
            .startup => |startup| self.start(&startup),
        }
    }

    fn start(self: *Server, startup: *const client_message.Startup) void {
        if (startup.version >> constants.major_version_shift != constants.major_version) return self.fault("the major version is not 3");
        if (startup.setting("user") == null) return self.fault("the startup names no user");
        if (startup.setting("statement_timeout")) |text| {
            const milliseconds = std.fmt.parseInt(u64, text, constants.decimal) catch return self.fault("the timeout is no number");
            if (milliseconds > 0) self.statement_timeout_ns = milliseconds * constants.nanoseconds_per_millisecond;
        }
        if (startup.version > self.options.version_max) self.send(server_message.negotiate_protocol_version, .{self.options.version_max});
        if (startup.setting("client_encoding")) |encoding| self.client_encoding = .init(encoding);
        self.ask_login();
    }

    fn ask_login(self: *Server) void {
        if (self.options.token) |*token| return server_token.ask(self, token);
        const login = self.options.login orelse return self.greet();
        switch (login.fault) {
            .asks_nothing => return self.greet(),
            .asks_cleartext => return self.send(server_message.authentication, .{ constants.authentication_cleartext, "" }),
            else => {},
        }
        self.login = .{ .options = login };
        self.phase = .login_first;
        const offer = if (login.end_point == null) constants.mechanism ++ "\x00\x00" else constants.mechanism_plus ++ "\x00" ++ constants.mechanism ++ "\x00\x00";
        self.send(server_message.authentication, .{ constants.authentication_sasl, offer });
    }

    /// Takes a "SASLInitialResponse" or a "SASLResponse".
    fn log_in(self: *Server, message: []const u8) void {
        const response = client_message.parse_sasl(message, self.phase == .login_first) catch return self.fault("a login is malformed");
        self.answer_login(&response) catch |err| switch (err) {
            error.Fault => self.fault("a login breaks RFC 5802"),
            error.Password => run.fail(self, &.{ .severity = .fatal, .code = "28P01", .message = "password authentication failed" }),
        };
    }

    fn answer_login(self: *Server, response: *const client_message.Sasl) server_login.Error!void {
        if (self.phase == .login_first) {
            const first = try self.login.answer_first(response.mechanism, response.data);
            self.phase = .login_final;
            return self.send(server_message.authentication, .{ constants.authentication_sasl_continue, first });
        }
        var final: server_login.Text = .{};
        try self.login.answer_final(response.data, &final);
        if (self.login.options.fault != .proves_nothing) {
            self.send(server_message.authentication, .{ constants.authentication_sasl_final, final.view() });
        }
        self.greet();
    }

    /// The login is done. The server says who it is, and that it is ready.
    pub fn greet(self: *Server) void {
        self.send(server_message.authentication_ok, .{});
        self.login_bytes = self.taken + self.output_len;
        self.send(server_message.parameter_status, .{ "client_encoding", self.client_encoding.bytes[0..self.client_encoding.len] });
        self.send(server_message.parameter_status, .{ "in_hot_standby", if (self.options.is_standby) "on" else "off" });
        self.send(server_message.parameter_status, .{ "default_transaction_read_only", "off" });
        self.send(server_message.backend_key_data, .{ self.options.process_id, self.options.secret });
        self.phase = .ready;
        self.send_ready();
    }

    fn answer(self: *Server, request: *const client_message.Request, now_ns: u64) void {
        switch (request.*) {
            .query => |sql| run.start_query(self, sql),
            .parse => |parse| self.prepare(&parse),
            .bind => |bind| self.bind_portal(&bind),
            .describe_statement => |name| self.describe(name),
            .close_statement => |name| self.close(name),
            .execute => run.execute(self, self.portal orelse return self.fault("an Execute has no portal"), .extended, now_ns),
            .flush => self.flush(),
            .copy_data, .copy_done, .copy_fail => self.stray_data += 1,
            .sync, .terminate => unreachable,
        }
    }

    fn prepare(self: *Server, parse: *const client_message.Request.Parse) void {
        const command = run.Command.of(self.script, parse.sql) orelse return self.fault("the script has no answer to the SQL");
        self.work.begin();
        if (parse.name.len == 0) self.prepared.remove(parse.name);
        if (self.refuses_in_failed(&command)) return;
        if (command.failure_at(self.script, .parse)) |report| return run.fail(self, report);
        if (self.prepared.find(parse.name) != null) {
            return run.fail(self, &.{ .code = "42P05", .message = "prepared statement already exists" });
        }
        self.prepared.add(parse.name, command);
        self.send(server_message.empty, .{'1'});
    }

    fn bind_portal(self: *Server, bind: *const client_message.Request.Bind) void {
        const command = self.prepared.find(bind.statement) orelse return self.fail_unknown_statement();
        const expected = command.parameter_type_ids(self.script).len;
        if (bind.value_count != expected) {
            return run.fail(self, &.{ .code = "08P01", .message = "bind message supplies the wrong count of parameters" });
        }
        self.work.begin();
        if (self.refuses_in_failed(&command)) return;
        if (command.answer(self.script)) |found| {
            const parameters = found.parameters orelse bind.values;
            if (!std.mem.eql(u8, parameters, bind.values)) return self.fault("a parameter is not the one that the script expects");
        }
        self.portal = command;
        self.send(server_message.empty, .{'2'});
    }

    fn describe(self: *Server, name: []const u8) void {
        const command = self.prepared.find(name) orelse return self.fail_unknown_statement();
        self.work.begin();
        if (command.columns(self.script).len > 0 and self.refuses_in_failed(&command)) return;
        self.send(server_message.parameter_description, .{command.parameter_type_ids(self.script)});
        if (command.columns(self.script).len == 0) return self.send(server_message.empty, .{'n'});
        self.send(server_message.row_description, .{command.columns(self.script)});
    }

    fn close(self: *Server, name: []const u8) void {
        self.prepared.remove(name);
        self.send(server_message.empty, .{'3'});
    }

    fn fail_unknown_statement(self: *Server) void {
        run.fail(self, &.{ .code = "26000", .message = "prepared statement does not exist" });
    }

    /// In a transaction that has failed, the server runs only what ends it.
    pub fn refuses_in_failed(self: *Server, command: *const run.Command) bool {
        if (self.work.transaction != .failed or command.ends_transaction()) return false;
        run.fail(self, &run.failed_transaction);
        return true;
    }

    pub fn send_ready(self: *Server) void {
        if (self.work.status() == .idle) server_listen.tell(self);
        self.send(server_message.ready_for_query, .{self.work.status()});
    }

    pub fn send(self: *Server, write: anytype, arguments: anytype) void {
        var writer: core.Writer = .{ .buffer = &self.output, .index = self.output_len };
        switch (self.phase) {
            .opening, .login_first, .login_final, .token, .token_refused => {},
            .ready, .copying, .ended => writer.put(self.options.interruption) catch unreachable,
        }
        const start_index = writer.index;
        @call(.auto, write, .{&writer} ++ arguments) catch unreachable;
        self.output_len = writer.index;
        if (self.flushes_after(self.output[start_index])) self.flush();
    }

    /// Whether the server sends what it has, once it has written a message with this tag. A client that forgets a Flush
    /// waits forever for the others.
    fn flushes_after(self: *const Server, tag: u8) bool {
        if (self.phase != .ready and self.phase != .copying) return true;
        if (self.output_len - self.flushed_len >= constants.send_buffer_bytes) return true;
        return switch (tag) {
            'Z', 'G', 'E', 'N' => true,
            else => false,
        };
    }

    pub fn flush(self: *Server) void {
        self.flushed_len = self.output_len;
    }

    fn put_byte(self: *Server, byte: u8) void {
        self.output[self.output_len] = byte;
        self.output_len += 1;
        self.flush();
    }

    pub fn fault(self: *Server, text: []const u8) void {
        if (self.violation == null) self.violation = text;
        self.end_session();
    }

    fn violate(self: *Server, text: []const u8) bool {
        self.fault(text);
        return true;
    }
};

// Tests. `server_recording_test.zig` compares the messages with those of a real server.

const testing = std.testing;
const insert: Answer = .{ .sql = "INSERT", .tag = "INSERT 0 1", .writes = true };
const query_insert = "Q\x00\x00\x00\x0bINSERT\x00";
const startup_3_2 = "\x00\x00\x00\x10\x00\x03\x00\x02user\x00u\x00\x00";

const Session = struct {
    database: Database = .{},
    server: Server = undefined,
    output: [limits.stream_bytes_max]u8 = undefined,

    fn start(self: *Session, script: []const Answer) void {
        self.* = .{};
        self.server.init(script, &self.database, .{});
        self.server.receive(startup_3_2, 0);
        _ = self.server.take_output(&self.output);
    }

    /// The tags of the messages that the server sent.
    fn tags(self: *Session, buffer: []u8) ![]const u8 {
        var rest = self.server.take_output(&self.output);
        var count: usize = 0;
        while (count < buffer.len and rest.len > 0) : (count += 1) {
            buffer[count] = rest[0];
            rest = rest[(try client_message.whole_len(rest, 1)).?..];
        }
        return buffer[0..count];
    }
};

test "a session starts after the server refuses TLS" {
    var session: Session = .{};
    var tags: [limits.report_text_bytes_max]u8 = undefined;
    session.server.init(&.{}, &session.database, .{ .process_id = 7 });
    session.server.receive("\x00\x00\x00\x08\x04\xd2\x16\x2f", 0);
    try testing.expectEqualStrings("N", session.server.take_output(&session.output));
    session.server.receive(startup_3_2, 0);
    try testing.expectEqualStrings("vRSSSKZ", try session.tags(&tags));
    try testing.expectEqual(null, session.server.violation);
}

test "a cancel names the session that it is for, and ends its connection" {
    var session: Session = .{};
    session.server.init(&.{}, &session.database, .{});
    session.server.receive("\x00\x00\x00\x10\x04\xd2\x16\x2e\x00\x00\x00\x07secr", 0);
    try testing.expectEqual(7, session.server.cancel_request);
    try testing.expectEqual(.ended, session.server.phase);
    try testing.expectEqual(0, session.server.output_len);
}

test "a client that breaks the protocol is a violation" {
    const Case = struct { bytes: []const u8, violation: []const u8 };
    const cases = [_]Case{
        .{ .bytes = "S\x00\x00\x00\x03", .violation = "a length is too short" },
        .{ .bytes = "S\x00\x00\x00\x05\x00", .violation = "a request is malformed" },
        .{ .bytes = "Q\x00\x00\x00\x07no\x00", .violation = "the script has no answer to the SQL" },
        .{ .bytes = "E\x00\x00\x00\x09\x00\x00\x00\x00\x00", .violation = "an Execute has no portal" },
    };
    var session: Session = undefined;
    for (&cases) |*case| {
        session.start(&.{insert});
        session.server.receive(case.bytes, 0);
        try testing.expectEqualStrings(case.violation, session.server.violation.?);
        try testing.expectEqual(.ended, session.server.phase);
    }
}

test "a statement whose client is gone still commits, and one that the server's end cuts does not" {
    var slow = insert;
    slow.delay_ns = 5;
    var session: Session = undefined;
    inline for (.{ true, false }) |is_client_gone| {
        session.start(&.{slow});
        session.server.receive(query_insert, 1);
        try testing.expectEqual(6, session.server.deadline());
        if (is_client_gone) session.server.end_of_input(2) else session.server.end_session();
        session.server.turn(5);
        try testing.expectEqual(0, session.database.committed[0]);
        session.server.turn(6);
        try testing.expectEqual(@intFromBool(is_client_gone), session.database.committed[0]);
        try testing.expectEqual(.ended, session.server.phase);
    }
}

test "the server can end a session after the commit, and before it says so" {
    var fatal = insert;
    fatal.failure = .{ .stage = .committed, .report = .{ .severity = .fatal, .code = "57P01", .message = "ended" } };
    var session: Session = undefined;
    var tags: [limits.report_text_bytes_max]u8 = undefined;
    session.start(&.{fatal});
    session.server.receive(query_insert, 0);
    try testing.expectEqualStrings("E", try session.tags(&tags));
    try testing.expectEqual(1, session.database.committed[0]);
    try testing.expectEqual(.ended, session.server.phase);
}

test "an answer waits for a Flush or a Sync" {
    var session: Session = undefined;
    var tags: [limits.report_text_bytes_max]u8 = undefined;
    for ([_][]const u8{ "H\x00\x00\x00\x04", "S\x00\x00\x00\x04" }, [_][]const u8{ "1", "1Z" }) |last, expected| {
        session.start(&.{insert});
        session.server.receive("P\x00\x00\x00\x0e\x00INSERT\x00\x00\x00", 0);
        try testing.expectEqualStrings("", try session.tags(&tags));
        session.server.receive(last, 0);
        try testing.expectEqualStrings(expected, try session.tags(&tags));
    }
}
