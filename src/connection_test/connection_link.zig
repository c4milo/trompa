//! Joins a connection with a simulated server through two streams, and runs a scenario to its end. A test
//! sets the byte where a stream is cut or ends.
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const core = @import("core");
const scram = @import("scram");
const sim = @import("sim");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const test_crypto = @import("test_crypto.zig");
const Connection = connection.Connection;
const Scenario = fixtures.Scenario;

const input_bytes: usize = 512;

/// What one request came to.
pub const Result = struct {
    cause: ?core.Cause,
    outcome: core.Outcome,
    rows: u64,
    rows_seen: u64,
    sqlstate: ?core.SqlState,
    warning: ?core.SqlState,
};

pub const Options = struct {
    to_server: sim.Stream = .{},
    to_client: sim.Stream = .{},
    server: sim.server.Options = .{},
    /// Null for a program that takes a server with no login.
    login: ?Login = null,
    /// Whether the requests of a transaction go out together.
    is_pipelined: bool = false,
    output_bytes: usize = limits.output_bytes_max,
    /// Whether the connection hears that its bytes are out only after the server has answered them.
    is_sent_late: bool = false,
    /// The bytes of the server's stream that change on their way.
    changes: []const Change = &.{},

    pub const Change = struct { at: usize, with: u8 };

    /// What a program knows of the login. Its count of iterations is low, because each test logs in again.
    pub const Login = struct {
        password: []const u8,
        channel: scram.Channel = .cleartext,
        is_binding_required: bool = false,
        iterations_min: u32 = 1,
        entropy: [scram.constants.entropy_bytes]u8 = @splat(1),
    };
};

pub const Link = struct {
    scenario: *const Scenario,
    options: Options,
    database: sim.Database = .{},
    server: sim.Server = undefined,
    connection: Connection = undefined,
    exchange: scram.Exchange = undefined,
    key_cache: scram.KeyCache = .{},
    input: [input_bytes]u8 = undefined,
    output: [limits.output_bytes_max]u8 = undefined,
    now_ns: u64 = 0,
    sent_late: usize = 0,
    submitted: usize = 0,
    results: [limits.scenario_requests_max]Result = undefined,
    ended: usize = 0,
    rows_seen: u64 = 0,
    has_started: bool = false,
    closed: ?connection.CloseCause = null,
    closed_by: ?core.SqlState = null,

    /// Runs the scenario until each request has ended or the connection has closed, and then lets the server
    /// come to its end.
    pub fn run(self: *Link, scenario: *const Scenario, options: *const Options) !void {
        self.* = .{ .scenario = scenario, .options = options.* };
        self.server.init(&fixtures.answers, &self.database, options.server);
        self.connection = .init(&.{ .input = &self.input, .output = self.output[0..self.options.output_bytes], .statements = &fixtures.statements });
        try self.connection.open(&.{ .login = self.login(), .user = "app" });
        for (0..limits.rounds_max) |_| {
            const has_sent = self.move_to_server();
            const has_received = self.move_to_client();
            const has_event = try self.take_events();
            if (self.closed != null or self.is_done()) break;
            if (!has_sent and !has_received and !has_event and !self.pass_time()) return error.Stuck;
        } else return error.TooManyRounds;
        self.end_server();
    }

    fn login(self: *Link) connection.Login {
        const known = self.options.login orelse return .trust;
        self.exchange = .init(&.{
            .crypto = test_crypto.context(),
            .password = known.password,
            .cache = &self.key_cache,
            .channel = known.channel,
            .is_binding_required = known.is_binding_required,
            .iterations_min = known.iterations_min,
            .entropy = known.entropy,
        });
        return .{ .scram = &self.exchange };
    }

    pub fn is_done(self: *const Link) bool {
        return self.has_started and self.ended == self.scenario.requests.len;
    }

    fn move_to_server(self: *Link) bool {
        self.report_sent(self.sent_late);
        const waiting = self.connection.send_buffer();
        const bytes = self.options.to_server.next(waiting);
        if (bytes.len > 0) self.server.receive(bytes, self.now_ns);
        self.sent_late = if (self.options.is_sent_late) bytes.len else 0;
        self.report_sent(bytes.len - self.sent_late);
        if (self.options.to_server.is_at_end()) self.server.end_of_input(self.now_ns);
        return bytes.len > 0;
    }

    fn report_sent(self: *Link, bytes: usize) void {
        if (bytes > 0) self.connection.sent(bytes);
    }

    fn move_to_client(self: *Link) bool {
        const room = self.connection.receive_buffer();
        const waiting = self.server.output[0..@min(self.server.output_len, room.len)];
        const start = self.options.to_client.delivered;
        const bytes = self.server.take_output(room[0..self.options.to_client.next(waiting).len]);
        for (self.options.changes) |change| {
            if (change.at >= start and change.at < start + bytes.len) room[change.at - start] ^= change.with;
        }
        if (bytes.len > 0) self.connection.received(bytes.len);
        const is_server_gone = self.server.phase == .ended and self.server.output_len == 0;
        if (is_server_gone or self.options.to_client.is_at_end()) self.connection.end_of_stream();
        return bytes.len > 0;
    }

    fn take_events(self: *Link) !bool {
        var has_event = self.connection.is_deriving();
        if (has_event) self.connection.derive();
        // An event takes a byte of the stream at least, or it ends a request.
        for (0..limits.rounds_max) |_| {
            const event = self.connection.next() orelse break;
            has_event = true;
            try testing.expectEqual(null, self.closed);
            switch (event) {
                .started => self.has_started = true,
                .rows => |rows| try self.take_rows(rows),
                .ended => |ended| try self.take_end(&ended),
                .closed => |closed| {
                    self.closed = closed.cause;
                    self.closed_by = if (closed.server) |*server| server.sqlstate else null;
                },
            }
        }
        if (self.has_started) self.submit_next();
        return has_event;
    }

    fn take_rows(self: *Link, rows: connection.Rows) !void {
        try testing.expect(self.ended < self.submitted);
        // The rows lie in the input, so nothing may arrive while the program reads them.
        try testing.expectEqual(0, self.connection.receive_buffer().len);
        var left = rows;
        const messages_max = rows.messages.len;
        for (0..messages_max) |_| {
            _ = left.next() orelse break;
            self.rows_seen += 1;
        }
    }

    fn take_end(self: *Link, ended: *const connection.Ended) !void {
        try testing.expect(self.ended < self.submitted);
        try testing.expectEqual(&self.scenario.requests[self.ended], ended.request);
        self.results[self.ended] = .{
            .cause = ended.cause,
            .outcome = ended.outcome,
            .rows = ended.rows,
            .rows_seen = self.rows_seen,
            .sqlstate = if (ended.server) |*server| server.sqlstate else null,
            .warning = if (ended.warning) |*warning| warning.sqlstate else null,
        };
        self.ended += 1;
        self.rows_seen = 0;
    }

    /// Submits what the connection can take: one request, or the rest of its transaction too.
    fn submit_next(self: *Link) void {
        for (self.submitted..self.scenario.requests.len) |index| {
            const request = &self.scenario.requests[index];
            if (self.connection.phase != .ready) return;
            const follows = self.options.is_pipelined and request.is_in_transaction and request.begin == null;
            if (!self.connection.is_idle() and !follows) return;
            self.connection.submit(request);
            self.submitted += 1;
        }
    }

    /// Nothing moves, so the server waits for the time or for a cancel. Returns whether that was so.
    fn pass_time(self: *Link) bool {
        const until_ns = self.server.deadline() orelse return false;
        if (self.scenario.cancels) {
            self.server.cancel(self.now_ns);
        } else {
            self.now_ns = until_ns;
            self.server.turn(self.now_ns);
        }
        return true;
    }

    /// The server runs what it has got, after the connection is gone.
    fn end_server(self: *Link) void {
        self.server.end_of_input(self.now_ns);
        for (0..limits.rounds_max) |_| {
            if (!self.pass_time()) return;
        }
        unreachable;
    }

    /// Fails when a request says that its change is in the database, or that it is not, and that is false.
    pub fn check_claims(self: *const Link) !void {
        try testing.expectEqual(null, self.server.violation);
        try testing.expectEqual(self.submitted, self.ended);
        for (0..self.submitted) |index| {
            const claimed = self.claim_of(index);
            if (claimed == .unknown) continue;
            const changes = if (claimed == .committed) self.writes_of(index) else 0;
            try testing.expectEqual(changes, self.changes_of(index));
        }
    }

    /// What the program can say of a request. A statement of a transaction has the outcome of the commit.
    fn claim_of(self: *const Link, index: usize) core.Outcome {
        const outcome = self.results[index].outcome;
        if (outcome != .in_transaction) return outcome;
        for (index + 1..self.submitted) |later| switch (self.scenario.requests[later].kind) {
            .commit => return self.results[later].outcome,
            .rollback => return .not_committed,
            else => {},
        };
        return .not_committed;
    }

    /// How many of the statements of a request write.
    fn writes_of(self: *const Link, index: usize) u32 {
        return self.sum(index, false);
    }

    /// How many of the changes of a request are in the database. A scenario writes with each statement once,
    /// but for those that wait for a standby.
    fn changes_of(self: *const Link, index: usize) u32 {
        return self.sum(index, true);
    }

    fn sum(self: *const Link, index: usize, is_in_database: bool) u32 {
        const request = &self.scenario.requests[index];
        var total: u32 = 0;
        for (request.parts) |*part| {
            total += self.count(switch (part.statement) {
                .declared => |statement| fixtures.statements[statement].sql,
                .dynamic => |dynamic| dynamic.sql,
            }, is_in_database);
        }
        var pieces = std.mem.tokenizeScalar(u8, request.script, ';');
        for (0..request.script.len) |_| {
            const piece = pieces.next() orelse break;
            total += self.count(std.mem.trim(u8, piece, " "), is_in_database);
        }
        return total;
    }

    fn count(self: *const Link, sql: []const u8, is_in_database: bool) u32 {
        const answer = sim.script.find(&fixtures.answers, sql) orelse return 0;
        return if (is_in_database) self.database.committed[answer] else @intFromBool(fixtures.answers[answer].writes);
    }
};
