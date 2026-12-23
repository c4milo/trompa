//! A pool on a rotor loop, for the checks against real servers. Each call waits for its answer, because a check
//! does one thing at a time.
const std = @import("std");
const common = @import("common");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");
const statements = @import("statements.zig");

const connections_count = 2;

/// The second connection sees what the first one does. A request takes the first one that is free.
pub const Pool = trompa.Pool(.{ .statements = &statements.all, .connections = connections_count, .requests = 8 });
pub const Driver = trompa_rotor.Driver(Pool, .{});

/// The longest time that a check waits for a request. The request of a server that starts again takes a while.
pub const request_ns: u64 = 20 * std.time.ns_per_s;
/// The longest wait of one tick, so that a check sees its own time pass.
const tick_ns: u64 = 10 * std.time.ns_per_ms;
/// More ticks than a request has time for.
const ticks_max: usize = 100_000;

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

pub const Client = struct {
    host: *common.Host,
    pool: Pool,
    driver: Driver,

    /// Starts a pool where it lies. The host and the configuration stay until `close`.
    pub fn open(self: *Client, host: *common.Host, config: *const trompa.Config) !void {
        self.host = host;
        try self.pool.init(config, host.crypto);
        try self.driver.init(&self.pool, &host.loop);
    }

    /// Runs until each connection has a session.
    pub fn wait_for_sessions(self: *Client) !void {
        for (0..ticks_max) |_| {
            if (self.pool.status().idle == connections_count) return;
            try self.tick();
        }
        return error.Stuck;
    }

    pub fn close(self: *Client) !void {
        self.pool.close(self.now_ns());
        for (0..ticks_max) |_| {
            while (self.pool.take()) |_| {}
            if (self.pool.closed()) return;
            try self.tick();
        }
        return error.Stuck;
    }

    pub fn now_ns(self: *Client) u64 {
        return self.host.now().monotonic_ns;
    }

    pub fn options(self: *Client) trompa.RequestOptions {
        return .{ .deadline_ns = self.now_ns() + request_ns };
    }

    pub fn submit(self: *Client, comptime S: type, parameters: S.Parameters) !trompa.Handle {
        return self.pool.submit(S, parameters, &self.options(), self.now_ns());
    }

    pub fn submit_sql(self: *Client, sql: []const u8) !trompa.Handle {
        return self.pool.submit_dynamic(sql, &.{}, &self.options(), self.now_ns());
    }

    /// Runs a statement whose text no program knows before, and expects that it commits.
    pub fn execute(self: *Client, sql: []const u8) !void {
        _ = try self.expect_done(try self.submit_sql(sql), .committed);
    }

    /// One round of the loop.
    fn tick(self: *Client) !void {
        const host = self.host;
        self.driver.drive(host.now());
        host.loop.wait_until(self.driver.limit());
        const count = try host.loop.tick(&host.events, tick_ns);
        for (host.events[0..count]) |event| {
            if (!self.driver.apply(event, host.now())) return error.UnexpectedEvent;
        }
    }

    /// The next event. The pool runs until it has one.
    pub fn next(self: *Client) !trompa.Event {
        for (0..ticks_max) |_| {
            if (self.pool.take()) |event| return event;
            try self.tick();
        }
        return error.Stuck;
    }

    /// Runs the pool for this long. A request that ends in that time is an error.
    pub fn wait(self: *Client, wait_ns: u64) !void {
        const end_ns = self.now_ns() + wait_ns;
        for (0..ticks_max) |_| {
            if (self.pool.take()) |_| return error.EndedEarly;
            if (self.now_ns() >= end_ns) return;
            try self.tick();
        }
        return error.Stuck;
    }

    /// The final event of a request. Rows that come before are dropped.
    pub fn end_of(self: *Client, handle: trompa.Handle) !End {
        for (0..ticks_max) |_| {
            const event = try self.next();
            if (event.handle != handle) return error.OtherRequest;
            switch (event.kind) {
                .rows => {},
                .done => |done| return .{ .done = done },
                .failed => |failure| return .{ .failed = failure },
            }
        }
        return error.Stuck;
    }

    pub fn expect_done(self: *Client, handle: trompa.Handle, outcome: trompa.Outcome) !trompa.Done {
        switch (try self.end_of(handle)) {
            .done => |done| {
                if (done.outcome == outcome) return done;
                std.debug.print("expected {t}, found {t}\n", .{ outcome, done.outcome });
            },
            .failed => |failure| print_failure(&failure),
        }
        return error.UnexpectedEnd;
    }

    pub fn expect_failure(self: *Client, handle: trompa.Handle, cause: trompa.Cause, outcome: trompa.Outcome) !trompa.Failure {
        switch (try self.end_of(handle)) {
            .done => |done| std.debug.print("expected {t}, found done, {t}\n", .{ cause, done.outcome }),
            .failed => |failure| {
                if (failure.cause == cause and failure.outcome == outcome) return failure;
                std.debug.print("expected {t}, {t}\n", .{ cause, outcome });
                print_failure(&failure);
            },
        }
        return error.UnexpectedEnd;
    }

    /// Expects that the server refuses the request with this code, and that nothing changed.
    pub fn expect_server_error(self: *Client, handle: trompa.Handle, sqlstate: trompa.SqlState) !trompa.ServerError {
        const failure = try self.expect_failure(handle, .server, .not_committed);
        const server = failure.server orelse return error.NoServerError;
        if (server.sqlstate == sqlstate) return server;
        print_failure(&failure);
        return error.UnexpectedCode;
    }

    /// The only row of a statement with one column. The value lies in the statement's own type, without a slice.
    pub fn read(self: *Client, comptime S: type, parameters: S.Parameters) !@FieldType(S.Row, "value") {
        const handle = try self.submit(S, parameters);
        const first = try self.next();
        if (first.handle != handle) return error.OtherRequest;
        switch (first.kind) {
            .rows => |rows| {
                const row = try rows.next(S) orelse return error.NoRow;
                if (try rows.next(S) != null) return error.SecondRow;
                _ = try self.expect_done(handle, .committed);
                return row.value;
            },
            .done => return error.NoRow,
            .failed => |failure| print_failure(&failure),
        }
        return error.UnexpectedEnd;
    }

    /// Runs until the pool cannot start a connection, and says why.
    pub fn connect_failure(self: *Client) !trompa.ConnectFailure {
        for (0..ticks_max) |_| {
            if (self.pool.status().last_failure) |failure| return failure;
            if (self.pool.status().idle > 0) return error.Connected;
            try self.tick();
        }
        return error.Stuck;
    }
};

pub fn print_failure(failure: *const trompa.Failure) void {
    std.debug.print("found {t}, {t}", .{ failure.cause, failure.outcome });
    if (failure.server) |*server| std.debug.print(": {s} {s}", .{ server.sqlstate.to_text(), server.message });
    std.debug.print("\n", .{});
}
