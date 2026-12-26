//! Runs each example program against a simulated server on the loopback, and compares what it prints.
//!
//!     check_examples <backend> <root.pem> <one_query> <answer_later> <compare_and_swap> <load_items> <job_queue>
//!         <logs_and_traces> <token_login> <certificate_login> <read_from_replica> <follow_changes> <run_migrations>
//!         <nearest_shops> <order_with_coupon> <attached_client> <certificate of the client> <its key> <token>
//!
//! The programs get the server from the environment, as they get a real one. The servers run on this thread, and
//! another one starts the programs and waits for them.
const std = @import("std");
const loopback = @import("loopback");
const rotor = @import("rotor");
const sim = @import("sim");
const stdx = @import("stdx");
const trompa = @import("trompa");

const uuid_id = 2950;
const text_id = 25;
const int8_id = 20;
const int4_id = 23;
const timestamptz_id = 1184;
const point_id = 600;
/// The ids that this database gives to the types that it made.
const vector_id = 16_400;
const address_id = 16_410;

const first_id = "\x00" ** 15 ++ "\x01";
const second_id = "\x00" ** 15 ++ "\x02";
const record_place = 2;
const advance_place = 3;
const load_place = 4;
const add_place = 7;
const migration_place = script.len - 1;
const order_place = migration_place - 5;
/// The program adds two jobs, each in a transaction of its own.
const jobs_count = 2;
const item_columns: []const sim.script.Column = &.{ .{ .name = "id", .type_id = int8_id }, .{ .name = "name", .type_id = text_id }, .{ .name = "stock", .type_id = int4_id } };
/// The items in the binary format of COPY (docs/specs/copy.sgml, "Binary Format").
const item_data = "PGCOPY\n\xff\r\n\x00" ++ "\x00" ** 8 ++
    item_start ++ "\x01" ++ "\x00\x00\x00\x05anvil" ++ "\x00\x00\x00\x04\x00\x00\x00\x03" ++
    item_start ++ "\x02" ++ "\x00\x00\x00\x0arope, 10 m" ++ "\x00\x00\x00\x04\x00\x00\x00\x28" ++
    item_start ++ "\x03" ++ "\x00\x00\x00\x04bell" ++ "\x00\x00\x00\x04\x00\x00\x00\x00" ++ "\xff\xff";
const item_start = "\x00\x03" ++ "\x00\x00\x00\x08" ++ "\x00" ** 7;
/// A composite value has the count of its attributes, and the type of each before its value.
const shop_address = "\x00\x00\x00\x02" ++ "\x00\x00\x00\x19" ++ "\x00\x00\x00\x08Calle 11" ++ "\x00\x00\x00\x17" ++ "\x00\x00\x00\x04\x00\x00\x00\x06";
const script: []const sim.Answer = &.{
    .{
        .sql = "SELECT id, email, last_seen FROM users WHERE created_at >= $1 ORDER BY created_at LIMIT 20",
        .parameter_type_ids = &.{timestamptz_id},
        .columns = &.{ .{ .name = "id", .type_id = uuid_id }, .{ .name = "email", .type_id = text_id }, .{ .name = "last_seen", .type_id = timestamptz_id } },
        .rows = &.{ &.{ first_id, "ada@example.com", null }, &.{ second_id, "alan@example.com", "\x00" ** 8 } },
        .tag = "SELECT 2",
    },
    .{
        .sql = "SELECT email FROM users WHERE id = $1",
        .parameter_type_ids = &.{uuid_id},
        .columns = &.{.{ .name = "email", .type_id = text_id }},
        .rows = &.{&.{"ada@example.com"}},
        .tag = "SELECT 1",
    },
    .{
        .sql = "INSERT INTO advances (request_id, counter_id) VALUES ($1, $2)",
        .parameter_type_ids = &.{ uuid_id, uuid_id },
        .tag = "INSERT 0 1",
        .writes = true,
    },
    .{
        .sql = "UPDATE counters SET value = value + 1 WHERE id = $1 AND value = $2 RETURNING value",
        .parameter_type_ids = &.{ uuid_id, int8_id },
        .columns = &.{.{ .name = "value", .type_id = int8_id }},
        .rows = &.{&.{"\x00" ** 7 ++ "\x01"}},
        .tag = "UPDATE 1",
        .writes = true,
    },
    .{
        .sql = "COPY items (\"id\", \"name\", \"stock\") FROM STDIN (FORMAT binary)",
        .copy = .from_client,
        .columns = item_columns,
        .data = item_data,
        .writes = true,
    },
    .{ .sql = "SELECT \"id\", \"name\", \"stock\" FROM items", .columns = item_columns },
    .{
        .sql = "COPY items TO STDOUT (FORMAT csv, HEADER)",
        .copy = .to_client,
        .columns = item_columns,
        .rows = &.{ &.{"id,name,stock\n"}, &.{"1,anvil,3\n"}, &.{"2,\"rope, 10 m\",40\n"}, &.{"3,bell,0\n"} },
        .tag = "COPY 3",
    },
    .{ .sql = "INSERT INTO jobs (task) VALUES ($1)", .parameter_type_ids = &.{text_id}, .tag = "INSERT 0 1", .writes = true },
    .{
        .sql = "SELECT 1 AS sent FROM pg_notify($1, $2)",
        .parameter_type_ids = &.{ text_id, text_id },
        .columns = &.{.{ .name = "sent", .type_id = int4_id }},
        .rows = &.{&.{"\x00\x00\x00\x01"}},
        .tag = "SELECT 1",
        .notifies = .{ .channel = "jobs" },
    },
    .{
        .sql = "DELETE FROM jobs WHERE id = (SELECT id FROM jobs ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED) RETURNING task",
        .columns = &.{.{ .name = "task", .type_id = text_id }},
        .rows = &.{&.{"send the welcome mail"}},
        .tag = "DELETE 1",
        .writes = true,
    },
    .{ .sql = "UPDATE users SET name = $2 WHERE id = $1", .parameter_type_ids = &.{ uuid_id, text_id }, .tag = "UPDATE 1", .writes = true },
    .{
        .sql = "SELECT name FROM users WHERE id = $1",
        .parameter_type_ids = &.{uuid_id},
        .columns = &.{.{ .name = "name", .type_id = text_id }},
        .rows = &.{&.{"Ada"}},
        .tag = "SELECT 1",
    },
    .{
        .sql = "SELECT (CASE WHEN pg_is_in_recovery() THEN pg_last_wal_replay_lsn() ELSE pg_current_wal_insert_lsn() END - '0/0'::pg_lsn)::int8",
        .columns = &.{.{ .name = "int8", .type_id = int8_id }},
        .gives_position = true,
        .tag = "SELECT 1",
    },
    .{
        .sql = "INSERT INTO items (id, name, stock) VALUES ($1, $2, $3) ON CONFLICT (id) DO UPDATE SET stock = items.stock + excluded.stock",
        .parameter_type_ids = &.{ int8_id, text_id, int4_id },
        .tag = "INSERT 0 1",
        .writes = true,
    },
    // The ids of the types that the next statement names. The composite type has its attributes behind it.
    .{
        .sql = "SELECT NULL::point, NULL::vector, NULL::address, (NULL::address).*",
        .columns = &.{
            .{ .name = "point", .type_id = point_id },
            .{ .name = "vector", .type_id = vector_id },
            .{ .name = "address", .type_id = address_id },
            .{ .name = "street", .type_id = text_id },
            .{ .name = "number", .type_id = int4_id },
        },
    },
    .{
        .sql = "SELECT name, address, place FROM shops WHERE place <-> $1 < 2 ORDER BY taste <-> $2 LIMIT 3",
        .parameter_type_ids = &.{ point_id, vector_id },
        .columns = &.{ .{ .name = "name", .type_id = text_id }, .{ .name = "address", .type_id = address_id }, .{ .name = "place", .type_id = point_id } },
        .rows = &.{&.{ "La Puerta Falsa", shop_address, "\x40\x12" ++ "\x00" ** 6 ++ "\xc0\x52\x80" ++ "\x00" ** 5 }},
        .tag = "SELECT 1",
    },
    .{ .sql = "INSERT INTO orders (id, total) VALUES ($1, $2)", .parameter_type_ids = &.{ uuid_id, int4_id }, .tag = "INSERT 0 1", .writes = true },
    .{
        .sql = "INSERT INTO used_coupons (code, order_id) VALUES ($1, $2)",
        .parameter_type_ids = &.{ text_id, uuid_id },
        .failure = .{ .stage = .execute, .report = .{ .code = "23505", .message = "duplicate key value", .constraint = "used_coupons_pkey" } },
        .writes = true,
    },
    .{ .sql = "UPDATE orders SET total = total - 10 WHERE id = $1", .parameter_type_ids = &.{uuid_id}, .tag = "UPDATE 1", .writes = true },
    // The database has the first migration of the program.
    .{
        .sql = "SELECT max(version)::int8 FROM schema_versions",
        .columns = &.{.{ .name = "int8", .type_id = int8_id }},
        .rows = &.{&.{"\x00" ** 7 ++ "\x01"}},
        .tag = "SELECT 1",
    },
    .{ .sql = "INSERT INTO schema_versions (version) VALUES (2)", .tag = "INSERT 0 1", .writes = true },
    .{ .sql = "ALTER TABLE users ADD COLUMN last_seen timestamptz", .tag = "ALTER TABLE", .writes = true },
};
/// What the log of the server has when a program replicates.
const items: sim.replication_log.LogTable = .{
    .id = 1,
    .name = "items",
    .columns = &.{ .{ .name = "id", .type_id = int8_id, .is_key = true }, .{ .name = "name", .type_id = text_id }, .{ .name = "stock", .type_id = int4_id } },
};
const added: sim.replication_log.LogChange = .{
    .kind = .insert,
    .tables = &.{&items},
    .new = &.{ .{ .binary = "\x00" ** 7 ++ "\x01" }, .{ .binary = "anvil" }, .{ .binary = "\x00\x00\x00\x03" } },
};

/// The lines that each program prints, in the order of the arguments. Two calls of `answer_later` can end in either
/// order, so the order of the lines counts for nothing.
const outputs = [_][]const u8{
    "00000000-0000-0000-0000-000000000001 ada@example.com\n00000000-0000-0000-0000-000000000002 alan@example.com\n2 users\n",
    "ada@example.com\n200 \nada@example.com\n200 \n",
    "advanced\n",
    "3 items loaded\nid,name,stock\n1,anvil,3\n2,\"rope, 10 m\",40\n3,bell,0\n",
    // The script has one answer for each job that the program takes.
    "send the welcome mail\nsend the welcome mail\n",
    "time=N-N-NTN:N:N.NZ level=info msg=\"database connection\" connection=N server_process=N event=opened cause=null sqlstate=null\n" ++
        "time=N-N-NTN:N:N.NZ level=info msg=\"database connection\" connection=N server_process=N event=ended cause=closed sqlstate=null\n" ++
        "N bytes of spans for the collector\n",
    "ada@example.com\n",
    "ada@example.com\nada@example.com\n",
    "Ada\n",
    "put 1: anvil, 3 in stock\nsaved\n",
    "The database was at version 1, and is at version 2.\n",
    "La Puerta Falsa, Calle 11 6, at 4.5 -74\n1 shops\n",
    "duplicate key value\nordered, at the full price\n",
    "00000000-0000-0000-0000-000000000001 ada@example.com\n00000000-0000-0000-0000-000000000002 alan@example.com\n2 users\n",
};
/// The program that finds its server by its name.
const program_with_name = 1;
/// The program that prints times. Each number of its output is an `N` here.
const program_with_times = 5;
/// The program that logs in with a token, at a server of its own.
const program_with_token = 6;
/// The program that logs in with a certificate, at a server of its own.
const program_with_certificate = 7;
/// The program that has a primary and a replica.
const program_with_replica = 8;
/// The files that come after the programs.
const files_count = 3;
/// What `build/io.zig` writes in the file of the token.
const token = "ZXhhbXBsZQ.dG9rZW4";

const password = "pencil";
/// PostgreSQL's own count, which is the least that trompa takes by default.
const login_iterations = 4096;
const tick_ns = 10 * std.time.ns_per_ms;
/// The ticks in which the server receives the last word of the last program.
const last_ticks_max: usize = 100;
/// A program that needs longer is stuck.
const program_limit_ms = 30_000;

const loop_options: rotor.Loop.Options = .{ .operations = 256 };
var loop_memory: [rotor.Loop.memory_bytes(&loop_options)]u8 align(rotor.memory_alignment) = undefined;
var loop: rotor.Loop = undefined;
var server: loopback.Server = undefined;
var token_server: loopback.Server = undefined;
var certificate_server: loopback.Server = undefined;
var replica: loopback.Server = undefined;
var name_server: loopback.NameServer = undefined;
var identity: sim.certificates.Identity = undefined;
/// The authority that signed the certificate of the client.
var anchor_memory: [sim.certificates.root.len]u8 = undefined;
var anchors: [1]trompa.tls.Anchor = undefined;

/// What the two threads share.
const Shared = struct {
    init: std.process.Init,
    arguments: []const [:0]const u8,
    result: anyerror!void = {},
    has_ended: std.atomic.Value(bool) = .init(false),
};

pub fn main(init: std.process.Init) !void {
    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    if (arguments.len != 3 + outputs.len + files_count) return error.WrongArguments;
    const backend = std.meta.stringToEnum(rotor.Backend, arguments[1]) orelse return error.UnknownBackend;
    rotor.require_backend(backend) catch |err| {
        std.debug.print("this machine cannot run {s}: {t}\n", .{ arguments[1], err });
        return err;
    };
    const crypto = stdx.crypto.init(stdx.platform.CpuFeatures.detect(), .{ .ptr = @constCast(&init.io), .fillFn = fill });
    try identity.load(crypto, .good);
    try loop.init(&loop_memory, &loop_options);
    const server_tls: @FieldType(loopback.server.Options, "tls") = .{ .crypto = crypto, .options = .{ .identity = &identity } };
    const with_password: sim.server.Options = .{ .login = .{ .password = password, .iterations = login_iterations } };
    try server.init(&loop, .{ .script = script, .session = with_password, .tls = server_tls });
    try token_server.init(&loop, .{ .script = script, .session = .{ .token = .{ .form = .oauth, .text = token } }, .tls = server_tls, .tag = loopback.constants.other_server_tag });
    var asks_certificate = server_tls;
    asks_certificate.?.options.clients = .{ .anchors = try trompa.tls.read_anchors(sim.certificates.root, .web, &anchor_memory, &anchors) };
    try certificate_server.init(&loop, .{ .script = script, .session = .{ .needs_client_certificate = true }, .tls = asks_certificate, .tag = loopback.constants.third_server_tag });
    try replica.init(&loop, .{ .script = script, .session = .{ .login = with_password.login, .is_standby = true }, .tls = server_tls, .database = &server.database, .tag = loopback.constants.replica_tag });
    try name_server.init(&loop, .{ .name = sim.certificates.host, .ipv4 = loopback.constants.loopback_ipv4 });

    server.database.log.slot = .{ .name = "search", .confirmed = 1 };
    server.database.log.publication = "items";
    server.database.log.commit(&.{added});

    var shared: Shared = .{ .init = init, .arguments = arguments };
    const thread = try std.Thread.spawn(.{}, run_programs, .{&shared});
    try serve(init.io, &shared);
    thread.join();
    try shared.result;
    for ([_]usize{ record_place, advance_place, load_place, order_place, migration_place }) |place| {
        if (server.database.committed[place] != 1) return error.NotCommittedOnce;
    }
    // The coupon did not work, so the price stays as it was.
    if (server.database.committed[order_place + 2] != 0) return error.PriceReduced;
    if (server.database.committed[add_place] != jobs_count) return error.JobsNotAdded;
    if (replica.connections == 0) return error.ReplicaNotUsed;
    if (!is_confirmed()) return error.ChangesNotConfirmed;
}

fn fill(pointer: *anyopaque, bytes: []u8) void {
    const io: *std.Io = @ptrCast(@alignCast(pointer));
    io.randomSecure(bytes) catch |err| std.debug.panic("no entropy: {t}", .{err});
}

/// Runs the servers until the programs have ended.
fn serve(io: std.Io, shared: *Shared) !void {
    while (!shared.has_ended.load(.acquire)) try serve_once(io);
    // The last word of a program can still be on its way when the program has ended.
    for (0..last_ticks_max) |_| if (!is_confirmed()) try serve_once(io);
}

fn serve_once(io: std.Io) !void {
    const servers = [_]*loopback.Server{ &server, &token_server, &certificate_server, &replica };
    var events: [64]rotor.Event = undefined;
    const now_ns: u64 = @intCast(std.Io.Clock.awake.now(io).nanoseconds);
    for (servers) |one| try one.drive(now_ns);
    const count = try loop.tick(&events, tick_ns);
    for (events[0..count]) |event| {
        for (servers) |one| {
            if (try one.apply(event, now_ns)) break;
        } else if (!try name_server.apply(event)) return error.UnexpectedEvent;
    }
}

/// Whether the program that follows the changes has confirmed each of them.
fn is_confirmed() bool {
    return server.database.log.slot.?.confirmed == server.database.log.end;
}

fn run_programs(shared: *Shared) void {
    shared.result = for (outputs, 0..) |expected, index| {
        run_program(shared, index, expected) catch |err| break err;
    } else {};
    shared.has_ended.store(true, .release);
}

/// Says where the server of this program is, and how it logs in.
fn set_server(shared: *const Shared, index: usize, environment: *std.process.Environ.Map) !void {
    const allocator = shared.init.arena.allocator();
    if (index == program_with_name) {
        return environment.put("DATABASE_URL", try std.fmt.allocPrint(allocator, "postgres://app:{s}@{s}:{d}?sslrootcert={s}", .{ password, sim.certificates.host, server.port, shared.arguments[2] }));
    }
    const has_replica = index == program_with_replica;
    try environment.put("PGHOST", if (has_replica) sim.certificates.host ++ "," ++ sim.certificates.host else sim.certificates.host);
    try environment.put("PGHOSTADDR", if (has_replica) "127.0.0.1,127.0.0.1" else "127.0.0.1");
    try environment.put("PGPORT", switch (index) {
        program_with_replica => try std.fmt.allocPrint(allocator, "{d},{d}", .{ replica.port, server.port }),
        program_with_token => try std.fmt.allocPrint(allocator, "{d}", .{token_server.port}),
        program_with_certificate => try std.fmt.allocPrint(allocator, "{d}", .{certificate_server.port}),
        else => try std.fmt.allocPrint(allocator, "{d}", .{server.port}),
    });
    try environment.put("PGUSER", "app");
    try environment.put("PGSSLROOTCERT", shared.arguments[2]);
    const files = shared.arguments[shared.arguments.len - files_count ..];
    if (index == program_with_certificate) {
        try environment.put("PGSSLCERT", files[0]);
        return environment.put("PGSSLKEY", files[1]);
    }
    try environment.put("PGPASSWORD", password);
    if (index == program_with_token) try environment.put("PGTOKENFILE", files[2]);
}

fn run_program(shared: *const Shared, index: usize, expected: []const u8) !void {
    const allocator = shared.init.arena.allocator();
    var environment: std.process.Environ.Map = .init(allocator);
    try environment.put("ROTOR_BACKEND", shared.arguments[1]);
    try environment.put("NAME_SERVER_PORT", try std.fmt.allocPrint(allocator, "{d}", .{name_server.port}));
    try set_server(shared, index, &environment);

    const path = shared.arguments[3 + index];
    const result = try std.process.run(allocator, shared.init.io, .{
        .argv = &.{path},
        .environ_map = &environment,
        .timeout = .{ .duration = .{ .raw = .fromMilliseconds(program_limit_ms), .clock = .awake } },
    });
    const has_succeeded = result.term == .exited and result.term.exited == 0;
    const printed = if (index == program_with_times) try hide_numbers(allocator, result.stderr) else result.stderr;
    if (has_succeeded and std.mem.eql(u8, try sort_lines(allocator, printed), try sort_lines(allocator, expected))) return;
    std.debug.print("{s} ended with {any}, and printed:\n{s}\n", .{ path, result.term, result.stderr });
    return error.ExampleFailed;
}

fn hide_numbers(allocator: std.mem.Allocator, text: []const u8) ![]const u8 {
    var hidden: std.ArrayList(u8) = .empty;
    for (text, 0..) |byte, index| {
        const is_in_number = std.ascii.isDigit(byte) and index > 0 and std.ascii.isDigit(text[index - 1]);
        if (!is_in_number) try hidden.append(allocator, if (std.ascii.isDigit(byte)) 'N' else byte);
    }
    return hidden.items;
}

fn sort_lines(allocator: std.mem.Allocator, text: []const u8) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.splitScalar(u8, text, '\n');
    while (parts.next()) |line| try lines.append(allocator, line);
    std.mem.sort([]const u8, lines.items, {}, is_before);
    return std.mem.join(allocator, "\n", lines.items);
}

fn is_before(_: void, first: []const u8, second: []const u8) bool {
    return std.mem.order(u8, first, second) == .lt;
}
