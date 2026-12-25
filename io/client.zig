//! A pool of connections with all that runs it on a rotor loop (docs/design.md §4): the driver, the clock, the random
//! bytes, and the addresses of the server's name.
//!
//! The program owns the loop. When the loop has nothing else, `wait` runs it and gives the next event. When other parts
//! of the program use the loop too, each round is:
//!
//! 1. give `drive` to the loop's `wait_until`, and tick,
//! 2. give each event to `apply`, which returns false for an event of another part,
//! 3. take the events of the client.
const std = @import("std");
const assert = std.debug.assert;
const cocuyo = @import("cocuyo");
const cocuyo_rotor = @import("cocuyo_rotor");
const rotor = @import("rotor");
const stdx = @import("stdx");
const trompa = @import("trompa");
const constants = @import("constants.zig");
const Driver = @import("driver.zig").Driver;
const known_names = @import("known_names.zig");
const limits = @import("limits.zig");
const Random = std.Random.DefaultCsprng;

pub const InitOptions = struct {
    /// The clock, the random bytes and the files `/etc/hosts` and `/etc/resolv.conf` come from here.
    io: std.Io,
    /// It has room for `Client.loop_operations`, and it outlives the client.
    loop: *rotor.Loop,
    config: trompa.Config,
    /// What finds the address of a name. When there is none here, the client reads `/etc/resolv.conf`.
    name_servers: []const NameServer = &.{},
};

pub const NameServer = struct { address: trompa.Address, port: u16 = constants.name_server_port };

pub const RequestOptions = struct {
    /// The program's own value, which each event of the request carries.
    token: u64 = 0,
    /// When it has passed, the request ends with the cause `deadline`. It covers the queue, the connection and the
    /// server.
    timeout: std.Io.Duration = constants.request_timeout_default,
    flow: trompa.Flow = .automatic,
    /// The server that answers. A request of a transaction goes where the transaction is.
    server: trompa.ServerRole = .primary,
    /// The answer has each change up to this position, which the end of an earlier request gave.
    after: ?trompa.Position = null,
    /// The end of the request, or of a commit, gives the position of its changes.
    wants_position: bool = false,

    fn at(self: *const RequestOptions, now_ns: u64) trompa.RequestOptions {
        return .{ .token = self.token, .deadline_ns = deadline(now_ns, self.timeout), .flow = self.flow, .server = self.server, .after = self.after, .wants_position = self.wants_position };
    }
};

pub const CopyOptions = struct {
    token: u64 = 0,
    /// The same as that of a request. It also covers the time in which the program makes its data.
    timeout: std.Io.Duration = constants.request_timeout_default,
    /// With `manual`, the next `copy_writable` or `copy_data` event comes after the program calls `more`.
    flow: trompa.Flow = .automatic,
    server: trompa.ServerRole = .primary,
    /// The transaction that the COPY belongs to. With `none`, it is a transaction of its own.
    transaction: trompa.Transaction = .none,

    fn at(self: *const CopyOptions, now_ns: u64) trompa.CopyOptions {
        return .{ .token = self.token, .deadline_ns = deadline(now_ns, self.timeout), .flow = self.flow, .server = self.server, .transaction = self.transaction };
    }
};

pub const BeginOptions = struct {
    /// When it has passed, the pool rolls the transaction back.
    timeout: std.Io.Duration = constants.request_timeout_default,
    /// A transaction on a replica only reads.
    server: trompa.ServerRole = .primary,
    /// The transaction sees each change up to this position.
    after: ?trompa.Position = null,
    isolation: @FieldType(trompa.BeginOptions, "isolation") = .default,
    is_read_only: bool = false,
    /// With `serializable` and `is_read_only`, the transaction waits for a snapshot that cannot fail.
    is_deferrable: bool = false,

    fn at(self: *const BeginOptions, now_ns: u64) trompa.BeginOptions {
        return .{ .deadline_ns = deadline(now_ns, self.timeout), .server = self.server, .after = self.after, .isolation = self.isolation, .is_read_only = self.is_read_only, .is_deferrable = self.is_deferrable };
    }
};

pub const TokenOptions = struct {
    /// When it has passed, the client asks for another token at the next login. The connections that it has go on. With
    /// null, it keeps the token until the server refuses it.
    valid_for: ?std.Io.Duration = null,
};

/// A timeout below zero has passed. One that no clock reaches never does.
fn deadline(now_ns: u64, timeout: std.Io.Duration) u64 {
    return now_ns +| std.math.lossyCast(u64, timeout.nanoseconds);
}

pub const InitError = trompa.InitError || std.Io.RandomSecureError || known_names.ReadError || cocuyo_rotor.InitError || error{
    /// More of them than `cocuyo.limits.servers_max`.
    TooManyNameServers,
};

pub const WaitError = rotor.Loop.TickError || error{
    /// The loop has an operation of another part of the program. Such a program calls `drive` and `apply`.
    EventOfAnotherPart,
};

/// A pool with these options. It does not move after `init`, and `init` needs no other memory.
pub fn Client(comptime options: trompa.PoolOptions) type {
    return ClientWithTag(options, constants.tag_default);
}

/// A client that marks its operations with `tag` in the high half of their `user_data`. Two clients on one loop have
/// two tags, and no other part of the program has one of them.
pub fn ClientWithTag(comptime options: trompa.PoolOptions, comptime tag: u16) type {
    const Pool = trompa.Pool(options);
    const Resolver = cocuyo_rotor.Resolver(.{
        .lookups = limits.questions_per_name_max * Pool.sockets_max,
        .tag = tag,
        .group_buffers = limits.datagram_buffers_max,
        .tcp_group_buffers = limits.stream_buffers_max,
    });
    const PoolDriver = Driver(Pool, .{ .Resolver = Resolver, .tag = tag });
    return struct {
        const Self = @This();

        /// For trompa alone.
        internal: Internal(Pool, Resolver, PoolDriver),

        /// The most operations that the client has in the loop.
        pub const loop_operations: u32 = PoolDriver.loop_operations + Resolver.loop_operations;

        /// Starts where it lies, on the thread of the loop. The connections start with the first `wait` or `drive`. On
        /// arm64, it sets the thread's data-independent timing (PSTATE.DIT) and leaves it on, because TLS needs it for
        /// AES. When this fails, the client needs no end. After `SocketFailed` and `ReceiveFailed`, the loop can still
        /// hold a part of it, so the program ends the loop before it uses the client's memory again.
        pub fn init(self: *Self, init_options: InitOptions) InitError!void {
            return start(&self.internal, &init_options);
        }

        /// Runs a statement of the client's options.
        pub fn submit(self: *Self, comptime S: type, parameters: S.Parameters, request: RequestOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = read_clock(&self.internal);
            return self.internal.pool.submit(S, parameters, &request.at(now_ns), now_ns);
        }

        /// Runs SQL that is known only at run time. The connection does not keep it prepared.
        pub fn submit_dynamic(self: *Self, sql: []const u8, values: []const trompa.Value, request: RequestOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = read_clock(&self.internal);
            return self.internal.pool.submit_dynamic(sql, values, &request.at(now_ns), now_ns);
        }

        /// Runs several statements in one round trip. They commit together or not at all. `batch` is a tuple with a
        /// pair for each one: the statement, and its parameters.
        pub fn submit_batch(self: *Self, batch: anytype, request: RequestOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = read_clock(&self.internal);
            return self.internal.pool.submit_batch(batch, &request.at(now_ns), now_ns);
        }

        /// Runs a text of several statements with no parameters, as for a migration. It gives no rows.
        pub fn submit_script(self: *Self, sql: []const u8, request: RequestOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = read_clock(&self.internal);
            return self.internal.pool.submit_script(sql, &request.at(now_ns), now_ns);
        }

        /// Fills a table with rows that the program gives. `S` is a `trompa.Load`. A `copy_writable` event says
        /// when the send buffer of the connection has free space for rows.
        pub fn submit_load(self: *Self, comptime S: type, copy: CopyOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = read_clock(&self.internal);
            return self.internal.pool.submit_load(S, &copy.at(now_ns), now_ns);
        }

        /// Runs a COPY of the program's own text, `FROM STDIN` or `TO STDOUT`, in each format that the server has. A
        /// `copy_writable` event says when the send buffer has free space, and a `copy_data` event has data of the server.
        pub fn submit_copy(self: *Self, sql: []const u8, copy: CopyOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = read_clock(&self.internal);
            return self.internal.pool.submit_copy(sql, &copy.at(now_ns), now_ns);
        }

        /// Listens to a channel until `cancel` or `close`. A `listening` event says when the client hears it, and again
        /// after each reconnect. A `notification` event is a NOTIFY. The client needs the option `listener`.
        pub fn listen(self: *Self, channel: []const u8, listen_options: trompa.ListenOptions) trompa.ListenError!trompa.Handle {
            return self.internal.pool.listen(channel, &listen_options, read_clock(&self.internal));
        }

        /// Gets each change of the tables in the option `replicated`, until `cancel` or `close`. A `replicating` event says that
        /// the changes come from now on, and again after each reconnect. Each `change` event is one change, or the start or the
        /// end of a transaction. The program confirms each commit that it has stored.
        pub fn replicate(self: *Self, replicate_options: trompa.ReplicateOptions) trompa.ReplicateError!trompa.Handle {
            return self.internal.pool.replicate(&replicate_options, read_clock(&self.internal));
        }

        /// The program has stored each change up to the commit at `position`, so the server can drop its log before that place.
        /// The next `drive` or `wait` tells it so.
        pub fn confirm(self: *Self, handle: trompa.Handle, position: trompa.Position) error{UnknownPosition}!void {
            return self.internal.pool.confirm(handle, position);
        }

        /// Starts a transaction. The program must end it once, with `commit`, `rollback` or `abandon`.
        pub fn begin(self: *Self, begin_options: BeginOptions) trompa.SubmitError!trompa.Transaction {
            const now_ns = read_clock(&self.internal);
            return self.internal.pool.begin(&begin_options.at(now_ns), now_ns);
        }

        /// Starts a transaction inside `transaction`, which the program ends in the same way. A failure or a rollback inside
        /// undoes the inner one alone. While it is open, `transaction` takes no statement and no commit.
        pub fn begin_in(self: *Self, transaction: trompa.Transaction) trompa.SubmitError!trompa.Transaction {
            return self.internal.pool.begin_in(transaction, read_clock(&self.internal));
        }

        /// Runs a statement in a transaction. Those that the program submits together go out together.
        pub fn submit_in(self: *Self, transaction: trompa.Transaction, comptime S: type, parameters: S.Parameters, request: RequestOptions) trompa.SubmitError!trompa.Handle {
            const now_ns = read_clock(&self.internal);
            return self.internal.pool.submit_in(transaction, S, parameters, &request.at(now_ns), now_ns);
        }

        /// Commits the transaction. One inside another commits with the outer one, and its event says `in_transaction`.
        pub fn commit(self: *Self, transaction: trompa.Transaction, request: RequestOptions) trompa.CommitError!trompa.Handle {
            const now_ns = read_clock(&self.internal);
            return self.internal.pool.commit(transaction, &request.at(now_ns), now_ns);
        }

        /// Rolls back the transaction, and each one that is open inside it. Those give no event.
        pub fn rollback(self: *Self, transaction: trompa.Transaction, request: RequestOptions) error{TransactionEnded}!trompa.Handle {
            const now_ns = read_clock(&self.internal);
            return self.internal.pool.rollback(transaction, &request.at(now_ns), now_ns);
        }

        /// Does the same as `rollback`, and gives no event for that. A transaction that has ended is no error here.
        pub fn abandon(self: *Self, transaction: trompa.Transaction) void {
            self.internal.pool.abandon(transaction, read_clock(&self.internal));
        }

        /// Ends a request early. Its final event still comes, and it can say that the request ran. False when the
        /// request has ended.
        pub fn cancel(self: *Self, handle: trompa.Handle) bool {
            return self.internal.pool.cancel(handle, read_clock(&self.internal));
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
            var event = self.take();
            while (event == null and self.internal.pool.has_requests()) : (event = self.take()) try tick(&self.internal);
            return event;
        }

        /// Closes the client, and runs the loop until its last socket is gone. An event that the program did not take
        /// is lost. It is for a loop that has nothing else.
        pub fn finish(self: *Self) WaitError!void {
            self.close();
            while (!self.closed()) try tick(&self.internal);
        }

        /// Starts what the client needs now, and says how long the loop can wait. The program calls it after its last
        /// other call to the client.
        pub fn drive(self: *Self) rotor.WaitLimit {
            return run_driver(&self.internal);
        }

        /// Takes one event of the loop. False when it belongs to another part of the program.
        pub fn apply(self: *Self, event: rotor.Event) bool {
            return apply_event(&self.internal, event);
        }

        /// Ends each request and each connection. The final events of the requests wait for `take`. Until `closed`, the
        /// loop runs on as before.
        pub fn close(self: *Self) void {
            self.internal.pool.close(read_clock(&self.internal));
        }

        /// Whether the last socket is gone. The loop then holds nothing of the client.
        pub fn closed(self: *const Self) bool {
            return self.internal.pool.closed() and self.internal.resolver_phase == .none;
        }

        /// Changes the password of each login that starts from now on. The sessions that run go on. It is also the answer to a
        /// `credential_wanted` event.
        pub fn set_password(self: *Self, password: []const u8) trompa.PasswordError!void {
            return self.internal.pool.set_password(password);
        }

        /// The same with a token, for a configuration whose `auth` is `token`. The client copies it.
        pub fn set_token(self: *Self, token: []const u8, token_options: TokenOptions) trompa.TokenError!void {
            const now_ns = read_clock(&self.internal);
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

fn Internal(comptime Pool: type, comptime Resolver: type, comptime PoolDriver: type) type {
    comptime assert(Pool.endpoints_max == limits.endpoints_max);
    return struct {
        io: std.Io,
        loop: *rotor.Loop,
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
    };
}

fn start(self: anytype, options: *const InitOptions) InitError!void {
    if (options.name_servers.len > self.name_servers.servers.len) return error.TooManyNameServers;
    self.io = options.io;
    self.loop = options.loop;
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
    if (self.known.has_unknown()) try start_resolver(self, options.name_servers);
    self.driver.start(&self.pool, self.loop, if (self.resolver_phase == .running) &self.resolver else null, &self.known);
}

fn start_resolver(self: anytype, name_servers: []const NameServer) InitError!void {
    var config = if (name_servers.len > 0) keep_name_servers(self, name_servers) else try read_name_servers(self);
    config.servers = try keep_reachable(self.name_servers.servers[0..config.servers.len], has_family(.ipv4), has_family(.ipv6));
    // The next connection asks again, so a server that moved is found. Thus the resolver has no cache.
    try self.resolver.init(self.loop, &config, null, self.random.random().int(u64), read_clock(self));
    self.resolver_phase = .running;
}

fn keep_name_servers(self: anytype, name_servers: []const NameServer) cocuyo.Config {
    for (name_servers, self.name_servers.servers[0..name_servers.len]) |*from, *server| {
        server.* = .{ .endpoint = .{ .address = .{ .family = if (from.address.family == .ipv4) .ipv4 else .ipv6, .octets = from.address.bytes }, .port = from.port } };
    }
    return .{ .servers = self.name_servers.servers[0..name_servers.len], .search = &.{} };
}

/// A machine without the file has a name server of its own, by resolv.conf(5).
fn read_name_servers(self: anytype) known_names.ReadError!cocuyo.Config {
    var buffer: [limits.resolv_conf_bytes_max]u8 = undefined;
    const text = std.Io.Dir.cwd().readFile(self.io, constants.resolv_conf_path, &buffer) catch |err| if (err == error.FileNotFound) "" else return err;
    return cocuyo.resolv_conf.parse(if (text.len == buffer.len) whole_lines(text) else text, &self.name_servers);
}

/// The lines of a cut text that have their end. Half of an address can be another address.
fn whole_lines(text: []const u8) []const u8 {
    const end = std.mem.lastIndexOfScalar(u8, text, '\n') orelse return "";
    return text[0 .. end + 1];
}

/// Keeps the servers of the families that the machine has. A container can have a name server on IPv6 in its file, and
/// no IPv6.
fn keep_reachable(servers: []cocuyo.Server, has_ipv4: bool, has_ipv6: bool) error{SocketFailed}![]const cocuyo.Server {
    var count: usize = 0;
    for (servers) |server| {
        const is_reachable = if (server.endpoint.address.family == .ipv4) has_ipv4 else has_ipv6;
        servers[count] = server;
        count += @intFromBool(is_reachable);
    }
    return if (count > 0) servers[0..count] else error.SocketFailed;
}

fn has_family(family: rotor.Address.Family) bool {
    const descriptor = rotor.sync.open_datagram(family, null, .{}) catch return false;
    rotor.sync.close_now(descriptor);
    return true;
}

fn read_clock(self: anytype) u64 {
    self.now.monotonic_ns = @intCast(std.Io.Clock.awake.now(self.io).nanoseconds);
    self.seen_loop_ns = self.loop.now_ns();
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
    end_resolver(self);
    return self.driver.limit();
}

fn apply_event(self: anytype, event: rotor.Event) bool {
    // The events of one tick have one time.
    if (self.loop.now_ns() != self.seen_loop_ns) _ = read_clock(self);
    if (!self.driver.apply(event, self.now)) return false;
    end_resolver(self);
    return true;
}

/// Ends the resolver once the pool asks for no name. Its last events come before it closes its sockets.
fn end_resolver(self: anytype) void {
    if (self.resolver_phase == .none or !self.pool.closed()) return;
    if (self.resolver_phase == .running) self.resolver.deinit();
    self.resolver_phase = .ending;
    if (self.resolver.operations.in_flight() > 0) return;
    self.resolver.close();
    self.resolver_phase = .none;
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

test "a timeout becomes a time, whatever its size" {
    for ([_]std.Io.Duration{ .fromNanoseconds(7), .zero, .fromSeconds(-1), .max }, [_]u64{ 107, 100, 100, std.math.maxInt(u64) }) |timeout, deadline_ns| {
        try std.testing.expectEqual(deadline_ns, deadline(100, timeout));
    }
}

test "a name server of a family that the machine does not have is left out" {
    const ipv4: cocuyo.Server = .{ .endpoint = .{ .address = .from_v4(@splat(1)) } };
    const ipv6: cocuyo.Server = .{ .endpoint = .{ .address = .from_v6(@splat(1)) } };
    var servers = [_]cocuyo.Server{ ipv6, ipv4, ipv6 };
    try std.testing.expectEqual(servers.len, (try keep_reachable(&servers, true, true)).len);
    try std.testing.expectEqualDeep(@as([]const cocuyo.Server, &.{ipv4}), try keep_reachable(&servers, true, false));
    try std.testing.expectError(error.SocketFailed, keep_reachable(servers[0..1], false, true));
}

test "a text that was cut keeps its whole lines alone" {
    try std.testing.expectEqualStrings("nameserver 10.0.0.1\n", whole_lines("nameserver 10.0.0.1\nnameserver 10.0.0.2"));
    try std.testing.expectEqualStrings("a\nb\n", whole_lines("a\nb\n"));
    try std.testing.expectEqualStrings("", whole_lines("nameserver 10.0.0.1"));
}

test {
    _ = known_names;
}
