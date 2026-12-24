//! trompa's side of the comparison with other libraries (docs/performance.md). bench/competitors/compare.py runs it:
//!
//!     trompa_client closed <one|batch|many|copy> <connections> <seconds>
//!     trompa_client serve <one|many> <connections> <descriptor>
//!
//! `closed` keeps every connection busy for the time, and prints what it did. `serve` runs one statement for each
//! request that comes from the load generator on the descriptor, and answers when it ends. The variables that the
//! examples read say where the server is.
const std = @import("std");
const common = @import("common");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const constants = @import("constants.zig");
const limits = @import("limits.zig");
const assert = std.debug.assert;

const Row = struct { id: i32, email: []const u8, name: []const u8, is_active: bool, created_at: trompa.Timestamp };
const One = trompa.Statement("SELECT id, email, name, is_active, created_at FROM bench_users WHERE id = $1", struct { id: i32 }, Row);
const Many = trompa.Statement("SELECT id, email, name, is_active, created_at FROM bench_users WHERE id >= $1 ORDER BY id LIMIT 100", struct { id: i32 }, Row);

/// Fills a table with rows of the program.
const Copied = trompa.Load("bench_copied", Row);

const RotorClient = trompa_rotor.Client(.{ .statements = &.{ One, Many }, .connections = limits.connections_max, .requests = limits.requests_max, .handshakes = limits.connections_max });

const Mode = enum { closed, serve };
const Work = enum {
    one,
    batch,
    many,
    copy,

    fn statements(work: Work) u32 {
        return if (work == .batch) limits.batch_statements_max else 1;
    }

    fn rows(work: Work) u32 {
        return switch (work) {
            .one, .batch => 1,
            .many => constants.many_rows,
            .copy => constants.copy_rows,
        };
    }
};

/// What a request must give, and what it has given so far.
const Request = struct {
    sequence: u32,
    /// The key of the first statement. Each later one of a batch has the next key.
    key: u32,
    rows: u32,
    sum: u64,

    fn read(request: *Request, rows: *trompa.Rows, comptime S: type) !void {
        while (try rows.next(S)) |row| {
            request.rows += 1;
            request.sum += sum_of(&row);
        }
    }

    /// Gives the rows of a load from the key on, as many as the send buffer takes now.
    fn write(request: *Request, writer: *trompa.CopyWriter) !void {
        while (request.rows < constants.copy_rows and try writer.put(Copied, users.rows[request.key + request.rows])) request.rows += 1;
        if (request.rows == constants.copy_rows) writer.finish();
    }
};

/// One request or one answer of the load generator.
const Message = extern struct { sequence: u32, key: u32 };

const Client = struct {
    io: std.Io,
    loop: rotor.Loop,
    events: [limits.events_per_tick_max]rotor.Event,
    settings: common.Settings,
    /// The one of trompa.
    inner: RotorClient,
    work: Work,
    /// The place of a request here is its token.
    requests: [limits.requests_max]Request,
    free: [limits.requests_max]u32,
    free_count: usize,
    completed: u64,

    fn init(client: *Client, process: std.process.Init, work: Work) !void {
        client.work = work;
        client.completed = 0;
        client.free_count = client.free.len;
        for (&client.free, 0..) |*place, index| place.* = @intCast(index);
        client.io = process.io;
        try common.start_loop(&client.loop, process);
        try client.settings.read(process);
        try client.inner.init(.{ .io = client.io, .loop = &client.loop, .config = client.settings.config });
        try client.open();
    }

    fn open(client: *Client) !void {
        const end_ns = client.now_ns() + constants.open_ns_max;
        for (0..limits.ticks_max) |_| {
            // `drive` reads what the last tick brought, so the status is of now after it.
            client.loop.wait_until(client.inner.drive());
            if (client.inner.status().idle == limits.connections_max) return;
            if (client.now_ns() > end_ns) break;
            const count = try client.loop.tick(&client.events, constants.open_tick_ns);
            for (client.events[0..count]) |event| if (!client.inner.apply(event)) return error.UnexpectedEvent;
        }
        client.print_status();
        return error.NoConnection;
    }

    /// Says what stopped the connections, for the log of a run.
    fn print_status(client: *const Client) void {
        const status = client.inner.status();
        std.debug.print("{d} of {d} connections are open, and {d} start, on {t}\n", .{ status.idle, limits.connections_max, status.starting, rotor.backend() });
        const failure = status.last_failure orelse return;
        const text = if (failure.server) |server_error| server_error.message else "";
        std.debug.print("the last failure: {t} {s}\n", .{ failure.cause, text });
    }

    /// One round of the loop. The caller gives each event to its owner.
    fn tick(client: *Client) ![]const rotor.Event {
        client.loop.wait_until(client.inner.drive());
        return client.events[0..try client.loop.tick(&client.events, rotor.constants.wait_ns_max)];
    }

    fn now_ns(client: *const Client) u64 {
        return @intCast(std.Io.Clock.awake.now(client.io).nanoseconds);
    }

    fn submit(client: *Client, sequence: u32, key: u32) !void {
        client.free_count -= 1;
        const place = client.free[client.free_count];
        client.requests[place] = .{ .sequence = sequence, .key = key, .rows = 0, .sum = 0 };
        const options: trompa_rotor.RequestOptions = .{ .token = place, .timeout = constants.request_timeout };
        _ = switch (client.work) {
            .one => try client.inner.submit(One, .{ .id = @intCast(key) }, options),
            .many => try client.inner.submit(Many, .{ .id = @intCast(key) }, options),
            .batch => try client.submit_batch(key, options),
            .copy => try client.inner.submit_load(Copied, .{ .token = place, .timeout = constants.request_timeout }),
        };
    }

    fn submit_batch(client: *Client, key: u32, options: trompa_rotor.RequestOptions) !trompa.Handle {
        return client.inner.submit_batch(.{
            .{ One, id_of(key, 0) },  .{ One, id_of(key, 1) },  .{ One, id_of(key, 2) },  .{ One, id_of(key, 3) },
            .{ One, id_of(key, 4) },  .{ One, id_of(key, 5) },  .{ One, id_of(key, 6) },  .{ One, id_of(key, 7) },
            .{ One, id_of(key, 8) },  .{ One, id_of(key, 9) },  .{ One, id_of(key, 10) }, .{ One, id_of(key, 11) },
            .{ One, id_of(key, 12) }, .{ One, id_of(key, 13) }, .{ One, id_of(key, 14) }, .{ One, id_of(key, 15) },
        }, options);
    }

    /// Takes the next request that ended, or returns null when there are no more events.
    fn take(client: *Client) !?Message {
        while (client.inner.take()) |event| {
            const request = &client.requests[@intCast(event.token)];
            switch (event.kind) {
                .rows => |rows| if (client.work == .many) try request.read(rows, Many) else try request.read(rows, One),
                .copy_writable => |writer| try request.write(writer),
                .done => |done| return try client.end(@intCast(event.token), done.rows_affected),
                .failed => |failure| {
                    std.debug.print("failed: {t}, {t}\n", .{ failure.cause, failure.outcome });
                    return error.RequestFailed;
                },
                .copy_data, .listening, .notification, .credential_wanted, .replicating, .change => unreachable,
            }
        }
        return null;
    }

    /// Checks what the request gave, and frees its place.
    fn end(client: *Client, place: u32, rows_affected: u64) !Message {
        const request = client.requests[place];
        const rows = client.work.statements() * client.work.rows();
        const is_right = if (client.work == .copy) rows_affected == rows else request.sum == expected_sum(request.key, rows);
        if (request.rows != rows or !is_right) return error.WrongRows;
        client.free[client.free_count] = place;
        client.free_count += 1;
        client.completed += client.work.statements();
        return .{ .sequence = request.sequence, .key = request.key };
    }
};

fn id_of(key: u32, index: u32) One.Parameters {
    assert(index < limits.batch_statements_max);
    return .{ .id = @intCast(key + index) };
}

fn sum_of(row: *const Row) u64 {
    const seconds = @divExact(row.created_at.unix_microseconds, std.time.us_per_s) - constants.first_second;
    return @as(u64, @intCast(row.id)) + row.email.len + row.name.len + @intFromBool(row.is_active) + @as(u64, @intCast(seconds));
}

/// What the rows from `key` on add up to: compare.py makes them so that each row is known from its key.
fn expected_sum(key: u32, rows: u32) u64 {
    var sum: u64 = 0;
    for (key..key + rows) |id| sum += 2 * id + constants.text_bytes + @intFromBool(id % 2 == 0);
    return sum;
}

/// The keys that the requests of the closed mode ask for, one after another.
const Keys = struct {
    count: u32 = 0,

    fn next(keys: *Keys) u32 {
        keys.count +%= 1;
        return keys.count *% constants.key_step % constants.keys + 1;
    }
};

/// The rows that the loads take, made before the work starts. The place of a row is its key.
const Users = struct {
    rows: [constants.keys + constants.copy_rows + 1]Row,
    emails: [constants.keys + constants.copy_rows + 1][constants.email_bytes]u8,
    names: [constants.keys + constants.copy_rows + 1][constants.name_bytes]u8,

    fn make(self: *Users) !void {
        for (&self.rows, &self.emails, &self.names, 0..) |*row, *email, *name, id| row.* = .{
            .id = @intCast(id),
            .email = try std.fmt.bufPrint(email, "user{d:0>6}@example.com", .{id}),
            .name = try std.fmt.bufPrint(name, "Name {d:0>6}", .{id}),
            .is_active = id % 2 == 0,
            .created_at = .{ .unix_microseconds = (constants.first_second + @as(i64, @intCast(id))) * std.time.us_per_s },
        };
    }
};

var users: Users = undefined;
var client_memory: Client = undefined;
var server: Server = undefined;

pub fn main(init: std.process.Init) !void {
    var arguments = init.minimal.args.iterate();
    _ = arguments.next();
    const mode = std.meta.stringToEnum(Mode, arguments.next() orelse return error.NoMode) orelse return error.UnknownMode;
    const work = std.meta.stringToEnum(Work, arguments.next() orelse return error.NoWork) orelse return error.UnknownWork;
    if (try number(&arguments) != limits.connections_max) return error.UnknownConnections;
    const last = try number(&arguments);

    if (work == .copy) try users.make();
    try client_memory.init(init, work);
    switch (mode) {
        .closed => try run_closed(&client_memory, last),
        .serve => try server.run(&client_memory, @intCast(last)),
    }
}

fn number(arguments: *std.process.Args.Iterator) !u32 {
    return std.fmt.parseInt(u32, arguments.next() orelse return error.MissingArgument, 10);
}

const Mark = struct {
    completed: u64,
    wall_ns: u64,
    cpu_us: i64,

    fn of(client: *Client) Mark {
        const usage = std.posix.getrusage(std.posix.rusage.SELF);
        const seconds = usage.utime.sec + usage.stime.sec;
        return .{
            .completed = client.completed,
            .wall_ns = client.now_ns(),
            .cpu_us = seconds * std.time.us_per_s + usage.utime.usec + usage.stime.usec,
        };
    }
};

/// Runs for a second first, so that each connection has its statements and its plans. Then it measures.
fn run_closed(client: *Client, seconds: u32) !void {
    var keys: Keys = .{};
    for (0..limits.connections_max) |_| try client.submit(0, keys.next());
    try keep_busy(client, &keys, std.time.ns_per_s);
    const start = Mark.of(client);
    try keep_busy(client, &keys, seconds * @as(u64, std.time.ns_per_s));
    const end = Mark.of(client);

    var buffer: [limits.line_bytes_max]u8 = undefined;
    const line = try std.fmt.bufPrint(&buffer, "{{\"statements\": {d}, \"wall_ns\": {d}, \"cpu_us\": {d}, \"backend\": \"{t}\"}}\n", .{
        end.completed - start.completed, end.wall_ns - start.wall_ns, end.cpu_us - start.cpu_us, rotor.backend(),
    });
    try std.Io.File.stdout().writeStreamingAll(client.io, line);
}

fn keep_busy(client: *Client, keys: *Keys, duration_ns: u64) !void {
    const end_ns = client.now_ns() + duration_ns;
    while (client.now_ns() < end_ns) {
        while (try client.take()) |_| try client.submit(0, keys.next());
        for (try client.tick()) |event| if (!client.inner.apply(event)) return error.UnexpectedEvent;
    }
}

/// Answers the load generator.
const Server = struct {
    client: *Client,
    descriptor: rotor.Descriptor,
    input: [limits.requests_max]Message,
    output: [2 * limits.requests_max]Message,
    /// The answers in `output`, of which the loop sends the first `sending`.
    waiting: usize,
    sending: usize,
    has_ended: bool,

    const Kind = enum(u64) { receive = 1, send = 2 };

    fn run(self: *Server, client: *Client, descriptor: rotor.Descriptor) !void {
        self.* = .{ .client = client, .descriptor = descriptor, .input = undefined, .output = undefined, .waiting = 1, .sending = 0, .has_ended = false };
        // The first message says that the program is ready.
        self.output[0] = .{ .sequence = 0, .key = 0 };
        try self.receive();
        // The load generator ends the program: it closes its end.
        while (!self.has_ended) {
            while (try client.take()) |answer| {
                self.output[self.waiting] = answer;
                self.waiting += 1;
            }
            try self.send();
            for (try client.tick()) |event| if (!client.inner.apply(event)) try self.apply(event);
        }
    }

    fn receive(self: *Server) !void {
        const operation: rotor.Operation = .receive(@intFromEnum(Kind.receive), self.descriptor, std.mem.sliceAsBytes(&self.input));
        if (self.client.loop.submit(&.{operation}, &.{}) != 1) return error.LoopFull;
    }

    fn send(self: *Server) !void {
        if (self.sending > 0 or self.waiting == 0) return;
        self.sending = self.waiting;
        const operation: rotor.Operation = .send(@intFromEnum(Kind.send), self.descriptor, std.mem.sliceAsBytes(self.output[0..self.sending]));
        if (self.client.loop.submit(&.{operation}, &.{}) != 1) return error.LoopFull;
    }

    fn apply(self: *Server, event: rotor.Event) !void {
        const bytes: usize = @intCast(try event.outcome());
        assert(bytes % @sizeOf(Message) == 0);
        const count = bytes / @sizeOf(Message);
        switch (@as(Kind, @enumFromInt(event.user_data))) {
            .send => {
                assert(count == self.sending);
                self.waiting -= count;
                self.sending = 0;
                @memmove(self.output[0..self.waiting], self.output[count..][0..self.waiting]);
            },
            .receive => {
                self.has_ended = count == 0;
                for (self.input[0..count]) |request| try self.client.submit(request.sequence, request.key);
                if (!self.has_ended) try self.receive();
            },
        }
    }
};
