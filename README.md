# trompa

[![CI](https://github.com/c4milo/trompa/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/c4milo/trompa/actions/workflows/ci.yml?query=branch%3Amain)
[![Release](https://img.shields.io/github/v/release/c4milo/trompa)](https://github.com/c4milo/trompa/releases/latest)
[![Zig 0.16.0](https://img.shields.io/badge/zig-0.16.0-f7a41d.svg)](https://ziglang.org/download/)
[![PostgreSQL 15 to 19](https://img.shields.io/badge/postgresql-15%20to%2019-336791.svg)](#at-a-glance)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)

trompa is a PostgreSQL client library for Zig programs that run an event loop. You submit a query, the loop runs
on, and the result arrives as an event.

When a connection dies in the middle of a commit, the commit may or may not have happened. trompa tells you which
of these it knows: `committed`, `not_committed` or `unknown`. It never sends a request again by itself.

> [!NOTE]
> 0.1.0 is the first release. Until 1.0, a minor version can change the API.

The name is Spanish for an elephant's trunk. The elephant is PostgreSQL's animal.

## Why trompa

- **It never blocks your loop.** Each call returns at once. One thread can serve many callers while their queries
  run.
- **It tells you what a commit did.** trompa claims `committed` or `not_committed` only when it has proof. A model in
  TLA+ and tests against real servers, killed in the middle of a commit, check that claim.
- **A statement is a type.** Its parameters and its rows are Zig structs. trompa compares them with the server's
  types before the statement runs, so a wrong type cannot change data.
- **It is secure by default.** TLS 1.3 checks the certificate and the host name. trompa never falls back to
  cleartext, and it refuses MD5 and cleartext passwords.
- **Its memory is fixed.** trompa allocates nothing. The size of a pool is known when your program compiles.
- **The server is not trusted.** A bad message is an error and never a crash. Proofs cover the decoder and the
  state machine.

## At a glance

| | |
| --- | --- |
| PostgreSQL | 15, 16, 17, 18 and 19, with protocol 3.0 and 3.2 |
| Security | TLS 1.3, with trusted authorities or pinned keys. SCRAM-SHA-256 and SCRAM-SHA-256-PLUS |
| Queries | Prepared statements, batches in one round trip, transactions, SQL built at run time, and scripts for migrations |
| Types | `bool`, `int2`, `int4`, `int8`, `float8`, `text`, `bytea`, `uuid`, `timestamptz`, `jsonb`, arrays of these, and NULL |
| Control | A deadline on each request, cancel, and a flow that waits until you ask for more rows |
| Pool | A fixed count of connections, with health checks, reconnects and failover to another server |
| Errors | The SQLSTATE, the message, and the name of the constraint, the table and the column |
| Systems | Linux 6.17 or later on x86-64 and arm64, with io_uring or epoll. macOS on arm64, with kqueue |
| Dependencies | [rotor](https://github.com/c4milo/rotor) for the event loop and [stdx](https://github.com/c4milo/stdx) for TLS and hashes |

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
PGHOST=localhost PGHOSTADDR=127.0.0.1 PGUSER=postgres PGPASSWORD=secret PGSSLMODE=disable ./zig-out/bin/one_query
```

It prints the id and the email of each user, and then `2 users`. `docker stop trompa-demo` removes the server.

> [!WARNING]
> `PGSSLMODE=disable` turns TLS off, because the server of this demo has no certificate. Use it on your own machine
> alone. Without it, the examples check the server's certificate against the file that `PGSSLROOTCERT` names.

## Install

Add trompa, and the two libraries that it runs on, to your `build.zig.zon`:

```bash
zig fetch --save git+https://github.com/c4milo/trompa#v0.1.0
zig fetch --save git+https://github.com/c4milo/rotor#v0.12.0
zig fetch --save git+https://github.com/c4milo/stdx#v0.13.0
```

Then add the modules to your program in `build.zig`. `target`, `optimize` and `exe` are the names that `zig init`
gives:

```zig
const release = optimize != .Debug;
const rotor = b.dependency("rotor", .{ .target = target, .release = release }).module("rotor");
const stdx = b.dependency("stdx", .{ .target = target, .release = release, .crypto = true }).module("stdx");
const trompa = b.dependency("trompa", .{ .target = target, .release = release });

// The driver runs on the rotor of this program, so the program links one rotor.
const trompa_rotor = trompa.module("trompa_rotor");
trompa_rotor.addImport("rotor", rotor);

exe.root_module.addImport("rotor", rotor);
exe.root_module.addImport("stdx", stdx);
exe.root_module.addImport("trompa", trompa.module("trompa"));
exe.root_module.addImport("trompa_rotor", trompa_rotor);
```

- **Keep one stdx.** Use the version of stdx that trompa's [build.zig.zon](build.zig.zon) names, with the options
  above. Your program then links one copy.
- **Assertions stay on.** The libraries build in Debug or in ReleaseSafe. `release` selects ReleaseSafe.
- **To connect by host name,** also add [cocuyo](https://github.com/c4milo/cocuyo), a DNS resolver.
  [answer_later.zig](examples/answer_later.zig) shows how. An endpoint that is an IP address does not need it.

## Use

These pieces are from [one_query.zig](examples/one_query.zig). [common.zig](examples/common.zig) holds what a
program makes once: the loop, the clocks, the random source and the configuration.

**Declare the statement.** Its type holds the SQL, the parameters and the columns. A pool lists its statements, and
its size follows from its options:

```zig
const UsersSince = trompa.Statement(
    "SELECT id, email, last_seen FROM users WHERE created_at >= $1 ORDER BY created_at LIMIT 20",
    struct { since: trompa.Timestamp },
    struct { id: trompa.Uuid, email: []const u8, last_seen: ?trompa.Timestamp },
);

const Pool = trompa.Pool(.{ .statements = &.{UsersSince}, .connections = 1, .requests = 4 });
const Driver = trompa_rotor.Driver(Pool, .{});
```

**Submit it.** The call copies the parameters and returns at once. Each request has a deadline:

```zig
try pool.init(&settings.config, host.crypto);
try driver.init(&pool, &host.loop);

const now = host.now();
const since: trompa.Timestamp = try .from_unix_seconds(@intCast(now.unix_seconds - seconds_per_day));
const options: trompa.RequestOptions = .{ .deadline_ns = now.monotonic_ns + query_limit_ns };
_ = try pool.submit(UsersSince, .{ .since = since }, &options, now.monotonic_ns);
```

**Take the events.** After each tick of the loop, take events until there is none:

```zig
while (!finished) {
    try host.tick(&driver);
    while (pool.take()) |event| finished = try on_event(event) or finished;
}
```

A request gives zero or more `rows` events, and then exactly one `done` or `failed`:

```zig
switch (event.kind) {
    // `row.email` points into the pool's memory, and is valid until the next `take`.
    .rows => |rows| while (try rows.next(UsersSince)) |row| {
        std.debug.print("{f} {s}\n", .{ row.id, row.email });
    },
    .done => |done| {
        std.debug.print("{d} users\n", .{done.rows_affected});
        return true;
    },
    .failed => |failure| {
        std.debug.print("failed: {t}, {t}\n", .{ failure.cause, failure.outcome });
        return true;
    },
}
```

A server has many callers. Give each request a `token`, and each of its events carries that token back.

| Example | Shows |
| --- | --- |
| [one_query.zig](examples/one_query.zig) | One query and its rows |
| [answer_later.zig](examples/answer_later.zig) | Many callers on one loop, as in an HTTP server, with cancel and a host name |
| [compare_and_swap.zig](examples/compare_and_swap.zig) | A transaction that takes effect once, also when a connection dies in its commit |

## What an outcome means

| Outcome | What trompa knows | What you can do |
| --- | --- | --- |
| `committed` | The server confirmed the commit | Go on |
| `not_committed` | Nothing changed | Submit it again if you want |
| `in_transaction` | The statement ran, and its transaction is still open | Look at the outcome of the commit |
| `unknown` | The connection died after the request went out and before the answer came | Do not submit it again blindly |

After `unknown`, a read that finds no row proves nothing, because the old server process can still commit. Give each
request a unique key, and insert the key first. A second try then waits for the first one, and fails if the first
one committed. [compare_and_swap.zig](examples/compare_and_swap.zig) does this.

A few commands commit in the middle, such as `VACUUM`. [Section 7 of the design](docs/design.md#7-whether-a-transaction-committed) lists them, with
the evidence behind each outcome.

## How it fits together

trompa's core opens no socket, reads no clock and starts no thread. It asks for each operation with a value, and
the driver runs that operation on rotor.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/how-it-fits-dark.png">
  <img alt="Your program submits requests to trompa.Pool and takes events from it. The pool asks trompa_rotor for operations and gets their results. trompa_rotor runs them on rotor.Loop, which talks to PostgreSQL over TLS. All but PostgreSQL is in one thread of your process." src="docs/images/how-it-fits-light.png" width="840">
</picture>

So another event loop can run trompa too: it does what the driver does, with `turn`, `complete` and `deadline`. A
test can also replay a session byte for byte, because time and random bytes are arguments.

## When to choose something else

- **You want a call that blocks until the rows arrive.** [pg.zig](https://github.com/karlseguin/pg.zig) and
  [libpq](https://www.postgresql.org/docs/current/libpq.html) have that.
- **You need COPY, LISTEN and NOTIFY, or replication.** trompa does not have them yet.
- **You read a type that is not in the table above,** such as `numeric`, `date` or an enum. Cast it to `text` in
  the SQL, or use another client.
- **Your server is reached through a Unix socket,** or it logs in with GSSAPI, LDAP or a cleartext password.
- **Your program runs on Windows.** rotor has no backend for it.

## How it is tested

- **Every byte.** A simulated server cuts the stream at each position, and trompa's outcome must match what that
  server committed.
- **Random programs.** Networks break, servers crash and cancels come late, over thousands of seeds on each push.
- **Real servers.** CI runs PostgreSQL 15 to 19 over TLS. It kills a server before, in and after a commit, and
  fails over to a standby.
- **Proofs.** [sapo](https://github.com/c4milo/sapo) proves the decoder and the state machine for each input up to
  a bound. TLC checks a [TLA+ model](spec/tla) of commits, cancels and lost connections.
- **Mutations.** For each check, a [table](docs/mutations.md) names the change that breaks it and the test that
  then fails.

## Performance

These numbers are of trompa alone, with no network and no server. They are the fastest of three runs in ReleaseSafe
on a cloud x86-64 machine:

| Work | Time | Instructions |
| --- | --- | --- |
| A statement with one row of four columns | 0.90 µs | 16,740 |
| A statement with 100 rows | 4.8 µs | 78,734 |
| A transaction of two statements | 2.6 µs | 48,349 |

`zig build bench` measures them on your machine. CI fails when a count of instructions moves by 2%.
[Section 12 of the design](docs/design.md#12-named-limits-and-memory) has the whole table.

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
