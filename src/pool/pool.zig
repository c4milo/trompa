//! pool: a fixed number of connections to one database, and the requests that wait for them (docs/design.md §4
//! and §9). It has no socket and no clock. The caller gives the time and starts each operation that `turn` asks
//! for.
const std = @import("std");
const connection = @import("connection");
const core = @import("core");
const stdx = @import("stdx");
const tls = @import("tls");
const value = @import("value");
const config_module = @import("config.zig");
const connection_slot = @import("connection_slot.zig");
const client_identity = @import("client_identity.zig");
const credential_module = @import("credential.zig");
const event_module = @import("event.zig");
const listen_module = @import("pool_listen.zig");
const log_module = @import("log.zig");
const nested = @import("pool_nested.zig");
const options_module = @import("pool_options.zig");
const pool_state = @import("pool_state.zig");
const pool_status = @import("pool_status.zig");
const replicate_module = @import("pool_replicate.zig");
const request_slot = @import("request_slot.zig");
const scram = @import("scram");
const submit_module = @import("pool_submit.zig");
const ConnectionSlot = connection_slot.ConnectionSlot;
const RequestSlot = request_slot.RequestSlot;

pub const constants = @import("constants.zig");
pub const limits = @import("limits.zig");
pub const Address = config_module.Address;
pub const Auth = config_module.Auth;
pub const Config = config_module.Config;
pub const ConnectionUrl = @import("connection_url.zig").ConnectionUrl;
pub const Endpoint = config_module.Endpoint;
pub const UnixSocket = config_module.UnixSocket;
pub const InitError = config_module.InitError;
pub const Tls = config_module.Tls;
pub const PasswordError = credential_module.PasswordError;
pub const TokenError = credential_module.TokenError;
pub const CertificateError = client_identity.Error;
pub const ClientCertificate = tls.ClientCertificate;
pub const TokenForm = config_module.TokenForm;
pub const ConnectCause = connection_slot.ConnectCause;
pub const SessionSetting = config_module.SessionSetting;
pub const Operation = connection_slot.Operation;
pub const OperationId = connection_slot.OperationId;
pub const Result = connection_slot.Result;
pub const BeginOptions = event_module.BeginOptions;
pub const Change = connection.Change;
pub const ChangeError = connection.ChangeError;
pub const CopyOptions = event_module.CopyOptions;
pub const CopyReader = connection.CopyReader;
pub const CommitError = event_module.CommitError;
pub const Done = event_module.Done;
pub const Event = event_module.Event;
pub const Failure = event_module.Failure;
pub const Flow = event_module.Flow;
pub const Handle = event_module.Handle;
pub const ListenError = event_module.ListenError;
pub const ListenOptions = event_module.ListenOptions;
pub const EndCause = log_module.EndCause;
pub const LogEntry = log_module.LogEntry;
pub const Notification = connection.Notification;
pub const Now = event_module.Now;
pub const Options = options_module.Options;
pub const Position = core.Position;
pub const SlotMade = event_module.SlotMade;
pub const MakeSlotOptions = event_module.MakeSlotOptions;
pub const ReplicateError = event_module.ReplicateError;
pub const ReplicateOptions = event_module.ReplicateOptions;
pub const ReplicationStatus = replicate_module.ReplicationStatus;
pub const RequestOptions = event_module.RequestOptions;
pub const ServerRole = event_module.ServerRole;
pub const Span = event_module.Span;
pub const SubmitError = event_module.SubmitError;
pub const Transaction = event_module.Transaction;
pub const ConnectFailure = pool_status.ConnectFailure;
pub const Status = pool_status.Status;
pub const ReplicaStatus = pool_status.ReplicaStatus;
pub const CopyWriter = connection.CopyWriter;
pub const CopyWriterError = connection.CopyWriterError;
pub const Rows = @import("rows.zig").Rows;
pub const RowsError = @import("rows.zig").Error;

/// A pool. It does not move after `init`, and `init` needs no other memory. docs/design.md §4 says what each call
/// promises.
pub fn Pool(comptime options: Options) type {
    options_module.check(options);
    const replicators: usize = @intFromBool(options_module.replicates(options));
    const sessions = options_module.queue_count(options) + @intFromBool(options.listener) + replicators;
    const connections = sessions + options.cancels;
    const primary_handshakes: usize = @min(options.handshakes, options.connections);
    const replica_handshakes: usize = @min(options.handshakes, options.replica_connections);
    const handshakes_count = primary_handshakes + replica_handshakes + replicators + options.cancels;
    const input_bytes = options.message_bytes + tls.limits.record_bytes_max;
    const cancel_input_bytes = tls.limits.record_bytes_max + limits.cancel_message_bytes_max;
    const cancel_output_bytes = tls.limits.shown_flight_bytes_max + limits.cancel_message_bytes_max;
    return struct {
        const Self = @This();

        /// For trompa alone.
        internal: struct {
            state: pool_state.State,
            connections: [connections]ConnectionSlot,
            inputs: [sessions][input_bytes]u8,
            outputs: [sessions][options.output_bytes + constants.buffer_gap_bytes]u8,
            cancel_inputs: [options.cancels][cancel_input_bytes]u8,
            cancel_outputs: [options.cancels][cancel_output_bytes]u8,
            handshakes: [handshakes_count]tls.HandshakeMemory,
            is_handshake_used: [handshakes_count]bool,
            requests: [options.requests]RequestSlot,
            request_memory: [options.requests][request_bytes + constants.buffer_gap_bytes]u8 align(@alignOf(u32)),
            links: [options.replicated.len]connection.TableLink,
            replicated_columns: [options_module.replicated_columns(options)]u16,
            log_entries: [options.log_entries]LogEntry,
            failure_copy: pool_status.FailureCopy,
            credential: [@max(options.token_bytes, scram.limits.password_bytes_max)]u8,
            identities: [limits.identities_max]tls.Identity,
        },

        const request_bytes = std.mem.alignForward(usize, options.request_bytes, @alignOf(u32));
        const statements = descriptions: {
            var found: [options.statements.len]value.Description = undefined;
            for (options.statements, &found) |S, *description| description.* = S.description;
            break :descriptions found;
        };

        /// The most operations that one `turn` asks for.
        pub const operations_max: usize = connections * limits.operations_per_connection_max;
        /// The sockets that the pool has at one time, one for each value of `OperationId.connection`.
        pub const sockets_max: usize = connections;
        /// The addresses that it takes from one name.
        pub const addresses_max: usize = limits.addresses_max;
        /// The endpoints that `Config` can have.
        pub const endpoints_max: usize = limits.endpoints_max;

        pub fn init(self: *Self, config: *const Config, crypto: stdx.crypto.Context) InitError!void {
            for (self.internal.connections[0..sessions], &self.internal.inputs, &self.internal.outputs) |*slot, *input, *output| slot.* = .init(input, output[0..options.output_bytes]);
            for (self.internal.connections[sessions..], &self.internal.cancel_inputs, &self.internal.cancel_outputs) |*slot, *input, *output| slot.* = .init(input, output);
            for (&self.internal.requests, &self.internal.request_memory, 0..) |*slot, *memory, index| slot.* = .init(index, memory[0..request_bytes]);
            replicate_module.init_links(options.replicated, &self.internal.links, &self.internal.replicated_columns);
            return self.internal.state.init(&.{
                .statements = &statements,
                .cancels = options.cancels,
                .queue_count = options_module.queue_count(options),
                .replica_count = options.replica_connections,
                .listener = comptime options_module.listener_index(options),
                .replicator = comptime options_module.replicator_index(options),
                .links = &self.internal.links,
                .handshakes = &self.internal.handshakes,
                .replica_handshakes = replica_handshakes,
                .is_handshake_used = &self.internal.is_handshake_used,
                .requests = &self.internal.requests,
                .log_entries = &self.internal.log_entries,
                .failure_copy = &self.internal.failure_copy,
                .credential = &self.internal.credential,
                .identities = &self.internal.identities,
            }, &self.internal.connections, config, crypto);
        }

        /// Runs a statement of `Options.statements`.
        pub fn submit(self: *Self, comptime S: type, parameters: S.Parameters, request: *const RequestOptions, now_ns: u64) SubmitError!Handle {
            const slot = try submit_module.claim(&self.internal.state, now_ns);
            var writer: core.Writer = .init(slot.memory);
            try set_part(slot, 0, S, &parameters, &writer);
            submit_module.set_statements(slot, 1);
            return submit_module.add(&self.internal.state, slot, request);
        }

        /// Runs SQL that is known only at run time. The connection does not keep it prepared.
        pub fn submit_dynamic(self: *Self, sql: []const u8, values: []const value.Value, request: *const RequestOptions, now_ns: u64) SubmitError!Handle {
            const slot = try submit_module.claim(&self.internal.state, now_ns);
            try submit_module.set_dynamic(slot, sql, values);
            return submit_module.add(&self.internal.state, slot, request);
        }

        /// Runs several statements in one round trip. They commit together or not at all. `batch` is a tuple with a
        /// pair for each one: the statement, and its parameters.
        pub fn submit_batch(self: *Self, batch: anytype, request: *const RequestOptions, now_ns: u64) SubmitError!Handle {
            comptime if (batch.len == 0 or batch.len > connection.limits.batch_statements_max) @compileError("trompa: a batch has from 1 to `batch_statements_max` statements");
            const slot = try submit_module.claim(&self.internal.state, now_ns);
            var writer: core.Writer = .init(slot.memory);
            inline for (batch, 0..) |pair, index| {
                const parameters = parameters_of(pair[0], pair[1]);
                try set_part(slot, index, pair[0], &parameters, &writer);
            }
            submit_module.set_statements(slot, batch.len);
            return submit_module.add(&self.internal.state, slot, request);
        }

        /// Runs a text of several statements with no parameters, as for a migration. It gives no rows.
        pub fn submit_script(self: *Self, sql: []const u8, request: *const RequestOptions, now_ns: u64) SubmitError!Handle {
            const slot = try submit_module.claim(&self.internal.state, now_ns);
            try submit_module.set_script(slot, sql);
            return submit_module.add(&self.internal.state, slot, request);
        }

        /// Fills a table with rows that the program gives. `S` is a `Load`. The program gives them in the
        /// `copy_writable` events.
        pub fn submit_load(self: *Self, comptime S: type, copy: *const CopyOptions, now_ns: u64) SubmitError!Handle {
            comptime check_load(options.output_bytes, S);
            const slot = try submit_module.claim(&self.internal.state, now_ns);
            submit_module.set_load(slot, S.sql, &S.check);
            return submit_module.add_copy(&self.internal.state, slot, copy);
        }

        /// Runs a COPY of the program's own text, `FROM STDIN` or `TO STDOUT`. The program gives its data in
        /// `copy_writable` events, or gets that of the server in `copy_data` events.
        pub fn submit_copy(self: *Self, sql: []const u8, copy: *const CopyOptions, now_ns: u64) SubmitError!Handle {
            const slot = try submit_module.claim(&self.internal.state, now_ns);
            try submit_module.set_copy(slot, sql);
            return submit_module.add_copy(&self.internal.state, slot, copy);
        }

        /// Listens to a channel until `cancel` or `close`. The pool needs `Options.listener`.
        pub fn listen(self: *Self, channel: []const u8, listen_options: *const ListenOptions, now_ns: u64) ListenError!Handle {
            comptime options_module.check_listener(options);
            return listen_module.listen(&self.internal.state, channel, listen_options, now_ns);
        }

        /// Makes a slot, and gives a `slot_made` event with its place and a snapshot of the database at that place. So the program
        /// can copy the tables as they are there, and `replicate` then gives each change after it. The server holds the snapshot
        /// until `cancel` or `close`. Until then the pool has no other replication.
        pub fn make_slot(self: *Self, slot_options: *const MakeSlotOptions, now_ns: u64) ReplicateError!Handle {
            comptime options_module.check_replicated(options);
            return replicate_module.make_slot(&self.internal.state, slot_options, now_ns);
        }

        /// Gives the program each committed change of the tables in `Options.replicated`, until `cancel` or `close`. A program
        /// that has the final event of its last replication can start the next. What that event holds is not valid after this.
        pub fn replicate(self: *Self, replicate_options: *const ReplicateOptions, now_ns: u64) ReplicateError!Handle {
            comptime options_module.check_replicated(options);
            return replicate_module.replicate(&self.internal.state, replicate_options, now_ns);
        }

        /// The program has stored each change up to this position of a commit, so the server needs to keep none of them. It
        /// changes nothing once the replication has ended.
        pub fn confirm(self: *Self, handle: Handle, position: Position) error{UnknownPosition}!void {
            return replicate_module.confirm(&self.internal.state, handle, position);
        }

        /// Starts a transaction. The program must end it once, with `commit`, `rollback` or `abandon`.
        pub fn begin(self: *Self, begin_options: *const BeginOptions, now_ns: u64) SubmitError!Transaction {
            return submit_module.begin(&self.internal.state, begin_options, now_ns);
        }

        /// Starts a transaction inside another one, with a savepoint. It ends as any other, with one `commit`, `rollback` or
        /// `abandon`. When one of its statements fails, the transaction around it goes on. What it did is kept only when
        /// that one commits too. Until it ends, the program gives its statements to it alone.
        pub fn begin_in(self: *Self, transaction: Transaction, now_ns: u64) SubmitError!Transaction {
            return nested.begin(&self.internal.state, transaction, now_ns);
        }

        /// Runs a statement in a transaction. Those that the program submits together go out together.
        pub fn submit_in(self: *Self, transaction: Transaction, comptime S: type, parameters: S.Parameters, request: *const RequestOptions, now_ns: u64) SubmitError!Handle {
            const slot = try submit_module.claim(&self.internal.state, now_ns);
            const owner = try submit_module.find_innermost(&self.internal.state, transaction);
            var writer: core.Writer = .init(slot.memory);
            try set_part(slot, 0, S, &parameters, &writer);
            submit_module.set_statements(slot, 1);
            return submit_module.add_in(&self.internal.state, owner, slot, request);
        }

        /// Runs SQL that is known only at run time, in a transaction.
        pub fn submit_dynamic_in(self: *Self, transaction: Transaction, sql: []const u8, values: []const value.Value, request: *const RequestOptions, now_ns: u64) SubmitError!Handle {
            const slot = try submit_module.claim(&self.internal.state, now_ns);
            const owner = try submit_module.find_innermost(&self.internal.state, transaction);
            try submit_module.set_dynamic(slot, sql, values);
            return submit_module.add_in(&self.internal.state, owner, slot, request);
        }

        pub fn commit(self: *Self, transaction: Transaction, request: *const RequestOptions, now_ns: u64) CommitError!Handle {
            return submit_module.commit(&self.internal.state, transaction, request, now_ns);
        }

        /// Ends the transactions inside too, and gives no event for those that the program has not ended.
        pub fn rollback(self: *Self, transaction: Transaction, request: *const RequestOptions, now_ns: u64) error{TransactionEnded}!Handle {
            return submit_module.rollback(&self.internal.state, transaction, request, now_ns);
        }

        /// Rolls back, and gives no event for that. A transaction that has ended is no error here.
        pub fn abandon(self: *Self, transaction: Transaction, now_ns: u64) void {
            submit_module.abandon(&self.internal.state, transaction, now_ns);
        }

        /// Ends a request early. Its final event still comes, and it can say that the request ran. False when the
        /// request has ended.
        pub fn cancel(self: *Self, handle: Handle, now_ns: u64) bool {
            return submit_module.cancel(&self.internal.state, handle, now_ns);
        }

        /// Lets the pool read the next rows of a request with a manual flow, or give the next event of a COPY. False when
        /// the request has ended.
        pub fn more(self: *Self, handle: Handle) bool {
            return submit_module.more(&self.internal.state, handle);
        }

        /// Whether a request goes on, so that `take` has an event later. A caller asks when `take` gives null. A
        /// transaction that the program has not ended is no request.
        pub fn has_requests(self: *const Self) bool {
            return self.internal.state.has_requests();
        }

        /// The next event, or null. The slices of the last event are not valid after this.
        pub fn take(self: *Self) ?Event {
            return self.internal.state.take();
        }

        /// The next entry of the log, or null. The program can keep it.
        pub fn take_log(self: *Self) ?LogEntry {
            return self.internal.state.log.take();
        }

        /// Changes the password of each login that starts from now on. The sessions that run go on. It is also the answer to
        /// `credential_wanted`.
        pub fn set_password(self: *Self, password: []const u8) PasswordError!void {
            return self.internal.state.set_password(password);
        }

        /// The same with a token. When `valid_until_ns` has passed, the pool asks for another one at the next login. With
        /// null, it keeps the token until the server refuses it.
        pub fn set_token(self: *Self, token: []const u8, valid_until_ns: ?u64) TokenError!void {
            return self.internal.state.set_token(token, options.token_bytes, valid_until_ns);
        }

        /// Changes the certificate that each handshake shows from now on, before the last one expires. The sessions that run go
        /// on. The pool copies both texts. A P-256 key takes some microseconds, and one of RSA up to half a second.
        pub fn set_client_certificate(self: *Self, certificate: ClientCertificate) CertificateError!void {
            return client_identity.replace(&self.internal.state, &certificate);
        }

        pub fn status(self: *const Self) Status {
            return pool_status.status(&self.internal.state);
        }

        /// Whether an endpoint is a name, so that the caller must run `resolve`.
        pub fn has_names(self: *const Self) bool {
            return self.internal.state.has_names();
        }

        /// Ends each request and each connection. `closed` says when the last socket is gone, and until then `turn`
        /// has work. The final events of the requests wait for `take`.
        pub fn close(self: *Self, now_ns: u64) void {
            self.internal.state.close(now_ns);
        }

        pub fn closed(self: *const Self) bool {
            return self.internal.state.is_closed();
        }

        /// Writes the operations that the pool needs now, and returns their count. The caller starts each of them,
        /// and says how it ended with `complete`. With space for `operations_max`, none waits.
        pub fn turn(self: *Self, now: Now, operations: []Operation) usize {
            return self.internal.state.turn(now, operations);
        }

        pub inline fn complete(self: *Self, id: OperationId, result: *const Result, now: Now) void {
            self.internal.state.complete(id, result, now.monotonic_ns);
        }

        /// The time when `take` has an event or `turn` has work, if nothing completes before. Null for no such time.
        /// The caller asks after a `turn`, and waits only when the time is still to come.
        pub fn deadline(self: *const Self) ?u64 {
            return self.internal.state.deadline();
        }

        /// Whether `take` has an event, as of the last `turn`.
        pub fn has_event(self: *const Self) bool {
            return self.internal.state.has_event();
        }

        /// The time when `turn` has work, if nothing completes before. An event that waits for `take` does not count. It is
        /// for a caller that has told its program of the event already.
        pub fn turn_deadline(self: *const Self) ?u64 {
            return self.internal.state.turn_deadline();
        }

        fn set_part(slot: *RequestSlot, index: usize, comptime S: type, parameters: *const S.Parameters, writer: *core.Writer) SubmitError!void {
            const start = writer.index;
            S.write_parameters(writer, parameters) catch |err| return submit_module.submit_error(err);
            slot.parts[index] = .{
                .statement = .{ .declared = comptime index_of(options.statements, S) },
                .parameters = .{ .count = S.description.parameters.len, .bytes = writer.written()[start..] },
            };
        }
    };
}

fn check_load(comptime output_bytes: usize, comptime S: type) void {
    if (output_bytes < options_module.load_output_bytes(S)) @compileError("trompa: `output_bytes` is too small for this load");
}

/// The place of a statement in `Options.statements`.
fn index_of(comptime statements: []const type, comptime S: type) u8 {
    for (statements, 0..) |Declared, index| {
        if (Declared == S) return index;
    }
    @compileError("trompa: the statement is not in `Options.statements`: " ++ S.description.sql);
}

/// The parameters of one statement of a batch. A tuple keeps the type of a literal, which is not the one of the
/// statement. So this copies each field, and a field that is not there has its default.
fn parameters_of(comptime S: type, given: anytype) S.Parameters {
    if (@TypeOf(given) == S.Parameters) return given;
    inline for (comptime std.meta.fieldNames(@TypeOf(given))) |name| {
        if (!@hasField(S.Parameters, name)) @compileError("trompa: a statement of a batch has no parameter `" ++ name ++ "`: " ++ S.description.sql);
    }
    var parameters: S.Parameters = undefined;
    inline for (@typeInfo(S.Parameters).@"struct".fields) |field| {
        if (@hasField(@TypeOf(given), field.name)) {
            @field(parameters, field.name) = @field(given, field.name);
        } else {
            @field(parameters, field.name) = field.defaultValue() orelse @compileError("trompa: a statement of a batch lacks the parameter `" ++ field.name ++ "`: " ++ S.description.sql);
        }
    }
    return parameters;
}

comptime {
    // This runs the comptime block of `value`, which the C of stdx needs.
    _ = value;
}

test "a statement of a batch has the defaults of its parameters" {
    const S = value.Statement("SELECT $1, $2", struct { id: i64, name: []const u8 = "none" }, struct {});
    try std.testing.expectEqualDeep(S.Parameters{ .id = 1 }, parameters_of(S, .{ .id = 1 }));
    try std.testing.expectEqualDeep(S.Parameters{ .id = 1, .name = "x" }, parameters_of(S, .{ .id = 1, .name = "x" }));
}

test {
    _ = config_module;
    _ = @import("connection_set.zig");
    _ = @import("connection_url.zig");
    _ = @import("connections.zig");
    _ = credential_module;
    _ = event_module;
    _ = listen_module;
    _ = log_module;
    _ = request_slot;
    _ = @import("pool_options.zig");
    _ = @import("reconnect.zig");
    _ = @import("replica_choice.zig");
    _ = @import("pool_replica.zig");
    _ = @import("pool_position.zig");
    _ = replicate_module;
    _ = @import("rows.zig");
}
