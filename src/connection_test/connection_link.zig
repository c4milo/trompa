//! Joins a connection with a simulated server through two streams, and runs a scenario to its end. A test
//! sets the byte where a stream is cut or ends.
const std = @import("std");
const testing = std.testing;
const connection = @import("connection");
const core = @import("core");
const scram = @import("scram");
const sim = @import("sim");
const tls = @import("tls");
const copy_fixtures = @import("copy_fixtures.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const test_crypto = @import("test_crypto.zig");
const Connection = connection.Connection;
const Scenario = fixtures.Scenario;

const input_bytes: usize = 512;
/// The two sides draw other random bytes.
const server_random_start: u64 = std.math.maxInt(u32);

/// What one request came to.
pub const Result = struct {
    cause: ?core.Cause,
    outcome: core.Outcome,
    rows: u64,
    rows_seen: u64,
    parts: [connection.limits.batch_statements_max]?core.Cause,
    part_count: usize,
    parts_warned: usize,
    part: u8,
    sqlstate: ?core.SqlState,
    warning: ?core.SqlState,
};

pub const Options = struct {
    to_server: sim.Stream = .{},
    to_client: sim.Stream = .{},
    server: sim.server.Options = .{},
    /// Null for a program that takes a server with no login.
    login: ?Login = null,
    /// A token or a password that the program shows as it is, in place of `login`.
    token: ?Token = null,
    /// Whether the requests of a transaction go out together.
    is_pipelined: bool = false,
    /// Whether the program has the data of a COPY only after it had the writer once and had no use for it.
    is_data_late: bool = false,
    /// The program says before this request that a statement of its transaction did not run.
    spoils_before: ?usize = null,
    /// Null for what each kind of session needs.
    output_bytes: ?usize = null,
    /// Whether the connection hears that its bytes are out only after the server has answered them.
    is_sent_late: bool = false,
    /// Whether the stream stays open after the server has ended its session.
    is_held_open: bool = false,
    /// Null for a session in cleartext.
    tls: ?Tls = null,
    hears_notifications: bool = false,
    hears_notices: bool = false,
    /// The bytes of the server's stream that change on their way.
    changes: []const Change = &.{},

    pub const Change = struct { at: usize, with: u8 };
    pub const Token = struct { form: enum { oauth, password }, text: []const u8 };

    pub const Tls = struct {
        server: sim.tls_server.Options,
        trust: tls.Trust,
        unix_seconds: u64 = sim.certificates.valid_at,
        /// What the client shows to a server that asks for a certificate.
        identity: ?*const tls.Identity = null,
    };

    fn output_bytes_default(self: *const Options) usize {
        const known = self.tls orelse return limits.output_bytes_max;
        return if (known.identity == null) limits.tls_output_bytes_max else limits.certificate_output_bytes_max;
    }

    /// What a program knows of the login. Its count of iterations is low, because each test logs in again.
    pub const Login = struct {
        password: []const u8,
        /// The hash of a certificate, for a login that is bound to it with no TLS below it.
        end_point: ?[]const u8 = null,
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
    tls_server: sim.TlsServer = undefined,
    session: tls.Session = undefined,
    handshake: tls.HandshakeMemory = undefined,
    client_random: sim.random.Counter = .{},
    server_random: sim.random.Counter = .{ .count = server_random_start },
    connection: Connection = undefined,
    exchange: scram.Exchange = undefined,
    key_cache: scram.KeyCache = .{},
    demand: connection.TokenDemand = .{},
    input: [tls.limits.record_bytes_max + input_bytes]u8 = undefined,
    output: [limits.certificate_output_bytes_max]u8 = undefined,
    now_ns: u64 = 0,
    sent_late: usize = 0,
    submitted: usize = 0,
    results: [limits.scenario_requests_max]Result = undefined,
    ended: usize = 0,
    rows_seen: u64 = 0,
    /// What the program gave to the COPY that runs: rows or bytes.
    given: usize = 0,
    has_seen_writer: bool = false,
    /// The program wrote nothing the last time, so it does not get the writer again until `go_on`.
    has_no_writer: bool = false,
    parts: [connection.limits.batch_statements_max]?core.Cause = @splat(null),
    part_count: usize = 0,
    parts_warned: usize = 0,
    notifications: usize = 0,
    notices: usize = 0,
    has_started: bool = false,
    closed: ?connection.CloseCause = null,
    closed_by: ?core.SqlState = null,
    tls_failure: ?tls.Failure = null,

    /// Runs the scenario until each request has ended or the connection has closed, and then lets the server
    /// come to its end.
    pub fn run(self: *Link, scenario: *const Scenario, options: *const Options) !void {
        try self.run_requests(scenario, options);
        try self.say_goodbye();
        self.end_server();
    }

    /// The same, and it leaves the connection open.
    pub fn run_requests(self: *Link, scenario: *const Scenario, options: *const Options) !void {
        self.* = .{ .scenario = scenario, .options = options.* };
        self.server.init(&fixtures.answers, &self.database, options.server);
        const is_secure = self.options.tls != null;
        self.connection = .init(&.{
            .input = self.input[0..if (is_secure) self.input.len else input_bytes],
            .output = self.output[0 .. options.output_bytes orelse options.output_bytes_default()],
            .statements = &fixtures.statements,
            .hears_notifications = self.options.hears_notifications,
            .hears_notices = self.options.hears_notices,
        });
        try self.connection.open(&.{ .security = try self.secure(), .login = self.login(), .user = "app" });
        for (0..limits.rounds_max) |_| {
            const has_sent = try self.move_to_server();
            const has_received = self.move_to_client();
            const has_event = try self.take_events();
            if (self.closed != null or self.is_done()) return;
            if (!has_sent and !has_received and !has_event and !self.pass_time()) return error.Stuck;
        }
        return error.TooManyRounds;
    }

    fn secure(self: *Link) !connection.Security {
        const known = self.options.tls orelse return .cleartext;
        try self.tls_server.init(&self.server, self.server_random.context(), &known.server);
        try self.session.init(&.{
            .crypto = self.client_random.context(),
            .trust = known.trust,
            .start = if (known.server.is_direct) .direct else .request,
            .unix_seconds = known.unix_seconds,
            .memory = &self.handshake,
            .identity = known.identity,
        });
        return .{ .tls = &self.session };
    }

    fn login(self: *Link) connection.Login {
        if (self.options.token) |*token| return switch (token.form) {
            .oauth => .{ .oauth = .{ .token = &token.text, .demand = &self.demand } },
            .password => .{ .clear_text = &token.text },
        };
        const known = self.options.login orelse return .trust;
        self.exchange = .init(&.{
            .crypto = test_crypto.context(),
            .password = &self.options.login.?.password,
            .cache = &self.key_cache,
            .is_binding_required = known.is_binding_required,
            .iterations_min = known.iterations_min,
            .entropy = known.entropy,
        });
        if (known.end_point != null) self.exchange.bind(known.end_point);
        return .{ .scram = &self.exchange };
    }

    pub fn is_done(self: *const Link) bool {
        return self.has_started and self.ended == self.scenario.requests.len;
    }

    fn give_to_server(self: *Link, bytes: []const u8) !void {
        if (self.options.tls != null) return self.tls_server.receive(bytes, self.now_ns);
        self.server.receive(bytes, self.now_ns);
    }

    /// What the server has sent and the client has not got.
    fn waiting_bytes(self: *Link) usize {
        if (self.options.tls == null) return self.server.flushed_len;
        self.tls_server.flush();
        return self.tls_server.output_len;
    }

    fn take_from_server(self: *Link, buffer: []u8) []const u8 {
        return if (self.options.tls == null) self.server.take_output(buffer) else self.tls_server.take_output(buffer);
    }

    fn move_to_server(self: *Link) !bool {
        const has_report = self.sent_late > 0;
        self.report_sent(self.sent_late);
        const waiting = self.connection.send_buffer();
        const bytes = self.options.to_server.next(waiting);
        if (bytes.len > 0) try self.give_to_server(bytes);
        self.sent_late = if (self.options.is_sent_late) bytes.len else 0;
        self.report_sent(bytes.len - self.sent_late);
        if (self.options.to_server.is_at_end()) self.server.end_of_input(self.now_ns);
        return bytes.len > 0 or has_report;
    }

    fn report_sent(self: *Link, bytes: usize) void {
        if (bytes > 0) self.connection.sent(bytes);
    }

    pub fn move_to_client(self: *Link) bool {
        const buffer = self.connection.receive_buffer();
        const waiting = buffer[0..@min(self.waiting_bytes(), buffer.len)];
        const start = self.options.to_client.delivered;
        const bytes = self.take_from_server(buffer[0..self.options.to_client.next(waiting).len]);
        for (self.options.changes) |change| {
            if (change.at >= start and change.at < start + bytes.len) buffer[change.at - start] ^= change.with;
        }
        if (bytes.len > 0) self.connection.received(bytes.len);
        const is_server_gone = self.server.phase == .ended and self.waiting_bytes() == 0 and !self.options.is_held_open;
        if (is_server_gone or self.options.to_client.is_at_end()) self.connection.end_of_stream();
        return bytes.len > 0;
    }

    pub fn take_events(self: *Link) !bool {
        var has_event = self.connection.is_deriving();
        if (has_event) self.connection.derive();
        // An event takes a byte of the stream at least, or it ends a request.
        for (0..limits.rounds_max) |_| {
            const event = self.connection.next() orelse break;
            has_event = true;
            try testing.expectEqual(null, self.closed);
            switch (event.*) {
                .started => self.has_started = true,
                .rows => |rows| try self.take_rows(rows),
                .copy_writable => |writer| try self.give_data(writer),
                .copy_data => |reader| try self.take_data(reader),
                .notification => |*notification| {
                    try testing.expectEqualDeep(fixtures.notification, notification.*);
                    try testing.expect(self.has_started);
                    // The socket writes nothing over it.
                    try testing.expectEqual(0, self.connection.receive_buffer().len);
                    self.notifications += 1;
                },
                .notice => |*notice| try self.take_notice(notice),
                .replicating, .change => return error.UnexpectedEvent,
                .part_ended => |ended| try self.take_part_end(&ended),
                .ended => |ended| try self.take_end(&ended),
                .closed => |closed| {
                    self.closed = closed.cause;
                    self.tls_failure = closed.tls;
                    self.closed_by = if (closed.server) |server| server.sqlstate else null;
                },
            }
        }
        if (self.has_started) self.submit_next();
        return has_event;
    }

    fn take_notice(self: *Link, notice: *const connection.Notice) !void {
        try testing.expect(self.options.hears_notices);
        const is_changed = self.options.changes.len > 0;
        try testing.expect(is_changed or (notice.severity == .warning and notice.message.len > 0));
        // The socket writes nothing over it.
        try testing.expectEqual(0, self.connection.receive_buffer().len);
        self.notices += 1;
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

    fn take_data(self: *Link, reader: connection.CopyReader) !void {
        try testing.expect(self.ended < self.submitted);
        try testing.expectEqual(0, self.connection.receive_buffer().len);
        var left = reader;
        for (0..reader.internal.messages.len) |_| {
            _ = left.next() orelse break;
            self.rows_seen += 1;
        }
    }

    /// What the program gives to the COPY that is the request at `index`.
    fn given_to(self: *const Link, index: usize) ?*const copy_fixtures.Given {
        for (self.scenario.given) |*given| {
            if (given.request == index) return given;
        }
        return null;
    }

    fn give_data(self: *Link, writer: *connection.CopyWriter) !void {
        // Nothing that the program gave before still waits.
        try testing.expect(self.connection.output.is_empty());
        try testing.expect(!self.has_no_writer);
        self.has_seen_writer = !self.has_seen_writer;
        self.has_no_writer = self.options.is_data_late and self.has_seen_writer;
        if (self.has_no_writer) return;
        const given = self.given_to(self.ended) orelse return error.UnexpectedWriter;
        if (given.rows.len > 0) {
            for (given.rows[self.given..]) |*row| {
                if (!try copy_fixtures.put(writer, &self.scenario.requests[self.ended], row)) break;
                self.given += 1;
            }
            if (self.given < given.rows.len) return;
        } else {
            self.given += try writer.write(given.bytes[self.given..]);
            if (self.given < given.bytes.len) return;
        }
        if (given.end == .finish) return writer.finish();
        self.connection.refuse_data();
        try testing.expectError(error.DataEnded, writer.write("more"));
    }

    fn take_part_end(self: *Link, ended: *const connection.PartEnded) !void {
        try testing.expect(self.scenario.requests[self.ended].is_bundle);
        try testing.expectEqual(self.part_count, ended.part);
        self.parts[self.part_count] = ended.cause;
        self.part_count += 1;
        self.parts_warned += @intFromBool(ended.warning != null);
    }

    fn take_end(self: *Link, ended: *const connection.Ended) !void {
        try testing.expect(self.ended < self.submitted);
        try testing.expectEqual(&self.scenario.requests[self.ended], ended.request);
        self.results[self.ended] = .{
            .cause = ended.cause,
            .outcome = ended.outcome,
            .rows = ended.rows,
            .rows_seen = self.rows_seen,
            .parts = self.parts,
            .part_count = self.part_count,
            .parts_warned = self.parts_warned,
            .part = if (ended.request.is_bundle and ended.cause != null) ended.part else 0,
            .sqlstate = if (ended.server) |server| server.sqlstate else null,
            .warning = if (ended.warning) |warning| warning.sqlstate else null,
        };
        self.ended += 1;
        self.rows_seen = 0;
        self.given = 0;
        self.has_seen_writer = false;
        self.has_no_writer = false;
        self.parts = @splat(null);
        self.part_count = 0;
        self.parts_warned = 0;
    }

    /// Whether the request can go out behind the one before it: they share a transaction, or one reads the position.
    fn follows(self: *const Link, index: usize) bool {
        if (!self.options.is_pipelined or index == 0) return false;
        const request = &self.scenario.requests[index];
        const last = &self.scenario.requests[index - 1];
        if (request.is_in_transaction) return request.begin == null;
        return request.reads_position != last.reads_position;
    }

    /// Submits what the connection can take: one request, or those that follow it too.
    fn submit_next(self: *Link) void {
        for (self.submitted..self.scenario.requests.len) |index| {
            const request = &self.scenario.requests[index];
            if (self.connection.phase != .ready) return;
            if (!self.connection.is_idle() and !self.follows(index)) return;
            if (self.options.spoils_before == index) self.connection.spoil();
            self.connection.submit(request);
            self.submitted += 1;
            if (self.given_to(index)) |given| if (given.end == .stop_early) self.connection.refuse_data();
        }
    }

    /// Nothing moves, so the server waits for the time or for a cancel. Returns whether that was so.
    fn pass_time(self: *Link) bool {
        if (self.connection.copy_writer.internal.phase == .paused) {
            self.has_no_writer = false;
            self.connection.copy_writer.internal.go_on();
            return true;
        }
        const until_ns = self.server.deadline() orelse return false;
        if (self.scenario.cancels) {
            self.server.cancel(self.now_ns);
        } else {
            self.now_ns = until_ns;
            self.server.turn(self.now_ns);
        }
        return true;
    }

    /// The program closes the connection, unless it closed by itself. The server hears that when the stream still
    /// goes there.
    fn say_goodbye(self: *Link) !void {
        if (self.closed == null) {
            self.connection.close(.closed);
            const event = self.connection.next() orelse return error.Stuck;
            try testing.expectEqual(.closed, event.closed.cause);
        }
        const bytes = self.options.to_server.next(self.connection.send_buffer());
        self.connection.sent(bytes.len);
        if (bytes.len > 0) try self.give_to_server(bytes);
        try testing.expectEqual(null, self.connection.next());
        // No key of the session is left.
        if (self.options.tls != null) try testing.expectEqual(.closed, self.session.client.state());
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
                .copy => |copy| copy.sql,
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

/// Two runs come to the same results.
pub fn expect_same(expected: *const Link, actual: *const Link) !void {
    try testing.expectEqual(expected.ended, actual.ended);
    try testing.expectEqual(expected.closed, actual.closed);
    try testing.expectEqualSlices(Result, expected.results[0..expected.ended], actual.results[0..actual.ended]);
    try testing.expectEqual(expected.database.committed, actual.database.committed);
    try testing.expectEqual(expected.notifications, actual.notifications);
    try testing.expectEqual(expected.notices, actual.notices);
}
