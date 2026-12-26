//! A client on a rotor loop, for the checks against real servers. Each call waits for its answer, because a check
//! does one thing at a time.
const std = @import("std");
const rotor = @import("rotor");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const statements = @import("statements.zig");

/// The longest time that a check waits for a request. The request of a server that starts again takes a while.
pub const request_timeout: std.Io.Duration = .fromSeconds(20);
pub const options: trompa_rotor.RequestOptions = .{ .timeout = request_timeout };
/// The longest wait of one tick, so that a check sees its own time pass.
const tick_ns: u64 = 10 * std.time.ns_per_ms;
/// More ticks than a request has time for.
const ticks_max: usize = 100_000;
/// A client that shows nothing for this long is stuck. It is longer than a request has.
const quiet_ns: u64 = 30 * std.time.ns_per_s;
const events_per_tick = 64;

pub fn Answer(comptime S: type) type {
    return struct { value: @FieldType(S.Row, "value"), server: trompa.ServerRole };
}

/// How a request ended. The slices of its error are valid until the next request.
pub const End = union(enum) {
    done: trompa.Done,
    failed: trompa.Failure,

    pub fn outcome(end: End) trompa.Outcome {
        return switch (end) {
            inline else => |found| found.outcome,
        };
    }
};

/// The second connection sees what the first one does. A request takes the first one that is free.
pub const Client = ClientOf(.{ .statements = &statements.all, .connections = 2, .listener = true, .requests = 8 });

/// The checks use clients of two sizes. What is long stands behind the struct, once for both.
pub fn ClientOf(comptime pool_options: trompa_rotor.ClientOptions) type {
    return struct {
        const Self = @This();

        io: std.Io,
        loop: *rotor.Loop,
        events: [events_per_tick]rotor.Event,
        /// The one of trompa.
        inner: trompa_rotor.Client(pool_options),

        /// Starts a client where it lies. The loop and what the configuration points to stay until `close`.
        pub fn open(self: *Self, io: std.Io, loop: *rotor.Loop, config: *const trompa.Config) !void {
            self.io = io;
            self.loop = loop;
            try self.inner.init(.{ .io = io, .loop = loop, .config = config.* });
        }

        /// Runs until each connection has a session. No request goes on.
        pub fn wait_for_sessions(self: *Self) !void {
            return find_sessions(self, &pool_options);
        }

        /// Stands for the sessions that the server has, once each connection has one. It changes when a session ends.
        pub fn sessions(self: *Self) !i64 {
            try self.wait_for_sessions();
            return self.read(statements.Sessions, .{});
        }

        pub fn close(self: *Self) !void {
            return run_until_closed(self);
        }

        pub fn now_ns(self: *const Self) u64 {
            return @intCast(std.Io.Clock.awake.now(self.io).nanoseconds);
        }

        pub fn submit(self: *Self, comptime S: type, parameters: S.Parameters) !trompa.Handle {
            return self.inner.submit(S, parameters, options);
        }

        pub fn submit_sql(self: *Self, sql: []const u8) !trompa.Handle {
            return self.inner.submit_dynamic(sql, &.{}, options);
        }

        /// Runs a statement whose text no program knows before, and expects that it commits.
        pub fn execute(self: *Self, sql: []const u8) !void {
            _ = try self.expect_done(try self.submit_sql(sql), .committed);
        }

        /// The same for statements that run together, as those of a file.
        pub fn execute_script(self: *Self, sql: []const u8) !void {
            _ = try self.expect_done(try self.inner.submit_script(sql, options), .committed);
        }

        /// One round of the loop.
        fn tick(self: *Self) !void {
            return run_once(self);
        }

        /// The next event. The loop runs until there is one.
        pub fn next(self: *Self) !trompa.Event {
            return run_until_event(self);
        }

        /// Runs the loop for this long. A request that ends in that time is an error.
        pub fn wait(self: *Self, wait_ns: u64) !void {
            return run_for(self, wait_ns);
        }

        /// The final event of a request. Rows that come before are dropped.
        pub fn end_of(self: *Self, handle: trompa.Handle) !End {
            return find_end(self, handle);
        }

        pub fn expect_done(self: *Self, handle: trompa.Handle, outcome: trompa.Outcome) !trompa.Done {
            return check_done(try self.end_of(handle), outcome);
        }

        pub fn expect_failure(self: *Self, handle: trompa.Handle, cause: trompa.Cause, outcome: trompa.Outcome) !trompa.Failure {
            return check_failure(try self.end_of(handle), cause, outcome);
        }

        pub fn expect_server_error(self: *Self, handle: trompa.Handle, sqlstate: trompa.SqlState) !*const trompa.ServerError {
            return check_server_error(try self.end_of(handle), sqlstate);
        }

        /// The only row of a statement with one column. The value lies in the statement's own type, without a slice.
        pub fn read(self: *Self, comptime S: type, parameters: S.Parameters) !@FieldType(S.Row, "value") {
            return (try self.read_from(S, parameters, options)).value;
        }

        /// The same, with the server that answered.
        pub fn read_from(self: *Self, comptime S: type, parameters: S.Parameters, request: trompa_rotor.RequestOptions) !Answer(S) {
            return read_row(S, self, try self.inner.submit(S, parameters, request));
        }

        /// Runs until the client cannot start a connection, and says why.
        pub fn connect_failure(self: *Self) !trompa.ConnectFailure {
            return find_connect_failure(self);
        }
    };
}

fn find_sessions(client: anytype, sizes: *const trompa_rotor.ClientOptions) !void {
    for (0..ticks_max) |_| {
        // The pool reads what the server says in this call.
        if (client.inner.take()) |_| return error.UnexpectedEvent;
        const status = client.inner.status();
        if (status.idle == sizes.connections and status.is_listener_ready == sizes.listener) return;
        try client.tick();
    }
    return error.Stuck;
}

fn run_until_closed(client: anytype) !void {
    client.inner.close();
    for (0..ticks_max) |_| {
        while (client.inner.take()) |_| {}
        if (client.inner.closed()) return;
        try client.tick();
    }
    return error.Stuck;
}

fn run_once(client: anytype) !void {
    client.loop.wait_until(client.inner.drive());
    const count = try client.loop.tick(&client.events, tick_ns);
    for (client.events[0..count]) |event| if (!client.inner.apply(event)) return error.UnexpectedEvent;
}

fn run_until_event(client: anytype) !trompa.Event {
    const end_ns = client.now_ns() + quiet_ns;
    for (0..ticks_max) |_| {
        if (client.inner.take()) |event| return event;
        if (client.now_ns() >= end_ns) return error.Stuck;
        try client.tick();
    }
    return error.Stuck;
}

fn run_for(client: anytype, wait_ns: u64) !void {
    const end_ns = client.now_ns() + wait_ns;
    for (0..ticks_max) |_| {
        if (client.inner.take()) |_| return error.EndedEarly;
        if (client.now_ns() >= end_ns) return;
        try client.tick();
    }
    return error.Stuck;
}

fn find_end(client: anytype, handle: trompa.Handle) !End {
    for (0..ticks_max) |_| {
        const event = try client.next();
        if (event.handle != handle) return error.OtherRequest;
        switch (event.kind) {
            .rows => {},
            .copy_writable, .copy_data, .listening, .notification, .credential_wanted, .replicating, .slot_made, .change => return error.UnexpectedEvent,
            .done => |done| return .{ .done = done },
            .failed => |failure| return .{ .failed = failure },
        }
    }
    return error.Stuck;
}

fn read_row(comptime S: type, client: anytype, handle: trompa.Handle) !Answer(S) {
    const first = try client.next();
    if (first.handle != handle) return error.OtherRequest;
    switch (first.kind) {
        .rows => |rows| {
            const row = try rows.next(S) orelse return error.NoRow;
            if (try rows.next(S) != null) return error.SecondRow;
            const done = try client.expect_done(handle, .committed);
            return .{ .value = row.value, .server = done.span.server.? };
        },
        .done, .copy_writable, .copy_data, .listening, .notification, .credential_wanted, .replicating, .slot_made, .change => return error.NoRow,
        .failed => |failure| print_failure(&failure),
    }
    return error.UnexpectedEnd;
}

fn find_connect_failure(client: anytype) !trompa.ConnectFailure {
    for (0..ticks_max) |_| {
        if (client.inner.status().last_failure) |failure| return failure;
        if (client.inner.status().idle > 0) return error.Connected;
        try client.tick();
    }
    return error.Stuck;
}

pub fn check_done(end: End, outcome: trompa.Outcome) !trompa.Done {
    switch (end) {
        .done => |done| {
            if (done.outcome == outcome) return done;
            std.debug.print("expected {t}, found {t}\n", .{ outcome, done.outcome });
        },
        .failed => |failure| print_failure(&failure),
    }
    return error.UnexpectedEnd;
}

pub fn check_failure(end: End, cause: trompa.Cause, outcome: trompa.Outcome) !trompa.Failure {
    switch (end) {
        .done => |done| std.debug.print("expected {t}, found done, {t}\n", .{ cause, done.outcome }),
        .failed => |failure| {
            if (failure.cause == cause and failure.outcome == outcome) return failure;
            std.debug.print("expected {t}, {t}\n", .{ cause, outcome });
            print_failure(&failure);
        },
    }
    return error.UnexpectedEnd;
}

/// Expects that the server refused the request with this code, and that nothing changed.
pub fn check_server_error(end: End, sqlstate: trompa.SqlState) !*const trompa.ServerError {
    const failure = try check_failure(end, .server, .not_committed);
    const server = failure.server orelse return error.NoServerError;
    if (server.sqlstate == sqlstate) return server;
    print_failure(&failure);
    return error.UnexpectedCode;
}

pub fn print_failure(failure: *const trompa.Failure) void {
    std.debug.print("found {t}, {t}", .{ failure.cause, failure.outcome });
    if (failure.server) |server| std.debug.print(": {s} {s}", .{ server.sqlstate.to_text(), server.message });
    std.debug.print("\n", .{});
}
