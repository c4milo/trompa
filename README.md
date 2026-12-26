# trompa

[![CI](https://github.com/c4milo/trompa/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/c4milo/trompa/actions/workflows/ci.yml?query=branch%3Amain)
[![Release](https://img.shields.io/github/v/release/c4milo/trompa)](https://github.com/c4milo/trompa/releases/latest)
[![Zig 0.16.0](https://img.shields.io/badge/zig-0.16.0-f7a41d.svg)](https://ziglang.org/download/)
[![PostgreSQL 15 to 19](https://img.shields.io/badge/postgresql-15%20to%2019-336791.svg)](#at-a-glance)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)

trompa is a PostgreSQL client library for Zig programs that run an event loop. You submit a query, the loop runs
on, and the result arrives as an event.

When a connection dies in the middle of a commit, the commit may or may not have happened. trompa tells you which
of these it knows: `committed`, `not_committed` or `unknown`. It never sends a write again by itself.

> [!NOTE]
> Until 1.0, a minor version can change the API. The [notes of each release](https://github.com/c4milo/trompa/releases)
> say what your program must change.

The name is Spanish for an elephant's trunk. The elephant is PostgreSQL's animal.

## Why trompa

- **It never blocks your loop.** Each call returns at once. One thread can serve many callers while their queries
  run.
- **It tells you what a commit did.** trompa claims `committed` or `not_committed` only when it has proof. A model in
  TLA+ and tests against real servers, killed in the middle of a commit, check that claim.
- **A statement is a type.** Its parameters and its rows are Zig structs. trompa compares them with the server's
  types before the statement runs, so a wrong type cannot change data.
- **It is secure by default.** TLS 1.3 checks the certificate and the host name. trompa never falls back to
  cleartext, and it refuses MD5. It sends a password as it is only when you ask for that.
- **Its memory is fixed.** trompa allocates nothing. The size of a pool is known when your program compiles.
- **The server is not trusted.** A bad message is an error and never a crash. Proofs cover the decoder and the
  state machine.

## At a glance

| | |
| --- | --- |
| PostgreSQL | 15, 16, 17, 18 and 19, with protocol 3.0 and 3.2 |
| Security | TLS 1.3, with trusted authorities or pinned keys. SCRAM-SHA-256 and SCRAM-SHA-256-PLUS. Client certificates. Tokens of OAuth |
| Queries | Prepared statements, batches in one round trip, transactions and transactions inside them, SQL built at run time, and scripts for migrations |
| Many rows | COPY in both directions: rows as Zig structs into a table, and text or CSV into a table and out of it |
| Migrations | Your program holds its SQL migrations and applies the missing ones in order. Two copies can start together |
| Notifications | LISTEN and NOTIFY, on a connection of its own that comes back after a loss |
| Logical replication | Each committed change of your tables as a typed event, or of tables known only at run time. A first copy with no gap. A guard for the disk of the server |
| Types | [35 types of PostgreSQL](#types), arrays, NULL, and the [types that your database adds](#types-that-your-database-adds): enums, composite types, `hstore` and the vectors of pgvector |
| Control | A timeout on each request, cancel, and a flow that waits until you ask for more rows |
| Pool | A fixed count of connections, with health checks, reconnects and failover to another server. It also works through PgBouncer |
| Replicas | Reads from read-only replicas, also right after a write that they must see |
| Errors | The SQLSTATE, the message, and the name of the constraint, the table and the column |
| Systems | Linux 6.17 or later on x86-64 and arm64, with io_uring or epoll. macOS on arm64, with kqueue |
| Names | A server is an address or a name. `/etc/hosts` and DNS give its addresses |
| Dependencies | [rotor](https://github.com/c4milo/rotor) for the event loop, [stdx](https://github.com/c4milo/stdx) for TLS and hashes, and [cocuyo](https://github.com/c4milo/cocuyo) for DNS. Zig fetches them with trompa |

## Quick start

You need Zig 0.16.0 and Docker. First start a server with two users:

```bash
docker run --detach --rm --name trompa-demo --publish 127.0.0.1:5432:5432 --env POSTGRES_PASSWORD=secret postgres:18
docker exec trompa-demo sh -c 'until pg_isready --quiet --host localhost; do sleep 1; done'
docker exec --interactive trompa-demo psql --username postgres <<'SQL'
CREATE TABLE users (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  last_seen timestamptz
);
INSERT INTO users (email) VALUES ('ada@example.com'), ('grace@example.com');
SQL
```

Then build the examples, and run the one that reads those users:

```bash
git clone https://github.com/c4milo/trompa
cd trompa
zig build examples
PGHOST=localhost PGUSER=postgres PGPASSWORD=secret PGSSLMODE=disable ./zig-out/bin/one_query
```

It prints the id and the email of each user, and then `2 users`. `docker stop trompa-demo` removes the server.

> [!WARNING]
> `PGSSLMODE=disable` turns TLS off, because the server of this demo has no certificate. Use it on your own machine
> alone. Without it, the examples check the server's certificate against the file that `PGSSLROOTCERT` names.

## Install

Add trompa to your `build.zig.zon`:

```bash
zig fetch --save git+https://github.com/c4milo/trompa#v0.5.0
```

Then add its modules to your program in `build.zig`. `target`, `optimize` and `exe` are the names that `zig init`
gives:

```zig
const trompa = b.dependency("trompa", .{ .target = target, .release = optimize != .Debug });
exe.root_module.addImport("rotor", trompa.module("rotor"));
exe.root_module.addImport("trompa", trompa.module("trompa"));
exe.root_module.addImport("trompa_rotor", trompa.module("trompa_rotor"));
```

- **`trompa`** holds statements, types, errors and the pool. **`trompa_rotor`** holds the client, which runs a pool
  on an event loop. **`rotor`** is that event loop.
- **Assertions stay on.** trompa builds in Debug or in ReleaseSafe, and `.release` selects ReleaseSafe.

<details>
<summary>Your program already has a rotor of its own</summary>

Two versions of rotor do not link into one program. So give yours to trompa, and import it as before:

```zig
@import("trompa").use_rotor(trompa.module("trompa_rotor"), rotor.module("rotor"));
exe.root_module.addImport("rotor", rotor.module("rotor"));
```

A program with another event loop passes `.client = false` to `b.dependency`. It then gets the module `trompa`
alone, and Zig does not fetch rotor and cocuyo.

</details>

## Use

These pieces are from [one_query.zig](examples/one_query.zig), a whole program.

**Declare the statement.** Its type holds the SQL, the parameters and the columns:

```zig
const UsersSince = trompa.Statement(
    "SELECT id, email, last_seen FROM users WHERE created_at >= $1 ORDER BY created_at LIMIT 20",
    struct { since: trompa.Timestamp },
    struct { id: trompa.Uuid, email: []const u8, last_seen: ?trompa.Timestamp },
);
```

**Declare the client.** It is a pool of connections that lists its statements. Its size is known when your program
compiles, so it can be a global variable:

```zig
const Client = trompa_rotor.Client(.{ .statements = &.{UsersSince}, .connections = 1, .requests = 4 });

var client: Client = undefined;
```

**Start it.** `init` is what Zig gives to `main`, and `loop` is a `rotor.Loop`.
[common.zig](examples/common.zig) starts the loop, and reads the server, the user and the password from the
environment:

```zig
try client.init(.{ .io = init.io, .loop = &loop, .config = settings.config });
```

The settings can also come from a `postgres://` URL. `anchors` are the certificate authorities that the program trusts:

```zig
settings.url = try trompa.ConnectionUrl.parse(text, &settings.url_texts);
const anchors = if (settings.url.needs_anchors()) try settings.read_anchors(init, settings.url.root_certificates) else &.{};
settings.config = settings.url.config(anchors);
```

trompa checks the server's certificate unless the URL says `sslmode=disable`. It refuses `sslmode=prefer`, which lets
a client fall back to cleartext.

A server on the same machine can be reached through its Unix socket. Its directory then stands for the host, as in
`postgres://app@/shop?host=/var/run/postgresql`. PostgreSQL has no TLS there, so trompa uses none. Give it a directory
that no other user can write to, because nothing else proves which program listens there.

**Submit a request.** The call copies the parameters and returns at once. A request without a `timeout` has 30
seconds:

```zig
_ = try client.submit(UsersSince, .{ .since = since }, .{ .timeout = .fromSeconds(10) });
```

**Wait for the events.** A request gives zero or more `rows` events, and then exactly one `done` or `failed`. `wait`
runs the loop until the next event, and returns null when no request is left:

```zig
while (try client.wait()) |event| switch (event.kind) {
    // `row.email` points into the client's memory, and is valid until the next `wait`.
    .rows => |rows| while (try rows.next(UsersSince)) |row| {
        std.debug.print("{f} {s}\n", .{ row.id, row.email });
    },
    .done => |done| std.debug.print("{d} users\n", .{done.rows_affected}),
    .failed => |failure| {
        std.debug.print("failed: {t}, {t}\n", .{ failure.cause, failure.outcome });
        // A request waits for a connection until its deadline. When it found none, this says why.
        if (failure.connect) |connect| std.debug.print("no connection: {t}\n", .{connect.cause});
    },
};
try client.finish();
```

**In a server,** the loop also has the sockets of your callers. So your program runs the loop itself, and gives each
of the loop's events to its owner:

```zig
loop.wait_until(client.drive());
const count = try loop.tick(&events, rotor.constants.wait_ns_max);
for (events[0..count]) |event| {
    if (client.apply(event)) continue;
    // The server takes its own events here.
}
while (client.take()) |event| try on_event(event);
```

**When other libraries use the loop too,** such as an HTTP server and a resolver, give all of them a rotor reactor.
With the option `.reactor = .attached`, the client takes its own events, and makes a task of your program run when
an event is there. The task calls `take` until it gives null:

```zig
try program.client.init(.{
    .io = init.io,
    .place = .{
        .loop = program.reactor.shared(),
        .group = try program.reactor.reserve_scheduling_group(client_shares),
        .task = &program.events,
    },
    .config = program.settings.config,
});
```

The group has shares of the loop's time, so work of the database does not hold up the other parts.
[attached_client.zig](examples/attached_client.zig) is a whole program.

Give each request a `token`, such as the index of its caller. Each event of the request carries that token back.

| Example | Shows |
| --- | --- |
| [one_query.zig](examples/one_query.zig) | One query and its rows |
| [attached_client.zig](examples/attached_client.zig) | One query on a loop that other libraries use too |
| [answer_later.zig](examples/answer_later.zig) | Many callers on one loop, as in an HTTP server, with cancel |
| [compare_and_swap.zig](examples/compare_and_swap.zig) | A transaction that takes effect once, also when a connection dies in its commit |
| [order_with_coupon.zig](examples/order_with_coupon.zig) | A transaction inside another one, for a part that is allowed to fail |
| [load_items.zig](examples/load_items.zig) | Many rows into a table with COPY, and the table as CSV |
| [job_queue.zig](examples/job_queue.zig) | A queue of jobs in a table, with workers that wake up when a job comes |
| [logs_and_traces.zig](examples/logs_and_traces.zig) | What to give to your log and your tracer |
| [token_login.zig](examples/token_login.zig) | A login with a token of an identity provider, and a new one when its time is over |
| [certificate_login.zig](examples/certificate_login.zig) | A login with a certificate and no password, and a new certificate while the program runs |
| [read_from_replica.zig](examples/read_from_replica.zig) | A write on the primary, and a read from a replica that sees it |
| [follow_changes.zig](examples/follow_changes.zig) | A search index that follows a table |
| [run_migrations.zig](examples/run_migrations.zig) | Database migrations, before the program does anything else |
| [nearest_shops.zig](examples/nearest_shops.zig) | A composite type, a vector of pgvector, and a type of the program's own |

### Settings of each connection

A connection can start with settings of PostgreSQL. They cost no round trip:

```zig
settings.config.settings = &.{
    .{ .name = "search_path", .value = "shop, public" },
    // A migration that waits for a table holds up each query that comes after it.
    .{ .name = "lock_timeout", .value = "2s" },
};
```

When no setting does what you need, put SQL in `config.session_sql`. It runs once on each connection, before the first
request.

### PgBouncer and other poolers

trompa has a pool of its own, so most programs need no pooler. When yours connects through
[PgBouncer](https://www.pgbouncer.org), it needs version 1.21 or later, and one line in its configuration:

```ini
track_extra_parameters = IntervalStyle, statement_timeout
```

Without that line, PgBouncer refuses the connection, because trompa asks for a statement timeout of 30 seconds. You can
also set `config.statement_timeout_ms = 0`. The timeout of each request still works then.

With `pool_mode = transaction`, do not use `listen`, `session_sql` or a `SET` without `LOCAL`: another client can get
your session. [The design](docs/design.md#behind-a-connection-pooler) says what else changes.

### Transactions

The statements of a transaction take effect together, or none of them does. `begin` starts one, and `commit` or `rollback`
ends it. No call waits for the server, so you can submit all of it at once.

A transaction can hold another one, for a part that is allowed to fail. When a statement of the inner one fails, only the
inner one is undone. Here an order goes through without its discount when somebody used the coupon before:

```zig
const outer = try client.begin(.{});
errdefer client.abandon(outer);
_ = try client.submit_in(outer, AddOrder, .{ .id = id, .total = 80 }, .{});

// The coupon and the lower price happen together, or neither of them does.
const inner = try client.begin_in(outer);
_ = try client.submit_in(inner, UseCoupon, .{ .code = code, .order_id = id }, .{});
_ = try client.submit_in(inner, ReducePrice, .{ .id = id }, .{});
const inner_end = try client.commit(inner, .{});

const outer_end = try client.commit(outer, .{});
```

The event of `inner_end` says whether the inner part is kept: `done`, or `failed`. Nothing is committed before the outer
transaction commits. In SQL this is a savepoint, and trompa sends the commands for it.
[order_with_coupon.zig](examples/order_with_coupon.zig) is the whole program.

### Many rows at once

COPY is PostgreSQL's command for many rows. It is the fastest way to fill a table, because the client waits for no
answer between two rows. Describe the table once. The name of each field is the name of its column:

```zig
const Item = struct { id: i64, name: []const u8, stock: i32 };
/// The name of each field is the name of its column.
const LoadItems = trompa.Load("items", Item);
```

Then submit the load. trompa does not take all rows at once, because each connection sends from a buffer of a fixed
size, 32 KiB by default. A `copy_writable` event says that this buffer has free space now. It gives you a writer that
puts rows there, and the event comes again once the socket has taken them:

```zig
var next: usize = 0;
_ = try client.submit_load(LoadItems, .{ .timeout = .fromSeconds(60) });
while (try client.wait()) |event| switch (event.kind) {
    // The send buffer has free space. `put` is false when the next row does not fit.
    .copy_writable => |writer| {
        while (next < items.len and try writer.put(LoadItems, items[next])) next += 1;
        if (next == items.len) writer.finish();
    },
    .done => |done| return done.rows_affected,
    .failed => |failure| return report(&failure),
    else => unreachable,
};
```

The table gets every row or none of them. trompa compares the types of the columns before the first row goes out.

`submit_copy` runs a COPY that you write yourself, with a file format such as CSV. It takes data from your program or
gives you that of the server. [load_items.zig](examples/load_items.zig) does both.

### News from other sessions

A program often waits for a change that another program makes, such as a new job in a table. It can ask the server
again and again, or it can let the server tell it. PostgreSQL has two commands for this. `LISTEN` says which channel a
session wants to hear, and `NOTIFY` sends a short text to all who hear that channel.

Turn on `.listener`, and add `trompa.Notify` when the program also sends:

```zig
/// `listener` gives the client one connection more, which hears the notifications.
const Client = trompa_rotor.Client(.{ .statements = &.{ AddJob, TakeJob, trompa.Notify }, .connections = 2, .requests = 8, .listener = true });
```

Send the notification in the same batch as the change. The two then commit together, so whoever hears it finds the
row:

```zig
_ = try client.submit_batch(.{ .{ AddJob, .{ .task = task } }, .{ trompa.Notify, .{ .channel = "jobs" } } }, .{});
```

The other program calls `client.listen("jobs", .{})`. From then on, its events have two more kinds:

- **`listening`** comes when the server has the `LISTEN`, and again after each reconnect.
- **`notification`** comes for each `NOTIFY`, with its `channel` and its `payload`.

> [!IMPORTANT]
> PostgreSQL keeps no notification for a session that is gone. So read the table at each `listening` too, and not at
> each `notification` alone. Then a program misses no change, also when its connection was lost.

[job_queue.zig](examples/job_queue.zig) is a whole program of this kind. Its workers never take the same job.

### Logs and traces

trompa writes no log of its own, and it calls none of your functions. It keeps what happened, and you take it.

The last event of each request has a `span`. It holds the SQL, the server, and four times: when you submitted the
request, when a connection took it, when the first answer came, and when it ended. So you see whether a slow request
waited for the server or for a free connection.

Give these values to the tracer of your program. With `stdx.trace` of [stdx](https://github.com/c4milo/stdx), which
writes the format of [OpenTelemetry](https://opentelemetry.io), that is one call when the request has ended:

```zig
var span: ReadUserSpan = .start(&tracer, null, timing.submitted_ns);
span.end(&.{ .time = timing.ended_ns, .status = if (failure == null) .unset else .err }, .{
    .@"db.system.name" = "postgresql",
    .@"db.query.text" = timing.sql,
    .@"server.address" = if (timing.endpoint) |index| settings.config.endpoints[index].certificate_name() else null,
    .@"error.type" = if (failure) |failed| @tagName(failed.cause) else null,
    .@"db.response.status_code" = if (sqlstate) |*text| @as([]const u8, text) else null,
    // How long the request waited for a connection.
    .@"shop.waited_ns" = if (timing.sent_ns) |sent_ns| sent_ns - timing.submitted_ns else null,
});
```

`take_log` says what happened to the connections: each one that opened, failed to start or ended, and why. Take the
entries each time that you take events, and give them to your log. With `stdx.log`, an entry is one record, with a name
for each value:

```zig
while (client.take_log()) |entry| {
    const sqlstate = if (entry.server) |server| server.sqlstate.to_text() else null;
    const fields = .{
        .connection = entry.connection,
        .server_process = entry.process_id,
        .event = std.meta.activeTag(entry.kind),
        .cause = cause_of(&entry),
        .sqlstate = if (sqlstate) |*text| @as([]const u8, text) else null,
    };
    switch (entry.level()) {
        .err, .warn => logger.warn(&stamp_of(entry.at_ns), "database connection", fields),
        .info, .debug => logger.info(&stamp_of(entry.at_ns), "database connection", fields),
    }
}
```

This writes lines such as these:

```text
time=2026-12-24T06:33:12.482Z level=info msg="database connection" connection=0 server_process=4711 event=opened cause=null sqlstate=null
time=2026-12-24T06:41:50.017Z level=warn msg="database connection" connection=0 server_process=4711 event=ended cause=lost sqlstate=null
```

Neither one holds a password or a parameter. The server's own message can hold a value from a table, so the record has
its code alone. `cause_of` and `stamp_of` are functions of the example below. If your program uses Zig's `std.log`, the
format `{f}` writes an entry as one line of text.

When a query fails, write a record with the identifier of its trace. You then find the trace from the log:

```zig
if (failure) |failed| logger.warn(&stamp_of(timing.ended_ns), "query failed", .{
    .cause = failed.cause,
    .trace_id = stdx.log.Hex{ .bytes = &span.context.trace_id },
});
```

[logs_and_traces.zig](examples/logs_and_traces.zig) is a whole program that does all this.

### Tokens and passwords that change

An identity provider gives you a token that lasts for some minutes or hours. Write in the configuration that you log in
with one:

```zig
config.auth = .{ .token = .{ .form = .oauth } };
```

trompa then asks for the token when it opens a connection. It does not talk to the provider: you get the token, from
the network or from a file, and you give it when you have it. Your other requests wait in the queue.

```zig
.credential_wanted => {
    const text = try std.Io.Dir.cwd().readFile(init.io, token_path, &token_text);
    try client.set_token(std.mem.trimEnd(u8, text, "\n"), .{ .valid_for = .fromSeconds(15 * 60) });
},
```

trompa keeps the token until its time is over or the server refuses it, and then it asks again. The connections that are
open go on. There are two forms:

- **`.oauth`** is for PostgreSQL 18 and later, with a module on the server that checks the token.
- **`.password_in_clear_text`** sends the token in the place of a password. It is for a server that takes tokens so, or
  that checks a password with PAM or LDAP. trompa checks the server's certificate first.

For a password that changes, set `.auth = .{ .scram = .{ .password = null } }` and answer with `set_password`.
[token_login.zig](examples/token_login.zig) is a whole program.

### Client certificates

Some servers know a program by its certificate. PostgreSQL has the method `cert` for that. Give trompa the texts of two
PEM files, the certificate and its key:

```zig
config.auth = .certificate;
config.client_certificate = try settings.read_client_certificate(init);
```

```zig
return .{
    .certificates = try directory.readFile(init.io, certificates_path, &settings.client_certificates),
    .key = try directory.readFile(init.io, key_path, &settings.client_key),
};
```

When your server wants a password too, keep `config.auth = .{ .scram = ... }` and set `client_certificate` beside it. In
a `postgres://` URL, `sslcert` and `sslkey` are the paths of the two files. Your program reads them, and `init` gives an
error when it did not.

A certificate expires. Give trompa the new one before that. The open connections stay, and each new one shows it:

```zig
if (try settings.read_client_certificate(init)) |renewed| try client.set_client_certificate(renewed);
```

Use a P-256 key when you can choose. trompa checks each key before it uses it, and your loop waits for that. A P-256 key
takes microseconds. An RSA key takes about 70 ms with 2,048 bits, and half a second with 4,096.

- **The key has no passphrase.** Its file begins with `BEGIN PRIVATE KEY` or `BEGIN EC PRIVATE KEY`. When yours begins
  with `BEGIN RSA PRIVATE KEY`, convert it: `openssl pkcs8 -topk8 -nocrypt -in old.key -out new.key`.
- **When the server refuses your certificate,** the client tries again, and your requests wait until their deadline.
  `failure.connect` then has the reason, such as `certificate_expired`. `client.status().last_failure` has it at once.

[certificate_login.zig](examples/certificate_login.zig) is a whole program.

### Reads from replicas

A replica is a copy of your server that only reads. Reads that go there leave the primary more time for writes. Give your
client some connections for them:

```zig
const Client = trompa_rotor.Client(.{
    .statements = &.{ Rename, ReadName },
    .connections = 2,
    .replica_connections = 2,
    .requests = 4,
});
```

Name all your servers in the configuration, as in `postgres://app:secret@db-1.example.com,db-2.example.com/shop`. trompa
asks each server whether it is the primary, so their order does not matter, and it finds them again after a failover. A
request goes to the primary unless you write `.server = .replica`. While no replica works, the primary answers. Set
`without_replica` to `.wait` when it must not.

A replica gets each change a little later than the primary. So a page can miss what its user has just saved. To prevent
that, ask the write for its position in the log of the server:

```zig
const rename = try client.submit(Rename, .{ .id = id, .name = "Ada" }, .{ .wants_position = true });
```

Then give the position to the read:

```zig
.done => |done| if (event.handle == rename) {
    // The replica answers when it has the log up to that position. If not, the primary answers.
    const server: trompa.ServerRole = if (done.position == null) .primary else .replica;
    _ = try client.submit(ReadName, .{ .id = id }, .{ .server = server, .after = done.position });
},
```

You get one answer, and it has the write. The replica says how far it is in the round trip of the read, so this costs
no time. A position is a number: you can keep it with the session of a user, for the reads of the next page.
[read_from_replica.zig](examples/read_from_replica.zig) is a whole program.

### Database migrations

Your tables change over time. Write each change as a SQL file, and give the files to your program in their order:

```zig
const Migrations = trompa_rotor.SchemaVersions(&.{
    @embedFile("migrations/1_create_users.sql"),
    @embedFile("migrations/2_add_last_seen.sql"),
}, .{});
```

When your program starts, it runs the migrations that the database does not have:

```zig
switch (try Migrations.run(&client, .migrate, .fromSeconds(60))) {
    .version => |version| std.debug.print("The database was at version {d}, and is at version {d}.\n", .{ version.before, version.now }),
    // A newer copy of the program has been here.
    .newer => |version| {
        std.debug.print("The database is at version {d}, and this program knows only {d}.\n", .{ version, Migrations.latest });
        return error.ProgramTooOld;
    },
    // The migration changed nothing. Those before it stay.
    .failed => |failed| {
        const reason = if (failed.failure.server) |server| server.message else @tagName(failed.failure.cause);
        std.debug.print("Migration {d} failed: {s}\n", .{ failed.version, reason });
        return error.MigrationFailed;
    },
}
```

- **trompa keeps the version in a table**, `schema_versions`. A migration and its version commit together, so one that
  fails changes nothing.
- **Many copies of your program can start together.** Each migration runs once, and the other copies wait for it.
- **There are no down migrations.** To undo a change, write a new migration. Never change one that a database has.

[run_migrations.zig](examples/run_migrations.zig) is a whole program. [The design](docs/design.md#versions-of-a-schema)
has each rule.

### Follow the changes of a table

Your search index or your cache must follow a table. Your program can ask for new rows again and again, or PostgreSQL
can send it each change after the commit, in the order of the commits. PostgreSQL calls this logical replication. It
needs two things in the database, which you make once:

- A **publication** names the tables: `CREATE PUBLICATION items FOR TABLE items`.
- A **slot** remembers how far your program is: `SELECT pg_create_logical_replication_slot('search', 'pgoutput')`.

The server also needs the settings `wal_level = logical` and `max_slot_wal_keep_size`, and your user needs the right
`REPLICATION`. Then say which columns you want. The first struct is the primary key, and the second one is the row:

```zig
const Items = trompa.Replicated("items", struct { id: i64 }, struct { id: i64, name: []const u8, stock: i32 });
```

Give the table to your client with `.replicated = &.{Items}`, and start:

```zig
const handle = try client.replicate(.{ .slot = "search", .publication = "items" });
```

Each change is an event:

```zig
.replicating => index.start_again(),
.change => |change| switch (change.kind) {
    // `.table` comes only to a client with `replicates_any_table`.
    .begin, .table => {},
    .insert => index.put(try change.new(Items)),
    .update => index.replace(try change.key(Items), try change.new(Items)),
    .delete => index.remove(try change.key(Items)),
    .truncate => index.clear(),
    .commit => |position| {
        index.save(position);
        // The server can now drop its log up to here.
        try client.confirm(handle, position);
    },
},
```

- **`confirm`** tells the server that you have stored each change up to there. After a lost connection, the server sends
  the changes after it again, so you miss none.
- **`replicating`** comes at the start and after each reconnect. Drop the changes that you have not stored, because they
  come again.
- **Store the position together with your changes.** When your program starts again, give it as `.after`.

A slot has a price: the server keeps its log until your program has read it. While your program runs, trompa moves the
slot, also when your tables are quiet and others are busy. When your program is down, only the server can guard its disk.
So trompa refuses to start when `max_slot_wal_keep_size` has no limit. When you no longer need a slot, drop it with
`pg_drop_replication_slot`.

[follow_changes.zig](examples/follow_changes.zig) is a whole program. [The design](docs/design.md#logical-replication)
says what happens when a slot is lost.

Two more calls help a program that copies whole databases:

- **Tables that you do not know when you compile.** A client with `.replicates_any_table = true` gets a `.table` event
  with the names and types of the columns, and then each value as text. See
  [Tables known at run time](docs/design.md#tables-known-at-run-time).
- **The rows that are there already.** `make_slot` makes the slot and a snapshot of the same moment. Copy the rows from
  the snapshot, then follow the changes, and no row is missing or comes twice. See
  [A first copy](docs/design.md#a-first-copy).

### Types

A value travels in PostgreSQL's binary form. trompa checks each type of a statement against the server before the
statement runs. A wrong type is an error, and never a wrong value.

| PostgreSQL | Zig |
| --- | --- |
| `bool` | `bool` |
| `int2`, `int4`, `int8`, `oid` | `i16`, `i32`, `i64`, `u32` |
| `float4`, `float8` | `f32`, `f64` |
| `numeric` | `trompa.Numeric`, which is exact and has up to 38 digits |
| `text`, `varchar`, `char`, `name` | `[]const u8` |
| `bytea` | `trompa.Bytes` |
| `uuid` | `trompa.Uuid` |
| `date`, `time` | `trompa.Date`, `trompa.Time` |
| `timestamptz`, `timestamp` | `trompa.Timestamp`, and `trompa.LocalTimestamp` for the one without a time zone |
| `interval` | `trompa.Interval`, with months, days and microseconds |
| `json`, `jsonb` | `trompa.Json`, `trompa.Jsonb`, with the text of the JSON |
| `inet`, `cidr` | `trompa.Inet` |
| `int4range`, `int8range`, `numrange`, `daterange`, `tsrange`, `tstzrange` | `trompa.Range(T)`, where `T` is the type of the bounds |
| The multirange of each, such as `int4multirange` | `trompa.Multirange(T)` |
| An enum of your own | A Zig `enum` with the same names |
| An array of any of these | `trompa.Array(T)` in a row, and `[]const T` as a parameter |
| A value that can be NULL | `?T` |

[Section 11 of the design](docs/design.md#11-types) has the details, such as the largest value of each type.

### Types that your database adds

`CREATE TYPE` and `CREATE EXTENSION` add types to a database. Give your Zig type the name that SQL has for it, in
`postgres_type`. For a composite type, write a struct with the same attributes in the same order:

```zig
const Address = struct {
    street: []const u8,
    number: ?i32,

    pub const postgres_type = "address";
};
```

Before the first use of a statement, trompa asks the server which type has this name and which attributes it has. When they
are not those of your struct, the request fails with `type_mismatch`, and the statement does not run.

| PostgreSQL | Zig |
| --- | --- |
| A composite type, or the rows of a table | A struct with `postgres_type` |
| An enum | A Zig `enum`. With `postgres_type`, trompa also checks that it is this enum |
| `vector`, `halfvec` of [pgvector](https://github.com/pgvector/pgvector) | `trompa.Vector`, `trompa.HalfVector` |
| `hstore` | `trompa.Hstore` |
| Any other type, as its bytes | `trompa.Binary("geometry")`, for example for PostGIS |
| Any other type, as a type of your own | A struct with `postgres_type`, `from_postgres` and `to_postgres` |

The two functions read and write PostgreSQL's binary form of the type. This is a `point`:

```zig
const Place = struct {
    x: f64,
    y: f64,

    pub const postgres_type = "point";

    pub fn from_postgres(bytes: []const u8) trompa.ReadError!Place {
        var reader: trompa.BinaryReader = .init(bytes);
        const place: Place = .{ .x = try reader.float(f64), .y = try reader.float(f64) };
        try reader.finish();
        return place;
    }

    pub fn to_postgres(place: *const Place, writer: *trompa.BinaryWriter) trompa.WriteError!void {
        try writer.float(f64, place.x);
        try writer.float(f64, place.y);
    }
};
```

Then use these types as any other one:

```zig
const NearestShops = trompa.Statement(
    "SELECT name, address, place FROM shops WHERE place <-> $1 < 2 ORDER BY taste <-> $2 LIMIT 3",
    struct { near: Place, taste: trompa.Vector },
    struct { name: []const u8, address: Address, place: Place },
);
```

A parameter such as `.taste = .from(&numbers)` makes a vector from a slice of `f32`. A vector in a row has `count`, `at` and
`copy_to`. [nearest_shops.zig](examples/nearest_shops.zig) is the whole program.

## What an outcome means

| Outcome | What trompa knows | What you can do |
| --- | --- | --- |
| `committed` | The server confirmed the commit | Go on |
| `not_committed` | Nothing changed | Submit it again if you want |
| `in_transaction` | The statement ran, or the inner transaction is kept. The outer transaction is still open | Look at the outcome of its commit |
| `unknown` | The connection died after the request went out and before the answer came | Do not submit it again blindly |

After `unknown`, a read that finds no row proves nothing, because the old server process can still commit. Give each
request a unique key, and insert the key first. A second try then waits for the first one, and fails if the first
one committed. [compare_and_swap.zig](examples/compare_and_swap.zig) does this.

A few commands commit in the middle, such as `VACUUM`. [Section 7 of the design](docs/design.md#7-whether-a-transaction-committed) lists them, with
the evidence behind each outcome.

## How it fits together

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/how-it-fits-dark.png">
  <img alt="Your program submits requests to trompa_rotor.Client and takes events from it. The client holds trompa.Pool, which is the protocol without any input or output, and a driver that runs the pool's operations. The driver uses rotor.Loop, which talks to PostgreSQL over TLS. All but PostgreSQL is in one thread of your process." src="docs/images/how-it-fits-light.png" width="840">
</picture>

The client is a thin layer. The work is in `trompa.Pool`, which opens no socket, reads no clock and starts no thread.
It asks for each operation with a value, and the client runs that operation on rotor.

So another event loop can run the pool too, with `turn`, `complete` and `deadline`. A test can also replay a session
byte for byte, because time and random bytes are arguments. [Section 4 of the
design](docs/design.md#4-the-public-api) has the rules.

## When to choose something else

- **You want a call that blocks until the rows arrive.** [pg.zig](https://github.com/karlseguin/pg.zig) and
  [libpq](https://www.postgresql.org/docs/current/libpq.html) have that.
- **You want the shapes of PostGIS as Zig types.** trompa gives you their bytes, and does not read them.
- **Your server logs in with GSSAPI,** which is Kerberos.
- **Your program runs on Windows.** rotor has no backend for it.

## How it is tested

- **Every byte.** A simulated server cuts the stream at each position, and trompa's outcome must match what that
  server committed.
- **Random programs.** Networks break, servers crash and cancels come late, over thousands of seeds on each push.
- **Real servers.** CI runs PostgreSQL 15 to 19 over TLS. It kills a server before, in and after a commit, and
  fails over to a standby. Two replicas stop, die, come back and take over, and no read misses the write that it must see.
- **Proofs.** [sapo](https://github.com/c4milo/sapo) proves the decoder and the state machine for each input up to
  a bound. TLC checks a [TLA+ model](spec/tla) of commits, cancels and lost connections.
- **Mutations.** For each check, a [table](docs/mutations.md) names the change that breaks it and the test that
  then fails.

## Performance

`bench/competitors/` runs trompa and seven other libraries against one PostgreSQL 18 server on the same machine, with
one core for each library. Each release measures them again on three machines. These are the newest charts, also where
another library is faster than trompa:

<p>
<img width="410" alt="CPU time of a statement in each library, compared with trompa" src="https://raw.githubusercontent.com/c4milo/trompa/charts/cpu.svg">
<img width="410" alt="Statements a second on one core with each library" src="https://raw.githubusercontent.com/c4milo/trompa/charts/throughput.svg">
<img width="410" alt="Time of a statement at a fixed rate with each library" src="https://raw.githubusercontent.com/c4milo/trompa/charts/latency.svg">
</p>

- **CPU time** is what the library costs your program. Here the libraries compare best.
- **Statements a second** are limited by the server for the fast libraries. The chart shows those as pale bars, which
  do not say which library is faster.
- **The time of a statement** is what a caller waits for, at a rate that every library held.
- **The change since the release before** is a dashed line at the value of that release, which runs on the same machines.
  A green arrow marks a number that became better by 5% or more on every machine, and a red arrow one that became worse.

[The tables](https://github.com/c4milo/trompa/blob/charts/results.md) have each number.
[docs/performance.md](docs/performance.md) says what each program does, what the numbers do not say, and how to measure
them again.

## Documentation

- [docs/design.md](docs/design.md) is the design: the API, the state machine, the limits, and each decision with
  the alternatives that lost.
- [examples/](examples) holds whole programs, which CI builds and runs.
- [Releases](https://github.com/c4milo/trompa/releases) hold the changes of each version.

## Contributing

Bug reports and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) says how to build trompa, what a change
needs, and where things are. Report a security bug in private, as [SECURITY.md](SECURITY.md) describes.

## License

Apache 2.0. See [LICENSE](LICENSE).
