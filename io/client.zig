//! A pool of connections with all that runs it on a rotor loop (docs/design.md §4): the driver, the clock, the random
//! bytes, and the addresses of the server's name.
//!
//! The program owns the loop. When the loop has nothing else, `wait` runs it and gives the next event. When other parts
//! of the program use the loop too, each round is:
//!
//! 1. give `drive` to the loop's `wait_until`, and tick,
//! 2. give each event to `apply`, which returns false for an event of another part,
//! 3. take the events of the client.
//!
//! With the option `.reactor = .attached`, the client joins a rotor reactor of the program. It takes its own events, and it
//! makes a task of the program run when the program can have an event. The program ticks its reactor and does no other thing
//! for the client.
const std = @import("std");
const assert = std.debug.assert;
const cocuyo = @import("cocuyo");
const cocuyo_rotor = @import("cocuyo_rotor");
const rotor = @import("rotor");
const stdx = @import("stdx");
const trompa = @import("trompa");
const client_options = @import("client_options.zig");
const client_resolver = @import("client_resolver.zig");
const constants = @import("constants.zig");
const Driver = @import("driver.zig").Driver;
const known_names = @import("known_names.zig");
const limits = @import("limits.zig");
const driver_reactor = @import("driver_reactor.zig");
const Random = std.Random.DefaultCsprng;

pub const InitOptions = struct {
    /// The clock, the random bytes and the files `/etc/hosts` and `/etc/resolv.conf` come from here.
    io: std.Io,
    /// It has space for `Client.loop_operations`, and it outlives the client.
    loop: *rotor.Loop,
    config: trompa.Config,
    /// What finds the address of a name. When there is none here, the client reads `/etc/resolv.conf`.
    name_servers: []const NameServer = &.{},
};

/// The same for an attached client.
pub const AttachedInitOptions = struct {
    io: std.Io,
    /// What `Reactor.shared()` gives. The reactor has ticked once, it takes `loop_operations` more operations for the client,
    /// and it outlives the client.
    loop: *rotor.SharedLoop,
    /// The scheduling group that the client's work and `task` run in.
    group: rotor.SchedulingGroup,
    /// A task of the program, which calls `take` until it gives null. It runs when an event is there, and it does not move
    /// until the client has `closed`.
    task: *rotor.Task,
    config: trompa.Config,
    name_servers: []const NameServer = &.{},
};

pub const NameServer = struct { address: trompa.Address, port: u16 = constants.name_server_port };

pub const ClientOptions = client_options.ClientOptions;
pub const RequestOptions = client_options.RequestOptions;
pub const CopyOptions = client_options.CopyOptions;
pub const BeginOptions = client_options.BeginOptions;
pub const MakeSlotOptions = client_options.MakeSlotOptions;
const deadline = client_options.deadline;

pub const TokenOptions = struct {
    /// When it has passed, the client asks for another token at the next login. The connections that it has go on. With
    /// null, it keeps the token until the server refuses it.
    valid_for: ?std.Io.Duration = null,
};

pub const InitError = trompa.InitError || std.Io.RandomSecureError || known_names.ReadError || cocuyo_rotor.InitError || error{
    /// More of them than `cocuyo.limits.servers_max`.
    TooManyNameServers,
};

pub const WaitError = rotor.Loop.TickError || error{
    /// The loop has an operation of another part of the program. Such a program calls `drive` and `apply`.
    EventOfAnotherPart,
};

/// A pool with these options. With `.reactor = .attached`, it is on a rotor reactor that other libraries use too, and it has no
/// `wait`, `finish`, `drive` and `apply`. It does not move after `init`, and `init` needs no other memory.
pub fn Client(comptime options: ClientOptions) type {
    return ClientWithTag(options, constants.tag_default);
}

/// A client that marks its operations with `tag` in the high half of their `user_data`. Two clients on one loop have
/// two tags, and no other part of the program has one of them. Two on one reactor need no tags.
pub fn ClientWithTag(comptime options: ClientOptions, comptime tag: u16) type {
    const kind = options.reactor;
    const Pool = trompa.Pool(client_options.pool_options(options));
    const Resolver = cocuyo_rotor.Resolver(.{
        .lookups = limits.questions_per_name_max * Pool.sockets_max,
        .tag = tag,
        .group_buffers = limits.datagram_buffers_max,
        .tcp_group_buffers = limits.stream_buffers_max,
        .reactor = if (kind == .hosted) .hosted else .attached,
    });
    const PoolDriver = Driver(Pool, .{ .Resolver = Resolver, .tag = tag, .reactor = kind });
    return struct {
        const Self = @This();

        /// For trompa alone.
        internal: Internal(Pool, Resolver, PoolDriver, kind),

        /// The most operations that the client has in the loop.
        pub const loop_operations: u32 = PoolDriver.loop_operations + Resolver.loop_operations;

        /// Starts where it lies, on the thread of the loop. The connections start with the first `wait` or `drive`. On
        /// arm64, it sets the thread's data-independent timing (PSTATE.DIT) and leaves it on, because TLS needs it for
        /// AES. When this fails, the client needs no end. After `SocketFailed` and `ReceiveFailed`, the loop can still
        /// hold a part of it, so the program ends the loop or the reactor before it uses the client's memory again.
        pub fn init(self: *Self, init_options: if (kind == .hosted) InitOptions else AttachedInitOptions) (InitError || driver_reactor.StartError(kind))!void {
            return start(&self.internal, &init_options);
        }

        /// Runs a statement of the client's options.
        pub fn submit(self: *Self, comptime S: type, parameters: S.Parameters, request: RequestOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.submit(S, parameters, &request.at(now_ns), now_ns);
        }

        /// Runs SQL that is known only at run time. The connection does not keep it prepared.
        pub fn submit_dynamic(self: *Self, sql: []const u8, values: []const trompa.Value, request: RequestOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.submit_dynamic(sql, values, &request.at(now_ns), now_ns);
        }

        /// Runs several statements in one round trip. They commit together or not at all. `batch` is a tuple with a
        /// pair for each one: the statement, and its parameters.
        pub fn submit_batch(self: *Self, batch: anytype, request: RequestOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.submit_batch(batch, &request.at(now_ns), now_ns);
        }

        /// Runs a text of several statements with no parameters, as for a migration. It gives no rows.
        pub fn submit_script(self: *Self, sql: []const u8, request: RequestOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.submit_script(sql, &request.at(now_ns), now_ns);
        }

        /// Fills a table with rows that the program gives. `S` is a `trompa.Load`. A `copy_writable` event says
        /// when the send buffer of the connection has free space for rows.
        pub fn submit_load(self: *Self, comptime S: type, copy: CopyOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.submit_load(S, &copy.at(now_ns), now_ns);
        }

        /// Runs a COPY of the program's own text, `FROM STDIN` or `TO STDOUT`, in each format that the server has. A
        /// `copy_writable` event says when the send buffer has free space, and a `copy_data` event has data of the server.
        pub fn submit_copy(self: *Self, sql: []const u8, copy: CopyOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.submit_copy(sql, &copy.at(now_ns), now_ns);
        }

        /// Listens to a channel until `cancel` or `close`. A `listening` event says when the client receives it, and again
        /// after each reconnect. A `notification` event is a NOTIFY. The client needs the option `listener`.
        pub fn listen(self: *Self, channel: []const u8, listen_options: trompa.ListenOptions) trompa.ListenError!trompa.Handle {
            return self.internal.pool.listen(channel, &listen_options, time_of_call(&self.internal));
        }

        /// Makes a slot, and a snapshot of the database at its place, for a first copy that misses no change. The `slot_made`
        /// event has both. The snapshot is there until `cancel` or `close`, or until the client loses the connection. The client
        /// has no other replication until then.
        pub fn make_slot(self: *Self, slot_options: MakeSlotOptions) trompa.ReplicateError!trompa.Handle {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.make_slot(&slot_options.at(now_ns), now_ns);
        }

        /// Gets each change of the tables in the option `replicated`, or of each table with `replicates_any_table`, until `cancel` or
        /// `close`. A `replicating` event says that the changes come from now on, and again after each reconnect. Each `change` event is one change, or the start or the
        /// end of a transaction. The program confirms each commit that it has stored.
        pub fn replicate(self: *Self, replicate_options: trompa.ReplicateOptions) trompa.ReplicateError!trompa.Handle {
            return self.internal.pool.replicate(&replicate_options, time_of_call(&self.internal));
        }

        /// The program has stored each change up to the commit at `position`, so the server can drop its log before that place.
        /// The next `drive` or `wait` tells it so.
        pub fn confirm(self: *Self, handle: trompa.Handle, position: trompa.Position) error{UnknownPosition}!void {
            return self.internal.pool.confirm(handle, position);
        }

        /// Starts a transaction. The program must end it once, with `commit`, `rollback` or `abandon`.
        pub fn begin(self: *Self, begin_options: BeginOptions) trompa.SubmitError!trompa.Transaction {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.begin(&begin_options.at(now_ns), now_ns);
        }

        /// Starts a transaction inside `transaction`, which the program ends in the same way. A failure or a rollback inside
        /// undoes the inner one alone. While it is open, `transaction` takes no statement and no commit.
        pub fn begin_in(self: *Self, transaction: trompa.Transaction) trompa.SubmitError!trompa.Transaction {
            return self.internal.pool.begin_in(transaction, time_of_call(&self.internal));
        }

        /// Runs a statement in a transaction. Those that the program submits together go out together.
        pub fn submit_in(self: *Self, transaction: trompa.Transaction, comptime S: type, parameters: S.Parameters, request: RequestOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.submit_in(transaction, S, parameters, &request.at(now_ns), now_ns);
        }

        /// The same with SQL that is known only at run time.
        pub fn submit_dynamic_in(self: *Self, transaction: trompa.Transaction, sql: []const u8, values: []const trompa.Value, request: RequestOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.submit_dynamic_in(transaction, sql, values, &request.at(now_ns), now_ns);
        }

        /// Commits the transaction. One inside another commits with the outer one, and its event says `in_transaction`.
        pub fn commit(self: *Self, transaction: trompa.Transaction, request: RequestOptions) trompa.CommitError!trompa.Handle {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.commit(transaction, &request.at(now_ns), now_ns);
        }

        /// Rolls back the transaction, and each one that is open inside it. Those give no event.
        pub fn rollback(self: *Self, transaction: trompa.Transaction, request: RequestOptions) error{TransactionEnded}!trompa.Handle {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.rollback(transaction, &request.at(now_ns), now_ns);
        }

        /// Does the same as `rollback`, and gives no event for that. A transaction that has ended is no error here.
        pub fn abandon(self: *Self, transaction: trompa.Transaction) void {
            self.internal.pool.abandon(transaction, time_of_call(&self.internal));
        }

        /// Ends a request early. Its final event still comes, and it can say that the request ran. False when the
        /// request has ended.
        pub fn cancel(self: *Self, handle: trompa.Handle) bool {
            return self.internal.pool.cancel(handle, time_of_call(&self.internal));
        }

        /// Lets the pool read the next rows of a request with a manual flow, or give the next event of a COPY. False when
        /// the request has ended.
        pub fn more(self: *Self, handle: trompa.Handle) bool {
            return self.internal.pool.more(handle);
        }

        /// The next event, or null when there is none now. The slices of the last event are not valid after this.
        pub fn take(self: *Self) ?trompa.Event {
            return self.internal.pool.take();
        }

        /// The next entry of the log, or null: what happened to the connections. The program can keep it. It is for a program
        /// that calls it each time that its loop comes round.
        pub fn take_log(self: *Self) ?trompa.LogEntry {
            return self.internal.pool.take_log();
        }

        /// Runs the loop until the next event. Null when no request goes on. A channel that the program listens to is a
        /// request that goes on. The slices of the last event are not valid after this call. It is for a program that has
        /// nothing else in its loop.
        pub fn wait(self: *Self) WaitError!?trompa.Event {
            comptime driver_reactor.require(kind, .hosted, "wait");
            var event = self.take();
            while (event == null and self.internal.pool.has_requests()) : (event = self.take()) try tick(&self.internal);
            return event;
        }

        /// Closes the client, and runs the loop until its last socket is gone. An event that the program did not take
        /// is lost. It is for a loop that has nothing else.
        pub fn finish(self: *Self) WaitError!void {
            comptime driver_reactor.require(kind, .hosted, "finish");
            self.close();
            while (!self.closed()) try tick(&self.internal);
        }

        /// Starts what the client needs now, and says how long the loop can wait. The program calls it after its last
        /// other call to the client.
        pub fn drive(self: *Self) rotor.WaitLimit {
            comptime driver_reactor.require(kind, .hosted, "drive");
            return run_driver(&self.internal);
        }

        /// Takes one event of the loop. False when it belongs to another part of the program.
        pub fn apply(self: *Self, event: rotor.Event) bool {
            comptime driver_reactor.require(kind, .hosted, "apply");
            return apply_event(&self.internal, event);
        }

        /// Ends each request and each connection. The final events of the requests wait for `take`. Until `closed`, the
        /// loop runs on as before.
        pub fn close(self: *Self) void {
            self.internal.pool.close(time_of_call(&self.internal));
        }

        /// Whether the last socket is gone. The loop then holds nothing of the client. A reactor then has no task of it either.
        pub fn closed(self: *const Self) bool {
            return has_closed(&self.internal) and (kind == .hosted or has_left(&self.internal));
        }

        /// Changes the password of each login that starts from now on. The sessions that run go on. It is also the answer to a
        /// `credential_wanted` event.
        pub fn set_password(self: *Self, password: []const u8) trompa.PasswordError!void {
            self.internal.driver.wake();
            return self.internal.pool.set_password(password);
        }

        /// The same with a token, for a configuration whose `auth` is `token`. The client copies it.
        pub fn set_token(self: *Self, token: []const u8, token_options: TokenOptions) trompa.TokenError!void {
            const now_ns = time_of_call(&self.internal);
            return self.internal.pool.set_token(token, if (token_options.valid_for) |valid_for| deadline(now_ns, valid_for) else null);
        }

        /// Changes the certificate that each new connection shows, before the last one expires. The sessions that run go on.
        /// The client copies both texts. A P-256 key takes some microseconds. One of RSA can take half a second, in which the
        /// loop does nothing else.
        pub fn set_client_certificate(self: *Self, certificate: trompa.ClientCertificate) trompa.CertificateError!void {
            return self.internal.pool.set_client_certificate(certificate);
        }

        /// What the connections and the requests do, as of the last `drive`. What `apply` took since then is not in it, so
        /// a loop that waits for a status reads it after `drive` and before the tick.
        pub fn status(self: *const Self) trompa.Status {
            return self.internal.pool.status();
        }
    };
}

fn Internal(comptime Pool: type, comptime Resolver: type, comptime PoolDriver: type, comptime reactor: driver_reactor.Kind) type {
    comptime assert(Pool.endpoints_max == limits.endpoints_max);
    return struct {
        const Self = @This();
        pub const kind = reactor;

        io: std.Io,
        loop: *driver_reactor.Loop(kind),
        /// On a reactor, what the program gave to join it, and the client's own task.
        attached: if (kind == .attached) driver_reactor.AttachedOptions else void,
        task: if (kind == .attached) rotor.Task else void,
        random: Random,
        pool: Pool,
        driver: PoolDriver,
        known: known_names.KnownNames,
        name_servers: cocuyo.resolv_conf.Storage,
        resolver: Resolver,
        /// The resolver runs when an endpoint is a name that only a name server knows, until the pool has closed.
        resolver_phase: enum { none, running, ending },
        events: [limits.events_per_tick_max]rotor.Event,
        /// The time that the client read last, and the loop's own time then. The loop reads its clock in each tick.
        now: trompa.Now,
        seen_loop_ns: u64,
        /// When the client reads the date again.
        date_end_ns: u64,

        fn on_task(self: *Self) void {
            run_attached(self);
        }
    };
}

fn start(self: anytype, options: anytype) (InitError || driver_reactor.StartError(@TypeOf(self.*).kind))!void {
    const kind = @TypeOf(self.*).kind;
    if (options.name_servers.len > self.name_servers.servers.len) return error.TooManyNameServers;
    self.io = options.io;
    self.loop = options.loop;
    if (kind == .attached) {
        self.attached = .{ .loop = options.loop, .group = options.group, .task = options.task };
        self.task = .init(@TypeOf(self.*), "task", @TypeOf(self.*).on_task);
    }
    self.resolver_phase = .none;
    self.now = .{ .monotonic_ns = 0, .unix_seconds = 0 };
    self.date_end_ns = 0;
    // One draw from the system starts the generator, so no later one can fail.
    var seed: [Random.secret_seed_length]u8 = undefined;
    defer std.crypto.secureZero(u8, &seed);
    try self.io.randomSecure(&seed);
    self.random = .init(seed);
    const features = stdx.platform.CpuFeatures.detect();
    // On arm64, stdx runs AES only on a thread in the mode where an instruction takes the same time for all data. In the
    // other mode, a client offers ChaCha20 alone, and some servers take only AES. No other processor has the mode.
    _ = stdx.platform.set_data_independent_timing(features, true);
    const crypto = stdx.crypto.init(features, self.random.random());
    try self.pool.init(&options.config, crypto);
    // The program does not use a client whose `init` failed, so the password and the key of a certificate go now.
    errdefer self.pool.close(read_clock(self));
    try self.known.read(self.io, options.config.endpoints, constants.hosts_path);
    const has_resolver = self.known.has_unknown();
    // The driver comes first, so a reactor that refuses it holds nothing of a resolver.
    try start_driver(self, has_resolver);
    errdefer self.driver.undo_start();
    if (has_resolver) try client_resolver.start(self, options.name_servers, self.random.random().int(u64), read_clock(self));
    // On a reactor, the first run opens the connections.
    self.driver.wake();
}

fn start_driver(self: anytype, has_resolver: bool) driver_reactor.StartError(@TypeOf(self.*).kind)!void {
    const loop = if (@TypeOf(self.*).kind == .hosted) self.loop else driver_options(self);
    return self.driver.start(&self.pool, loop, if (has_resolver) &self.resolver else null, &self.known);
}

/// The driver works in the client's own task.
fn driver_options(self: anytype) driver_reactor.AttachedOptions {
    return .{ .loop = self.attached.loop, .group = self.attached.group, .task = &self.task };
}

/// The time for a call of the program. On a reactor, the client then does what the call asks for in its next run. A call that
/// needs no time marks what it changed, and the driver's poller sees that.
fn time_of_call(self: anytype) u64 {
    self.driver.wake();
    return read_clock(self);
}

fn read_clock(self: anytype) u64 {
    self.seen_loop_ns = self.loop.now_ns();
    // The resolver on a reactor has the reactor's clock too. A loop of the program can have no time before its first tick.
    self.now.monotonic_ns = if (@TypeOf(self.*).kind == .attached) self.seen_loop_ns else @intCast(std.Io.Clock.awake.now(self.io).nanoseconds);
    return self.now.monotonic_ns;
}

/// Reads the date once a second. It is for the certificates of the servers alone, and those hold for days.
fn read_date(self: anytype) void {
    if (self.now.monotonic_ns < self.date_end_ns) return;
    self.date_end_ns = self.now.monotonic_ns +| std.time.ns_per_s;
    // A clock before 1970 is wrong. Each certificate then says that it is not valid yet.
    self.now.unix_seconds = @intCast(@max(0, std.Io.Clock.real.now(self.io).toSeconds()));
}

fn run_driver(self: anytype) rotor.WaitLimit {
    _ = read_clock(self);
    read_date(self);
    self.driver.drive(self.now);
    client_resolver.end(self);
    return self.driver.limit();
}

fn apply_event(self: anytype, event: rotor.Event) bool {
    // The events of one tick have one time.
    if (self.loop.now_ns() != self.seen_loop_ns) _ = read_clock(self);
    if (!self.driver.apply(event, self.now)) return false;
    client_resolver.end(self);
    return true;
}

fn has_closed(self: anytype) bool {
    return self.pool.closed() and self.resolver_phase == .none;
}

fn has_left(self: anytype) bool {
    return !self.loop.is_scheduled(&self.task) and !self.loop.is_scheduled(self.attached.task);
}

/// The work of the client's own task on a reactor.
fn run_attached(self: anytype) void {
    _ = read_clock(self);
    read_date(self);
    self.driver.run(self.now);
    client_resolver.end(self);
    const is_over = has_closed(self);
    if (is_over) self.driver.leave();
    // At the end, the program can see that the client has closed.
    if (is_over or self.pool.has_event()) driver_reactor.schedule(&self.attached, self.attached.task);
}

fn tick(self: anytype) WaitError!void {
    self.loop.wait_until(run_driver(self));
    const count = try self.loop.tick(&self.events, rotor.constants.wait_ns_max);
    // The client's own events come but once, so it takes each one before it fails.
    var has_other = false;
    for (self.events[0..count]) |event| {
        if (!apply_event(self, event)) has_other = true;
    }
    if (has_other) return error.EventOfAnotherPart;
}

test {
    _ = client_options;
    _ = client_resolver;
    _ = known_names;
}
