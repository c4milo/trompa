//! The pool of a random program, with connections to replicas or without them. The two have different sizes, and a program
//! uses both in one way.
const pool_module = @import("pool");
const fixtures = @import("fixtures.zig");
const BeginOptions = pool_module.BeginOptions;
const CopyOptions = pool_module.CopyOptions;
const Handle = pool_module.Handle;
const State = @FieldType(@FieldType(pool_module.Pool(fixtures.random), "internal"), "state");
const RequestOptions = pool_module.RequestOptions;
const SubmitError = pool_module.SubmitError;
const Transaction = pool_module.Transaction;

pub const RandomPool = union(enum) {
    without_replicas: pool_module.Pool(fixtures.random),
    with_replicas: pool_module.Pool(fixtures.random_with_replicas),

    /// The most connections of the two that log in or carry a cancel at one time.
    pub const handshakes_max: usize = handshakes_of(fixtures.random_with_replicas);

    fn handshakes_of(options: pool_module.Options) usize {
        return options.connections + options.replica_connections + options.cancels + @intFromBool(options.replicated.len > 0);
    }

    pub fn state(self: *RandomPool) *State {
        switch (self.*) {
            inline else => |*pool| return &pool.internal.state,
        }
    }

    pub fn sizes(self: *const RandomPool) pool_module.Options {
        return switch (self.*) {
            .without_replicas => comptime fixtures.random,
            .with_replicas => comptime fixtures.random_with_replicas,
        };
    }

    pub fn init(self: *RandomPool, config: *const pool_module.Config, crypto: anytype) pool_module.InitError!void {
        switch (self.*) {
            inline else => |*pool| return pool.init(config, crypto),
        }
    }

    pub fn submit(self: *RandomPool, comptime S: type, parameters: S.Parameters, options: *const RequestOptions, now_ns: u64) SubmitError!Handle {
        switch (self.*) {
            inline else => |*pool| return pool.submit(S, parameters, options, now_ns),
        }
    }

    pub fn submit_dynamic(self: *RandomPool, sql: []const u8, values: []const @import("value").Value, options: *const RequestOptions, now_ns: u64) SubmitError!Handle {
        switch (self.*) {
            inline else => |*pool| return pool.submit_dynamic(sql, values, options, now_ns),
        }
    }

    pub fn submit_batch(self: *RandomPool, batch: anytype, options: *const RequestOptions, now_ns: u64) SubmitError!Handle {
        switch (self.*) {
            inline else => |*pool| return pool.submit_batch(batch, options, now_ns),
        }
    }

    pub fn submit_script(self: *RandomPool, sql: []const u8, options: *const RequestOptions, now_ns: u64) SubmitError!Handle {
        switch (self.*) {
            inline else => |*pool| return pool.submit_script(sql, options, now_ns),
        }
    }

    pub fn submit_load(self: *RandomPool, comptime S: type, options: *const CopyOptions, now_ns: u64) SubmitError!Handle {
        switch (self.*) {
            inline else => |*pool| return pool.submit_load(S, options, now_ns),
        }
    }

    pub fn submit_copy(self: *RandomPool, sql: []const u8, options: *const CopyOptions, now_ns: u64) SubmitError!Handle {
        switch (self.*) {
            inline else => |*pool| return pool.submit_copy(sql, options, now_ns),
        }
    }

    pub fn listen(self: *RandomPool, channel: []const u8, options: *const pool_module.ListenOptions, now_ns: u64) pool_module.ListenError!Handle {
        switch (self.*) {
            inline else => |*pool| return pool.listen(channel, options, now_ns),
        }
    }

    pub fn replicate(self: *RandomPool, options: *const pool_module.ReplicateOptions, now_ns: u64) pool_module.ReplicateError!Handle {
        switch (self.*) {
            inline else => |*pool| return pool.replicate(options, now_ns),
        }
    }

    pub fn confirm(self: *RandomPool, handle: Handle, position: pool_module.Position) error{UnknownPosition}!void {
        switch (self.*) {
            inline else => |*pool| return pool.confirm(handle, position),
        }
    }

    pub fn begin(self: *RandomPool, options: *const BeginOptions, now_ns: u64) SubmitError!Transaction {
        switch (self.*) {
            inline else => |*pool| return pool.begin(options, now_ns),
        }
    }

    pub fn begin_in(self: *RandomPool, transaction: Transaction, now_ns: u64) SubmitError!Transaction {
        switch (self.*) {
            inline else => |*pool| return pool.begin_in(transaction, now_ns),
        }
    }

    pub fn submit_in(self: *RandomPool, transaction: Transaction, comptime S: type, parameters: S.Parameters, options: *const RequestOptions, now_ns: u64) SubmitError!Handle {
        switch (self.*) {
            inline else => |*pool| return pool.submit_in(transaction, S, parameters, options, now_ns),
        }
    }

    pub fn commit(self: *RandomPool, transaction: Transaction, options: *const RequestOptions, now_ns: u64) !Handle {
        switch (self.*) {
            inline else => |*pool| return pool.commit(transaction, options, now_ns),
        }
    }

    pub fn rollback(self: *RandomPool, transaction: Transaction, options: *const RequestOptions, now_ns: u64) !Handle {
        switch (self.*) {
            inline else => |*pool| return pool.rollback(transaction, options, now_ns),
        }
    }

    pub fn abandon(self: *RandomPool, transaction: Transaction, now_ns: u64) void {
        switch (self.*) {
            inline else => |*pool| pool.abandon(transaction, now_ns),
        }
    }

    pub fn cancel(self: *RandomPool, handle: Handle, now_ns: u64) bool {
        switch (self.*) {
            inline else => |*pool| return pool.cancel(handle, now_ns),
        }
    }

    pub fn more(self: *RandomPool, handle: Handle) bool {
        switch (self.*) {
            inline else => |*pool| return pool.more(handle),
        }
    }

    pub fn take(self: *RandomPool) ?pool_module.Event {
        switch (self.*) {
            inline else => |*pool| return pool.take(),
        }
    }

    pub fn take_log(self: *RandomPool) ?pool_module.LogEntry {
        switch (self.*) {
            inline else => |*pool| return pool.take_log(),
        }
    }

    pub fn set_password(self: *RandomPool, password: []const u8) pool_module.PasswordError!void {
        switch (self.*) {
            inline else => |*pool| return pool.set_password(password),
        }
    }

    pub fn set_token(self: *RandomPool, token: []const u8, valid_until_ns: ?u64) pool_module.TokenError!void {
        switch (self.*) {
            inline else => |*pool| return pool.set_token(token, valid_until_ns),
        }
    }

    pub fn status(self: *const RandomPool) pool_module.Status {
        switch (self.*) {
            inline else => |*pool| return pool.status(),
        }
    }

    pub fn close(self: *RandomPool, now_ns: u64) void {
        switch (self.*) {
            inline else => |*pool| pool.close(now_ns),
        }
    }

    pub fn closed(self: *const RandomPool) bool {
        switch (self.*) {
            inline else => |*pool| return pool.closed(),
        }
    }

    pub fn turn(self: *RandomPool, now: pool_module.Now, operations: []pool_module.Operation) usize {
        switch (self.*) {
            inline else => |*pool| return pool.turn(now, operations),
        }
    }

    pub fn complete(self: *RandomPool, id: pool_module.OperationId, result: *const pool_module.Result, now: pool_module.Now) void {
        switch (self.*) {
            inline else => |*pool| pool.complete(id, result, now),
        }
    }

    pub fn deadline(self: *const RandomPool) ?u64 {
        switch (self.*) {
            inline else => |*pool| return pool.deadline(),
        }
    }
};

/// The same pool, but each turn looks at each connection. What a program receives must not depend on that.
pub const ThoroughPool = struct {
    pool: *RandomPool,

    pub fn turn(self: *ThoroughPool, now: pool_module.Now, operations: []pool_module.Operation) usize {
        self.pool.state().connections.change_all();
        return self.pool.turn(now, operations);
    }

    pub fn complete(self: *ThoroughPool, id: pool_module.OperationId, result: *const pool_module.Result, now: pool_module.Now) void {
        self.pool.complete(id, result, now);
    }

    pub fn deadline(self: *const ThoroughPool) ?u64 {
        return self.pool.deadline();
    }
};
