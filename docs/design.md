# trompa: a PostgreSQL client for Zig

Status: the owner approved the design and answered each question of §16 on 2026-12-22. The code follows
the build plan of §14, whose entries say which steps are done.

Sections are cited by number, as "§6". A sentence that says "PostgreSQL's source" means the branch
`REL_18_STABLE` at commit `aafb084`, read for this design.

- [1. Scope](#1-scope)
- [2. What the libraries give today](#2-what-the-libraries-give-today)
- [3. Module graph](#3-module-graph)
- [4. The public API](#4-the-public-api)
- [5. Three example programs](#5-three-example-programs)
- [6. The state machine](#6-the-state-machine)
- [7. Whether a transaction committed](#7-whether-a-transaction-committed)
- [8. Deadlines, cancel and timeouts](#8-deadlines-cancel-and-timeouts)
- [9. The pool](#9-the-pool)
- [10. TLS and SCRAM](#10-tls-and-scram)
- [11. Types](#11-types)
- [12. Named limits and memory](#12-named-limits-and-memory)
- [13. Tests and proofs](#13-tests-and-proofs)
- [14. Build plan](#14-build-plan)
- [15. Decisions, with the alternatives they beat](#15-decisions-with-the-alternatives-they-beat)
- [16. The owner's rulings](#16-the-owners-rulings)

## 1. Scope

trompa speaks PostgreSQL's frontend/backend protocol, version 3.0 and 3.2, to PostgreSQL 15,
16, 17, 18 and 19. It is a general library, and it names no consumer.

The core owns no socket, clock, thread or allocator. The caller passes memory, time and entropy, and
moves the bytes. A thin layer on rotor, outside the core, connects and runs it.

The first version holds:

- TLS 1.3 with checks of the certificate and the host name, on by default.
- SCRAM-SHA-256 and SCRAM-SHA-256-PLUS.
- Prepared statements with binary parameters and results, for the types of §11.
- Transactions, batches in one round trip, cancel, deadlines and the server's statement timeout.
- A pool of a fixed size, with health checks and reconnects.
- Errors with the SQLSTATE and the constraint's name.
- An outcome in each final event: committed, not committed, or unknown.

The design adds three things to the brief, because a general library needs them:

- SQL that is known only at run time (§4).
- More than one endpoint, with a check that the server is the primary, so that a failover works (§9).
- A script of several statements, for a schema migration (§16 ruling 3).

Version 0.2.0 adds COPY, in both directions (§4, "COPY"), the notifications of other sessions (§4, "LISTEN and
NOTIFY"), what a log and a tracer need (§4, "Logs and traces"), logins with a token or with a password that
changes (§10, "Tokens and passwords that change"), reads from replicas (§9, "Replicas"), and Unix sockets (§4, "A server
on the same machine").

Version 0.3.0 adds the changes of tables, in the order of their commits (§4, "Logical replication"). It also adds what a
program with a database of its own needs around the client: the text that a server stores for a password (§10, "A password
for another role"), the versions of a schema (§4, "Versions of a schema"), and queries that waiting code polls (§4, "Queries
to poll").

Version 0.4.0 adds the settings of a session (§4, "Settings of a session"), sessions through a connection pooler such as
PgBouncer (§9, "Behind a connection pooler"), and more types (§11): ranges, vectors, `hstore`, composite types, and any
type that a program describes itself.

Version 0.5.0 adds logins with a certificate of the client (§10, "A certificate of the client"), and transactions inside a
transaction (§7, "Nested transactions").

Left out: physical replication, an ORM, MD5 and GSSAPI.

## 2. What the libraries give today

Each was read at its main branch on 2026-12-22, and stdx at the commit that colibri pinned then.

| Library | Read at | What trompa uses | What is missing |
| --- | --- | --- | --- |
| stdx | `942d4fc`, 0.13.0, and since 0.3.0 `e3729a1` | `stdx.crypto.tls.Client`, `stdx.crypto.scram`, `stdx.crypto.hash`, `stdx.unicode.utf8` | Unicode normalization (NFKC), which SCRAM needs for a password outside ASCII |
| rotor | `e37c751`, and since 0.2.0 `8079d23`, the first with Unix sockets, and `6433b38` for a reactor | `rotor.Loop`: connect, receive, send, close and the stored limit. `rotor.SharedLoop`: records, tasks and pollers | an option for TCP keepalive |
| cocuyo | `1695d41`, 0.10.0, and `375e2aa` for a reactor | `cocuyo_rotor`'s `Resolver` and `resolv_conf`, in the rotor layer alone | `/etc/hosts`, which the client reads itself (§4) |
| colibri | `2b7a9ec`, 0.30.0 | its rules and its layout | its TLS client does not give the server's certificate to the program |
| pepegrillo | `6421376` | lint, the complexity score at 15, the commit linter, and the TLA+ and coverage tools | nothing |
| sapo | `485599b` | `add_proofs`, for the proofs of §13. A tool alone, never linked | it does not model inline assembly |

A probe for this design built a small program on stdx's pinned commit. It measured on one x86-64
cloud machine, an Intel Xeon at 2.3 GHz, and each time is the best of 20 runs:

- A TLS 1.3 handshake ran in memory with the ALPN name `postgresql`. The client's
  `peer_certificate(0)` gave the server's exact certificate. `scram.tls_server_end_point` gave the
  SHA-256 of that certificate, which the standard library's hash confirmed. So SCRAM-SHA-256-PLUS
  works on stdx alone.
- PBKDF2 at 4,096 iterations, PostgreSQL's default, took about 4.0 ms, and at 100,000 about 96 ms.
  `scram.pbkdf2_hmac_sha256` cannot stop in the middle, so it would hold the event loop that long.
- The same key, made with a saved `hash.Sha256` state in steps that can stop, took 4.0 ms too. §10
  uses that.

A second probe logged in to a real PostgreSQL 16.16, through stdx alone. It sent `SSLRequest`, ran TLS
1.3, bound the server's certificate with SCRAM-SHA-256-PLUS and reached the greeting.

chapulin, under stdx, matches a certificate by its DNS names alone, and never by an IP address in
it. So an endpoint that is an address must also state a name, or pins (§10).

**One copy of each library.** A program must link one stdx and one rotor. trompa pins the stdx commit
that colibri pins and passes the options that colibri passes, `.crypto = true` among them. Zig then
builds one stdx. trompa's package gives the module `rotor` beside `trompa_rotor`, so a program that adds
trompa alone has one rotor. A program with a rotor of its own gives it to trompa with `use_rotor` (§4). A
test links a program each way, the second with another version than trompa's.

**PostgreSQL's versions.** The owner asked for the three most used versions, and then for the latest
three. Together they are 15 to 19, which are all the versions that PostgreSQL maintains on 2026-12-22.
Datadog counted its customers' instances in May 2026. Its chart gives about 30% to version 16, 23% to
15, 20% to 17, 18% to 14 and 3% to 18. Version 19 came out in November.

The five versions share one protocol, and the messages of §6 are the same. These differences matter:

| What | 15 | 16 | 17 | 18 | 19 | What trompa does |
| --- | --- | --- | --- | --- | --- | --- |
| Newest protocol | 3.0 | 3.0 | 3.0 | 3.2 | 3.2 | asks for 3.2; an older server answers with `NegotiateProtocolVersion` and 3.0, as 16 did in the probe |
| Direct TLS and ALPN | no | no | yes | yes | yes | `SSLRequest` by default; with it, a server may select no ALPN name |
| TLS groups by default | P-256 | P-256 | P-256 | X25519, P-256 | X25519, P-256 | connects to both; P-256 alone costs one more round trip |
| `transaction_timeout` | no | no | yes | yes | yes | turns it off for a replication (§4); the pool holds the deadline of a request itself (§8) |

trompa reads no version number to choose what it does. It follows what the server answers. When
PostgreSQL ends a version, the next release of trompa drops it from the tests.

**pg.zig** was read for ideas, and no code of it is used. Two ideas are kept: strict types on reads,
and a limit on SCRAM's iterations. It does not fit the brief: its main branch targets Zig 0.17, it
allocates, and a call blocks until the server answers.

## 3. Module graph

The build declares each module with its imports, so the build enforces the direction.

| Module | Imports | Holds |
| --- | --- | --- |
| `core` | nothing | limits, `Handle`, `Outcome`, `SqlState`, errors, the bounds-checked reader and writer |
| `wire` | `core` | the codec: build a client's message, parse a server's message |
| `value` | `core`, `stdx` | the binary form of each type of §11, and `Statement`; stdx checks UTF-8 |
| `scram` | `core`, `stdx` | SCRAM's client, which derives its key in steps, and the text that a server stores |
| `tls` | `stdx` | one TLS session over the connection's buffers, the certificate's binding, and the anchors of a PEM file |
| `connection` | `core`, `wire`, `value`, `scram`, `tls` | the state machine of §6 |
| `pool` | all of the above | connections, request slots, transactions, deadlines, reconnects |
| `sim` | `core`, `wire`, `stdx` | the simulated server and its script, for tests alone |
| `connection_test`, `pool_test` | `connection` or `pool`, `sim`, and what they import | the tests that join each one with the simulated server |
| `trompa_rotor` | `trompa`, `stdx`, `rotor`, `cocuyo` and `cocuyo_rotor` | the client, and the driver of a pool on a rotor loop |
| `loopback`, `driver_test` | `sim`, `trompa_rotor`, rotor and cocuyo | the simulated server on real sockets, a name server, and the tests of the client and the driver |

- `src/trompa.zig` is the root. It exports names and no files, and a test lists each name. `trompa.tls` has
  `read_anchors`, and the types of an anchor and of a pin.
- `io/` holds `trompa_rotor` and its tests. It is the one place that opens a socket, reads a clock or reads a
  file. `io/trompa_rotor.zig` is the root, `io/client.zig` is the client, `io/driver.zig` is the driver, and
  `io/known_names.zig` finds the names that need no name server. `io/polled_queries.zig` and `io/schema_versions.zig`
  use the calls of the client alone.
- `bench/` holds the benchmarks (§12). They import the modules and no driver.
- `wire` imports no `stdx`, so the decoder of the protocol builds with no TLS.
- Each module has its own `limits.zig` and `constants.zig`.

**TigerStyle.** The code follows it, as colibri's does:

- No `Allocator` in `src/`, tests included. The caller owns every struct and buffer, and trompa gives
  their sizes at compile time.
- Every loop and queue has a bound, and every limit has a name in `limits.zig` (§12).
- Assertions stay on in production, about two in each function. They cover what must hold and what
  must not.
- An assertion checks trompa's own errors alone. What a server or a caller sends is checked, and
  gives an error.
- A function stays at a cognitive complexity of 15 or less, and a file at 500 lines or fewer.
- The core is deterministic: the same bytes, times and entropy give the same output.

## 4. The public API

The API has two layers:

- **`trompa_rotor.Client`** is what a program uses. It owns a pool and all that runs it on a rotor loop: the
  driver, the clock, the random bytes and the addresses of names. A request takes a timeout.
- **`trompa.Pool`** is the core. It takes the time and the random bytes, and it asks for each operation with
  a value. A program with another event loop uses it, and so do the tests that replay a session.

The two have the same calls, the same events and the same rules. Both are types with a size that is known at
compile time, so their memory can be static. The caller owns every struct. A field that is for trompa alone is in
the field `internal`, so the calls are all that a program sees.

### The client

```zig
pub fn Client(comptime options: ClientOptions) type { // `PoolOptions`, and `reactor`
    pub const loop_operations: u32; // how many it needs in `rotor.Loop.Options.operations`

    pub fn init(client, options: InitOptions) InitError!void;

    // Each call returns at once.
    pub fn submit(client, S: type, parameters: S.Parameters, options: RequestOptions) SubmitError!Handle;
    pub fn submit_dynamic(client, sql: []const u8, values: []const Value, options) SubmitError!Handle;
    pub fn submit_dynamic_in(client, transaction, sql: []const u8, values: []const Value, options) SubmitError!Handle;
    pub fn submit_batch(client, batch: anytype, options) SubmitError!Handle;
    pub fn submit_script(client, sql: []const u8, options) SubmitError!Handle;
    pub fn submit_load(client, S: type, options: CopyOptions) SubmitError!Handle;
    pub fn submit_copy(client, sql: []const u8, options: CopyOptions) SubmitError!Handle;
    pub fn listen(client, channel: []const u8, options: ListenOptions) ListenError!Handle;
    pub fn begin(client, options: BeginOptions) SubmitError!Transaction;
    pub fn begin_in(client, transaction) SubmitError!Transaction; // §7, "Nested transactions"
    pub fn submit_in(client, transaction, S: type, parameters, options) SubmitError!Handle;
    pub fn commit(client, transaction, options) CommitError!Handle;
    pub fn rollback(client, transaction, options) error{TransactionEnded}!Handle;
    pub fn abandon(client, transaction) void;
    pub fn cancel(client, handle: Handle) bool;
    pub fn more(client, handle: Handle) bool;
    pub fn take(client) ?Event;
    pub fn take_log(client) ?LogEntry;  // "Logs and traces"
    pub fn set_password(client, password: []const u8) PasswordError!void;     // §10
    pub fn set_token(client, token: []const u8, options: TokenOptions) TokenError!void;
    pub fn set_client_certificate(client, certificate: ClientCertificate) CertificateError!void;
    pub fn status(client) Status;
    pub fn close(client) void;
    pub fn closed(client) bool;

    // For a loop that has nothing else. Each of the two runs the loop.
    pub fn wait(client) WaitError!?Event;  // the next event, or null when no request goes on
    pub fn finish(client) WaitError!void;  // closes, and returns when the last socket is gone

    // For a loop with other parts.
    pub fn drive(client) rotor.WaitLimit;           // for the loop's `wait_until`
    pub fn apply(client, event: rotor.Event) bool;  // false: another part's event
};

pub const InitOptions = struct {
    io: std.Io,                             // the clock, the random bytes and two files
    loop: *rotor.Loop,
    config: trompa.Config,
    name_servers: []const NameServer = &.{}, // none: those of /etc/resolv.conf
};

pub const RequestOptions = struct {
    token: u64 = 0,                                // the caller's own value
    timeout: std.Io.Duration = .fromSeconds(30),
    flow: trompa.Flow = .automatic,
    server: trompa.ServerRole = .primary,          // or `.replica` (§9)
    after: ?trompa.Position = null,                // what the answer must have (§9)
    wants_position: bool = false,
};
```

1. `wait` and `finish` run the loop, so they are for a program that has nothing else in it. `wait` fails with
   `EventOfAnotherPart` when an event of another part comes, and that event is lost.
2. A program with other parts in the loop calls `drive` before each tick and gives each event to `apply`. It then
   takes the client's events.
3. Two clients on one loop need two tags. `ClientWithTag(options, tag)` takes one. The tag is the high 16 bits of
   each `user_data` of the client, and no other part of the program uses it.
4. A timeout covers the queue, the connection and the server, as a deadline of the pool does (§8). The default
   is 30 seconds.
5. The client reads the clock on each call and once for each tick, and never holds a time from an earlier tick.
6. An endpoint's name is looked up in this order: an address in text, then `/etc/hosts`, then `localhost` (RFC 6761
   §6.3), then a name server. The client reads `/etc/hosts` once, at `init`.
7. The client opens the sockets of its resolver only when a name needs a name server. It asks again for each
   connection, and it keeps no answer, so it finds a server that moved.
8. A file of name servers can name one on IPv6 when the machine has no IPv6. The client leaves out the servers
   that the machine has no socket for.
9. The random bytes come from a ChaCha generator. The system seeds it once, at `init`, so no later draw can fail.

#### A client on a reactor

`Client(.{ .reactor = .attached })` is a client on a rotor reactor, which other libraries use too. The default is `.hosted`,
where the program runs the loop. An attached client has the same calls, but for the four that run a loop: `wait`, `finish`,
`drive` and `apply`. `ClientOptions` has each field of `PoolOptions`, and `reactor`.

```zig
pub const AttachedInitOptions = struct {
    io: std.Io,
    loop: *rotor.SharedLoop,       // what `Reactor.shared()` gives
    group: rotor.SchedulingGroup,  // where the client works, with its shares of the time
    task: *rotor.Task,             // the program's own, which calls `take` until it gives null
    config: trompa.Config,
    name_servers: []const NameServer = &.{},
};
```

1. `AttachedInitOptions` has a `group` and a `task` beside the `loop`, as a client of colibri has a `group`. The reactor has
   ticked once before `init`, because its clock is 0 until then, and the client reads that clock alone. Before the tick,
   `init` gives `ReactorHasNotTicked`.
2. Each operation has a record of rotor's, so rotor gives its event to the client, and the program's `tick` gives none.
   The event waits in the client until the client's own task runs, in the group.
3. One run of the task takes 8 events at most, `attached_events_per_run_max`. It pays one unit of the group's budget for
   each. More events wait for its next run, after the other parts had their turn.
4. Each call of the program that changes something makes the client's task run, and so does the time of a deadline. A poller
   looks at the deadline in each tick. When nothing happens, no task runs. An operation for which the reactor has no place
   waits in the client, and the poller tries it again in each tick.
5. The client makes the program's task run when an event is there. The task can keep the event for some time, and calls
   `take` again when it is done with it. Until then, no task runs for it. An entry of the log makes no task run.
6. After `close`, the program's task runs once more when the client has nothing left to do. `closed` is true from then on,
   and the memory is the program's. After an `init` that failed with `SocketFailed` or `ReceiveFailed`, the program ends the
   reactor before it uses the memory again, as it ends a plain loop. After another failure, the reactor holds nothing.
7. Two attached clients need no tags.
8. A reactor has 32 pollers and 16 buffer groups at most (rotor's `pollers_max` and `buffer_groups_max`), and it takes
   no group back. A client uses one poller and one group, and its resolver uses two groups more once a name needs one.

A program gets the client from one package:

```zig
const trompa = b.dependency("trompa", .{ .target = target, .release = optimize != .Debug });
exe.root_module.addImport("rotor", trompa.module("rotor"));
exe.root_module.addImport("trompa", trompa.module("trompa"));
exe.root_module.addImport("trompa_rotor", trompa.module("trompa_rotor"));
```

Two versions of rotor do not link into one program. So a program that has a rotor of its own passes it to
`use_rotor`, which trompa's `build.zig` exports. The option `.client = false` leaves out `trompa_rotor` and
`rotor`, and Zig then fetches neither rotor nor cocuyo.

### Statements

A statement is a type: its SQL, its parameters in the order `$1`, `$2`, and its columns in order.

```zig
const Advance = trompa.Statement(
    "UPDATE counters SET value = value + 1 WHERE id = $1 AND value = $2 RETURNING value",
    struct { id: trompa.Uuid, expected: i64 },
    struct { value: i64 },
);
```

- A field of a type that §11 does not list fails to compile.
- An optional field, `?i64`, is a value that can be NULL.
- The pool's options list each statement. So a connection keeps one bit for each statement that it
  has prepared, and no cache evicts anything.
- The first use on a connection prepares the statement, and reads its parameters and its column types
  before it runs. When a count or a type differs from the Zig type, the request fails with
  `type_mismatch`, and the statement does not run.

`submit_script` sends several statements, separated by semicolons, through the simple query protocol. It
takes no parameters and gives no rows. It is for schema migrations.

SQL that is known only at run time goes through `submit_dynamic`, with a slice of `trompa.Value`. It is
never prepared by name.

A `rows` event is read with `rows.next(Advance)`, which gives the next row of that statement, or null after
the last one. For SQL that is known only at run time, `rows.advance()` goes to the next row, and
`rows.get(i64, 0)` reads a column by its index. `rows.part` says which statement of a batch gave the rows. A
batch is a tuple of pairs:

```zig
const handle = try pool.submit_batch(.{
    .{ Advance, .{ .id = id, .expected = 4 } },
    .{ AddEntry, .{ .counter = id } },
}, &.{ .deadline_ns = deadline_ns }, now_ns);
```

### The pool

```zig
pub fn Pool(comptime options: PoolOptions) type {
    // Each call returns at once. None blocks, and none calls the program back.
    pub fn init(pool, config: *const Config, crypto: stdx.crypto.Context) InitError!void;

    pub fn submit(pool, S: type, parameters: S.Parameters, options: *const RequestOptions, now_ns: u64) SubmitError!Handle;
    pub fn submit_dynamic(pool, sql: []const u8, values: []const Value, options, now_ns) SubmitError!Handle;
    pub fn submit_batch(pool, requests: anytype, options, now_ns) SubmitError!Handle;
    pub fn submit_script(pool, sql: []const u8, options, now_ns) SubmitError!Handle;
    pub fn submit_load(pool, S: type, options: *const CopyOptions, now_ns) SubmitError!Handle;
    pub fn submit_copy(pool, sql: []const u8, options: *const CopyOptions, now_ns) SubmitError!Handle;
    pub fn listen(pool, channel: []const u8, options: *const ListenOptions, now_ns) ListenError!Handle;

    pub fn begin(pool, options: *const BeginOptions, now_ns: u64) SubmitError!Transaction;
    pub fn begin_in(pool, transaction: Transaction, now_ns) SubmitError!Transaction; // §7, "Nested transactions"
    pub fn submit_in(pool, transaction: Transaction, S: type, parameters, options, now_ns) SubmitError!Handle;
    pub fn commit(pool, transaction, options, now_ns) CommitError!Handle;
    pub fn rollback(pool, transaction, options, now_ns) error{TransactionEnded}!Handle;
    pub fn abandon(pool, transaction, now_ns) void; // a rollback whose end the caller ignores

    pub fn cancel(pool, handle: Handle, now_ns: u64) bool; // false: the request has ended
    pub fn more(pool, handle: Handle) bool;                // the next rows of a manual flow
    pub fn take(pool) ?Event;                              // the next event, or null
    pub fn take_log(pool) ?LogEntry;                       // the next entry of the log, or null

    pub fn set_password(pool, password: []const u8) PasswordError!void;                     // §10
    pub fn set_token(pool, token: []const u8, valid_until_ns: ?u64) TokenError!void;
    pub fn set_client_certificate(pool, certificate: ClientCertificate) CertificateError!void;
    pub fn status(pool) Status; // counts of connections by state, and the last connect failure
    pub fn close(pool, now_ns: u64) void;
    pub fn closed(pool) bool;
};

pub const RequestOptions = struct {
    token: u64 = 0,            // the caller's own value, which every event of the request carries
    deadline_ns: u64,          // absolute and monotonic; there is no default
    flow: Flow = .automatic,
    server: ServerRole = .primary, // or `.replica` (§9, "Replicas")
    after: ?Position = null,       // §9, "Reads after a write"
    wants_position: bool = false,
};

pub const BeginOptions = struct {
    deadline_ns: u64,          // of the whole transaction
    server: ServerRole = .primary,
    after: ?Position = null,
    isolation: enum { default, read_committed, repeatable_read, serializable } = .default,
    is_read_only: bool = false,
    is_deferrable: bool = false,
};
```

This block shows shapes and is not a file: `pool` stands for `*Self`, and an argument with no type
has the type of the line above it.

### Events

```zig
pub const Event = struct {
    handle: Handle,
    token: u64,
    kind: union(enum) {
        rows: *Rows,
        copy_writable: *CopyWriter,  // "COPY"
        copy_data: *CopyReader,      // "COPY"
        listening,                   // "LISTEN and NOTIFY"
        notification: *Notification, // "LISTEN and NOTIFY"
        replicating,                 // "Logical replication"
        change: *Change,             // "Logical replication"
        done: Done,
        failed: Failure,
        credential_wanted,           // §10. It is of no request, so `handle` is `.none`
    },
};
pub const Done = struct { outcome: Outcome, rows_affected: u64, warning: ?*const ServerError, span: *const Span, position: ?Position };
pub const Failure = struct {
    cause: Cause,
    outcome: Outcome,
    server: ?*const ServerError,
    table: ?[]const u8,
    connect: ?*const ConnectFailure, // §8: why the request found no connection until its deadline
    span: *const Span,
};
pub const Outcome = enum { committed, not_committed, in_transaction, unknown };
pub const Cause = enum {
    server,              // `server` holds its error
    connection,          // the connection failed or ended
    deadline,
    canceled,
    type_mismatch,       // §4, Statements: it did not run
    row_too_large,       // §6 rule 5: it did run
    transaction_aborted, // an earlier statement failed
    transaction_left_open, // a script did not end its transaction, and the session is closed
    copy,                // a COPY that is no `submit_copy`, whose data was dropped
    unlisted_table,      // "Logical replication"
    no_publication,      // "Logical replication"
    unlimited_log,       // "Logical replication"
    slot_lost,           // "Logical replication"
    protocol,            // the server broke the protocol
    closed,              // the pool closed
};
```

1. Each handle gets zero or more other events, then exactly one final event, `done` or `failed`. This holds after a
   cancel, a passed deadline, a lost connection and `close`.
2. A handle holds a slot and a generation. An old handle never names a new request.
3. A slice in an event is valid until the next `take`. A `submit`, `cancel` or `more` between two
   `take` calls keeps it valid.
4. `submit` copies the parameters. The caller's memory is free when it returns.
5. With `.manual` flow, the pool reads nothing more from that query's connection after a `rows` event
   until `more`. Other connections run on. The query's deadline still counts.
6. The caller finds the end of a statement in the final event alone. A row count is not proof of a
   commit (§7).
7. Events come in the order in which they happened, over all connections.
8. A handle from `commit` or `rollback` has one event, its final one. `abandon` gives no handle and no
   event. Each transaction needs one of the three calls, also after it was lost.

An HTTP handler fits these rules: it submits with its call's token and returns. The program's loop
takes each event and gives it to the waiting call by that token.

### COPY

COPY moves many rows with one command. It is the fastest way to fill a table, because the server plans once and
the client waits for no answer between two rows. There are two calls:

```zig
pub fn submit_load(client, S: type, options: CopyOptions) SubmitError!Handle;
pub fn submit_copy(client, sql: []const u8, options: CopyOptions) SubmitError!Handle;

pub const CopyOptions = struct {
    token: u64 = 0,
    timeout: std.Io.Duration = .fromSeconds(30), // of the whole COPY, with the time of the program
    flow: trompa.Flow = .automatic,
    transaction: trompa.Transaction = .none,     // none: it is a transaction of its own
};
```

**A load** fills a table from Zig values. It is a type, as a statement is: the table, and the columns with their
types.

```zig
const LoadItems = trompa.Load("shop.items", struct { id: i64, name: []const u8, price: ?trompa.Numeric });
```

1. The name of each field is the name of its column. trompa writes the SQL from them, in the binary format:
   `COPY shop.items ("id", "name", "price") FROM STDIN (FORMAT binary)`. The table is SQL text.
2. The binary format has no conversion. An `i64` in a column of the type `timestamptz` would be a wrong time and no
   error. So the request first asks the server for the types of
   `SELECT "id", "name", "price" FROM shop.items`. The SELECT does not run. When a type differs from the Zig type,
   the load fails with `type_mismatch`, and no row goes to the server. An array of an enum always differs, because
   trompa sends it as `text[]`, and a COPY has no cast.
3. That check is in the round trip of the COPY, and in its transaction. The transaction holds a lock on the table
   from the check to the end, so no type can change between the two.

**A copy** runs a COPY of the program's own text, in each format that the server has. `FROM STDIN` takes the bytes of
the program, and `TO STDOUT` gives those of the server. The text comes from the program at run time, as in
`submit_dynamic`. It must start with the word COPY.

Two kinds of event carry the data. A handle gets those of one kind alone, and then its final event:

```zig
copy_writable: *CopyWriter, // the send buffer has free space for data of the program
copy_data: *CopyReader,     // data of the server

pub const CopyWriter = struct {
    pub fn put(writer, S: type, row: S.Row) CopyWriterError!bool;  // a row of a load; false: it does not fit now
    pub fn write(writer, bytes: []const u8) CopyWriterError!usize; // the count of the bytes that it took
    pub fn finish(writer) void;                                    // the data ends here
};
pub const CopyReader = struct {
    pub fn next(reader) ?[]const u8; // one row, in the format of the COPY
};
```

A load of a slice is then:

```zig
.copy_writable => |writer| {
    while (next < items.len and try writer.put(LoadItems, items[next])) next += 1;
    if (next == items.len) writer.finish();
},
```

1. The writer puts the data in the free space of the connection's send buffer, whose size is `output_bytes`. The
   program has it until the next `take`, and then trompa sends what is there.
2. A `copy_writable` event comes once the server asks for the data, and again each time that the socket has taken all
   that the program wrote. So the program makes no row before there is a place for it.
3. `put` writes the row whole or not at all. A row that does not fit in an empty buffer is `error.RowTooLarge`. A
   value that PostgreSQL's type cannot hold is an error too, and the program can go on without that row.
4. `write` takes a part of the bytes when the free space is too small for all. The parts need no relation to the rows.
5. When the program writes nothing and does not finish, no other `copy_writable` event comes until `more`. So a
   program whose data arrives later calls `more` when it has some. With `.manual` flow, each event waits for `more`.
6. `cancel` ends a COPY from the program. The server then drops all rows of it. A program that has no more data to
   give and does not want the rows calls it, and never `finish`.
7. The rows count for nothing until the final event. A row that breaks a constraint fails the whole COPY, and the
   error can come before the program has given its last row.
8. `rows_affected` of the final event is the count of the rows that went into the table or came out of it.
9. A row from the server that is longer than `message_bytes` is dropped, and the COPY fails with `row_too_large`.
10. In a transaction, a COPY goes out alone. The statements behind it wait for its end, and so does the commit.

A COPY in a `Statement`, in `submit_dynamic`, in a batch or in a script still fails its request. Its data has no
place to go there.

### LISTEN and NOTIFY

One session of PostgreSQL can tell others that something happened. `NOTIFY` names a channel and has a short text,
the payload. Each session that ran `LISTEN` for that channel gets both. A queue of jobs uses it: a worker sleeps
until a notification says that a new row is there.

A pool with `.listener = true` has one connection more, which runs no other request. It receives all channels of the
program:

```zig
const Client = trompa_rotor.Client(.{ .statements = &.{trompa.Notify}, .listener = true });

pub fn listen(client, channel: []const u8, options: ListenOptions) ListenError!Handle;
pub const ListenOptions = struct { token: u64 = 0 };
```

The handle has these events, and then its final one:

```zig
listening,                   // the program receives the channel from now on
notification: *Notification, // one NOTIFY

pub const Notification = struct { channel: []const u8, payload: []const u8, process_id: u32 };
```

1. **`listening` comes at the start, and again after each reconnect.** PostgreSQL keeps no notification for a session
   that is gone. So what happened between the loss and the next `listening` has no event.
2. A program that must miss nothing keeps its facts in a table, and uses the notification as a hint. It reads the
   table at each `listening` and at each `notification`. The server has run the LISTEN before the event, so a change
   is either in that read or in a later notification.
3. PostgreSQL sends a notification when the transaction of the NOTIFY commits, and in the order of the commits. One
   transaction that sends the same text twice on one channel can give one notification.
4. The name of a channel is exact: trompa puts it in quotes, so `Jobs` and `jobs` are two channels. It has 1 to 63
   bytes. A longer one is an error, because the server would cut it. A payload has fewer than 8,000 bytes.
5. `listen` has no timeout. It ends with `cancel`, with `close`, or with an error of the server for the LISTEN. After
   `cancel`, the final event comes when the server has run the UNLISTEN, or when the session is gone.
6. Two handles for one channel are refused with `error.AlreadyListening`.
7. **The program must take the events.** While one waits, the connection reads nothing. The server then keeps each
   notification of all databases in one queue of 8 GB, and a NOTIFY fails when the queue is full.
8. The connection has the probes of §9, and no age. A new session would lose notifications for no gain.
9. A LISTEN needs a primary and a session of its own. A standby refuses it. Behind a connection pooler it can be lost,
   and no error says so (§9, "Behind a connection pooler").

To send one, a program runs a statement that trompa has ready. It can be in a transaction, and the others receive it
only after the commit:

```zig
_ = try client.submit(trompa.Notify, .{ .channel = "jobs", .payload = "42" }, .{});
```

### Logical replication

The server can send a program each committed change of some tables, in the order of the commits. A program uses it to keep
a search index, a cache or another system current, with no query that polls. PostgreSQL calls this logical decoding.

- A **publication** names the tables whose changes the server sends.
- A **slot** is a place in the log of the server. The program has stored each change before that place. The server keeps the
  log behind it, so no change is lost while the program is away.

The program makes the publication, and trompa never does. The slot comes from SQL, or from `make_slot` ("A first copy"): `CREATE PUBLICATION items FOR TABLE shop.items`, and then
`SELECT pg_create_logical_replication_slot('search', 'pgoutput')`. The publication comes first, because the server cannot
give a change from before it. The server needs `wal_level = logical`, and the user needs the `REPLICATION` right.

```zig
// The table, its key, and the columns that the program wants.
const Items = trompa.Replicated("shop.items", struct { id: i64 }, struct { id: i64, name: []const u8, price: ?trompa.Numeric });

const Client = trompa_rotor.Client(.{ .replicated = &.{Items} });

pub fn replicate(client, options: *const ReplicateOptions) ReplicateError!Handle;
pub fn confirm(client, handle: Handle, position: Position) error{UnknownPosition}!void;

pub const ReplicateOptions = struct {
    slot: []const u8,
    publication: []const u8,
    after: ?Position = null,            // the last position that the program stored
    accept_unlimited_log: bool = false, // "The log that a slot keeps"
    token: u64 = 0,
};
```

The handle has these events, and then its final one:

```zig
replicating,     // the changes come from now on
change: *Change, // one change, or the start or the end of a transaction

pub const Change = struct {
    kind: union(enum) {
        begin: Begin, // `committed_at`, `transaction_id`, and `is_stored(last)`
        table: Table, // "Tables known at run time"
        insert, update, delete, truncate,
        commit: Position,
    },

    pub fn of(change, comptime Table: type) bool;                     // whether the change is of this table
    pub fn new(change, comptime Table: type) ChangeError!Table.Row;   // the row after an insert or an update
    pub fn key(change, comptime Table: type) ChangeError!Table.Key;   // the key of the row before the change
    pub fn old(change, comptime Table: type) ChangeError!?Table.Row;  // the whole row before the change
};
```

A search index then has this loop:

```zig
.replicating => index.drop_open_transaction(),
.change => |change| switch (change.kind) {
    .begin, .table => {},
    .insert => index.put(try change.new(Items)),
    .update => index.replace(try change.key(Items), try change.new(Items)),
    .delete => index.remove(try change.key(Items)),
    .truncate => index.clear(),
    .commit => |position| {
        try index.save(position);
        try client.confirm(handle, position);
    },
},
```

1. **`confirm` says that the program has stored each change up to that position.** After a lost connection, the server
   sends all that comes after it again. So a change can come twice, and none is lost.
2. `replicating` comes at the start, and again after each reconnect. The program then drops each change that it has not
   stored, because it comes again.
3. The program stores the position of a commit together with its changes, and gives it as `after` when it starts again.
   `begin.is_stored(last)` says whether the program has a transaction that comes again, and it then passes over it.
4. The server sends a transaction after its commit. One that was rolled back never comes.
5. The replication has a connection of its own, which opens at `replicate` and closes at the end. A pool runs one
   replication at a time. A second one is refused with `error.AlreadyReplicating`, until the program has the final event of
   the first. What that event holds is not valid after the next `replicate`.
6. **The names of the fields are the names of the columns.** trompa checks each type when the server describes the table. A
   column that is not there, or that has another type, ends the replication with `type_mismatch`. A column that the program
   does not name is passed over, so a new column of the table changes nothing.
7. A change to a table that is not in `replicated` ends the replication with `unlisted_table`. trompa never passes over
   one, unless the client has `replicates_any_table`. `Failure.table` names it. A change to a partitioned table comes under the name of the partition, unless the
   publication has `publish_via_partition_root`.
8. The key is the replica identity of the table, which is its primary key by default. The key struct has each column of it. A
   table without one can have `struct {}` as its key, and PostgreSQL then takes inserts alone.
9. `old` is null unless the table has `REPLICA IDENTITY FULL`. By default the server sends the key alone. For a change that
   is no update and no delete, `old` gives `error.NoRow`.
10. **A long value that an update did not change is not sent.** PostgreSQL keeps values of more than about 2 kB apart from
    their row. When the old row has the value, trompa takes it from there. If not, a field with the type
    `trompa.MaybeUnchanged([]const u8)` says `unchanged`, and any other field gives `error.UnchangedValue`.
11. The program must take the events. While one waits, the connection reads nothing. trompa still sends the server its
    status every 10 seconds, so the session does not end. `wal_sender_timeout` of the server must be longer than that, and
    its default is 60 seconds.
12. `replicate` has no timeout. It ends with `cancel`, with `close`, with an error of the server, or with one of the causes
    here. A lost connection does not end it. The errors that can pass do not end it either, such as a server that starts, or
    another session that has the slot: the pool then asks again. `status().replication.last_failure` has the last one.
13. A server that says nothing for `replication_timeout_ns` is lost, and the pool opens another session. The server can be
    silent while it reads a long transaction of other tables.
14. A publication that is not there ends the replication with `no_publication`. So does a change from before the publication.
15. A column of a domain is refused with `type_mismatch`, because the server names the domain and not its type.

Left out are physical replication, transactions before their commit, and changes to the schema, which PostgreSQL does not
send.

A program that follows several servers has one client for each of them. The clients share one loop.

#### Tables known at run time

A program that copies any database does not know the tables when it is compiled. Its client has
`.replicates_any_table = true` and no `.replicated`.

```zig
pub const Table = struct { id: u32, schema: []const u8, name: []const u8, identity: ..., column_count: u16 };
pub fn columns(table) Columns;             // `next()` gives the name, the type, its modifier and whether it is in the key

pub fn table_id(change) ?u32;              // the table of an insert, an update or a delete
pub fn new_values(change) ?Values;         // the row after an insert or an update
pub fn old_values(change) ?OldValues;      // the row before the change: `is_key`, and `values`
pub fn truncated_count(change) usize;
pub fn truncated_id(change, index: usize) u32;
```

1. The server describes a table before its first change in a session, and again after the table changes. Each description
   is a `.table` event. The program keeps it, because each later change names the table by its `id` alone.
2. After `replicating` the server describes each table again. The program then drops the descriptions that it kept.
3. `Values.next()` gives the values in the order of the columns, and `Values.left` says how many remain. A value is `null`, `unchanged` (rule 10), or text.
4. **The values are text**, because each type has a text form and the program may not know the type. trompa sets
   `datestyle`, `intervalstyle`, `extra_float_digits` and `bytea_output` for the session. So a date, an interval and a `bytea`
   have one form on each server, and a float keeps each bit. These beat the settings of the program and of the role. The text of
   `money` depends on `lc_monetary` of the server, and that of `regclass` on `search_path`.
5. When `is_key` is true, `old_values` has the key alone, and each other column is `null`.
6. An update that did not change the key has no old values, unless the table has `REPLICA IDENTITY FULL`. PostgreSQL also
   sends the old key when it keeps a value of the key apart from the row: `heap_update` in heapam.c.

#### A first copy

A slot gives the changes after it. The rows that were there before must be copied. When the copy reads a different moment
than the slot, rows are missing or come twice. `make_slot` gives both at one moment.

```zig
pub fn make_slot(client, options: *const MakeSlotOptions) ReplicateError!Handle;

slot_made: SlotMade, // the event: `position`, and `snapshot`, the name of the snapshot
```

1. The program calls `make_slot` and gets `slot_made`.
2. It begins a transaction with `REPEATABLE READ`, runs `SET TRANSACTION SNAPSHOT` with that name first, and copies the
   tables. `submit_dynamic_in` runs SQL that is known only at run time in a transaction. Several transactions, on several
   connections, can use one snapshot.
3. When each of them has the snapshot, the program can end `make_slot` with `cancel`. The snapshot lives as long as its
   session, and a transaction that has it already keeps it.
4. It then calls `replicate` with `.after = position`.

- The slot waits until each transaction that was open on the server and writes has ended. So `make_slot` takes a deadline.
- The final event says whether this request made a slot: `committed` when it did, `not_committed` when it did not, and
  `unknown` when nobody knows. A slot that is there keeps the log of the server until it is dropped.
- It is `unknown` after a lost connection, a deadline or a `cancel` before the answer. It is also `unknown` after an error of
  the server's disk, because PostgreSQL keeps the slot when it cannot write the slot's file.
- After `unknown`, the server can still be at work on the slot, until the older transactions end. The program looks for the slot
  in `pg_replication_slots`, and drops it. That fails with `object_in_use` while the server is at work.
- The session of a snapshot has no idle timeout, no `lock_timeout` and no `transaction_timeout`, whatever the role has. The
  transactions of the copy are the program's own, so it sets theirs.
- A lost connection ends the snapshot. The program then drops the slot, and starts the copy again. When the network drops the
  connection with no word, trompa does not see it, because the session is silent. So call `cancel` as soon as each
  transaction has the snapshot.
- `make_slot` has the same guard as `replicate`: it refuses a server with no limit on the log of a slot.
- A pool has one connection for replication. So `make_slot` and `replicate` do not run at the same time.

#### The log that a slot keeps

A slot keeps the log of the whole server, and not only that of its own tables. So a slot that stands still can fill the
disk, and then each database of the server stops.

1. **The tables are quiet, and others are not.** The server says where it is, also when it has no change for the program.
   When the program has confirmed each commit that it got, trompa confirms that place itself, every 10 seconds.
2. **The program has not confirmed a commit.** trompa never confirms a place behind it. `status().replication` has the
   bytes that the server keeps for it, and the log has an entry `replication_late` when they pass half of the server's limit.
3. **The program is down.** Then the server alone can guard its disk, with `max_slot_wal_keep_size`. PostgreSQL has no
   limit by default. So `replicate` reads that setting, and it ends with `unlimited_log` when there is no limit. A program
   that wants to go on anyway sets `accept_unlimited_log`.
4. **The server passed its limit and dropped the log.** The replication ends with `slot_lost`. PostgreSQL 18 and later can
   also end a slot that nobody used for `idle_replication_slot_timeout`, with the same cause.

`slot_lost` always means that the program must copy its tables again, because changes are missing. trompa looks for this at
the start of each session:

- The slot is gone, or the server says that it is lost. When the first session finds no slot, the program most likely has
  not made one. The replication then ends with the server's own error, `undefined_object`.
- Somebody made the slot again under the same name. Its place is then after the last one that trompa told the server.
- The server is not as far as the program, or its log took another way before the last confirmed place. This follows a
  failover to a server that was late.

trompa can see the second case only while it runs. After a restart of the program, a slot can be further than `after` for a
good reason: rule 1 moved it. So a program that makes its slot again also copies its tables again.

### Queries to poll

A server handles many requests on one thread, so a query must not block that thread. The handler of a request waits, and
the loop goes on with the other requests. A library can turn such a handler into a state machine, which waits for a value
that it polls. `PolledQueries` makes these values for a client of trompa:

```zig
const Queries = trompa_rotor.PolledQueries(Client, Rules);
const ReadUser = Queries.One(SelectUser, User, user_of);      // a row, or null
const AddUser = Queries.OneAfter(LockTeam, InsertUser, User, user_of); // in the transaction of LockTeam
const ListUsers = Queries.Many(SelectUsers, User, user_of);   // a page, into a slice of the program

var query: ReadUser = .init(client, .{ .id = id }, .{ .token = call_token, .timeout = .fromSeconds(2) });
query.wait_poll(); // null until the query has ended, and then its `WaitResult`
query.wait_stop(); // ends it early

// The loop of the program gives each event of the client to `take`.
switch (Queries.take(&event)) {
    .ended => |call_token| wake(call_token),
    .taken, .other => {},
}
```

1. **The first poll submits the query,** and each later one says whether it has ended. A query does not move from its
   first poll to its end, because the token of its request is its address.
2. **`take` gives back the token of the program** when the final event has come. The program then polls the query again.
3. A token under 4,096 is of the program's own request on the same client. `take` says `other` for its events, and the
   program reads them itself. No query has an address in the first page of the memory.
4. **`record_of` copies a row into a record of the program.** The slices of a row are valid in that call alone. It can
   refuse a row with an error, and the query then ends with that error.
5. **`Rules` names the failures.** It has an error set `Error`, `error_of(*const trompa.Failure) Error` and
   `warning_error_of(*const trompa.ServerError) ?Error`. The program sees what the server said there, while the texts
   are valid. The second one says whether a commit with a warning (§7) counts as a failure.
6. An error says nothing of the outcome by itself. A program that needs it reads `failure.outcome` in `error_of`, and
   gives `unknown` an error of its own.
7. **After `wait_stop`, the program polls the query until it has ended.** The result is `error.Stopped`, and the query may
   have run.
8. `One` fails with `error.SecondRow` when the statement gives two rows. A change of that statement has committed.
9. `Many` stops at the end of the slice, and `Page.is_more` says that the server had another row. So the SQL has a LIMIT
   of one more than the page.

### Versions of a schema

`SchemaVersions` runs database migrations. A program changes its tables over time, and each change is a migration, which
gives the schema its next version. The program holds the SQL of each one, and applies those that a database lacks. The
database keeps a table with the versions that it has. There is no migration back, and no command line tool.

```zig
const Schema = trompa_rotor.SchemaVersions(&.{
    @embedFile("schema_1.sql"),
    @embedFile("schema_2.sql"),
}, .{ .table = "schema_versions" });

const Client = trompa_rotor.Client(.{ .connections = 1, .request_bytes = Schema.request_bytes_min });

switch (try Schema.run(&client, .migrate, .fromSeconds(60))) {
    .version => |version| {}, // `before` and `now`
    .newer => |version| {},   // the database has a version that this program does not know
    .failed => |failed| {},   // `version`, and its `failure`
}
```

1. **A version and its SQL commit together.** The script of a version first adds its row to the table, and then runs the
   SQL. When the SQL fails, the row goes too, and the versions before it stay.
2. **Two runs at once are safe.** The version is the primary key of the table. So the second run waits at the row until the
   first one commits. It then fails, changes nothing, reads the table again and goes on after that version.
3. **A version never changes** once a database has it. A change of the schema is a new version at the end. trompa does not
   compare the SQL with what the database ran.
4. The SQL of a version holds no BEGIN and no COMMIT. With a COMMIT, a part of a version could stay. A command that
   PostgreSQL refuses in a transaction, such as `CREATE INDEX CONCURRENTLY`, cannot be in a version.
5. **`.read` changes nothing.** `before` and `now` are then the same, and a new database has version 0. A program that starts
   compares the version with `Schema.latest`, so that an operator chooses when the schema changes.
6. The timeout is that of each version. It covers the wait for another run. `Config.statement_timeout_ms` counts too.
7. `run` runs the loop, as `wait` does, and the client has no other request. For a loop with other parts, a value of the type
   has two calls: `start(&client, goal, options)`, and `take(&client, &event)`, which gives the result at the end.
8. The name of the table has lowercase letters, digits and `_`, and it lies in the first schema of the search path. The table
   has the columns `version` and `apply_time`.
9. A table that holds no number of a version ends the run with `error.VersionsMalformed`. So does a table that lost a
   version while the run went on.

### Errors

A `ServerError` holds `sqlstate`, `message`, `detail`, `hint`, `schema`, `table`, `column`, `data_type`
and `constraint`. Each is a slice into the pool, cut at its limit, with a flag that says so.

`SqlState` is an integer that holds any five characters. It names the common codes, such as
`unique_violation`, `serialization_failure` and `deadlock_detected`.

`detail` and `message` can hold values from the table. trompa writes no log of its own, and its documentation
warns a program that logs them.

### Logs and traces

trompa calls no function of the program. It keeps what a log or a tracer needs, and the program takes it.

**A request.** `done.span` and `failed.span` hold what a span of a trace needs:

```zig
pub const Span = struct {
    sql: []const u8,        // with `$1` where a parameter was; of a batch, the first statement
    statement_count: u8,    // more than one in a batch
    submitted_ns: u64,
    sent_ns: ?u64,          // when a connection took it; null when none did
    answered_ns: ?u64,      // when the first answer of the server came
    ended_ns: u64,
    rows: u64,
    endpoint: ?u8,          // the place in `Config.endpoints`
    server: ?ServerRole,    // what that server was then
    process_id: ?u32,       // the process of the server, which its own log names too
};
```

1. The span is valid until the next `take`, as the other slices of an event are.
2. The time from `submitted_ns` to `sent_ns` is the wait for a connection. It grows when the pool is too small.
3. The times are those of `now_ns`. With the client, they are on `std.Io.Clock.awake`, which counts from no date. A
   program adds the difference between that clock and `Clock.real` for a trace. On macOS, `awake` stops while the
   machine sleeps, so a program reads the difference again from time to time.
4. trompa has no field for the id of a trace. The request's `token` leads to it in the program.
5. The parameters are not in the span. A program that wants them in a trace has them itself. SQL that a program builds
   with a value in its text shows that value.

**A connection.** `take_log` gives the entries of a queue, oldest first:

```zig
pub const LogEntry = struct {
    at_ns: u64,
    connection: u8, endpoint: u8, process_id: ?u32,
    kind: union(enum) {
        opened: struct { took_ns: u64 },
        start_failed: struct { cause: ConnectCause, tls: ?tls.Failure, retry_wait_ns: u64 },
        ended: struct { cause: EndCause, retry_wait_ns: u64 },
        cancel_sent,
        cancel_failed: ConnectCause,
        notice: Severity,           // a message of the server that is no error
        replication_late: struct { kept_bytes: u64, limit_bytes: u64 }, // "The log that a slot keeps"
    },
    server: ?ServerText,            // its SQLSTATE and its message
    dropped: u64,                   // the entries before this one that had no place

    pub fn level(entry) std.log.Level; // `.info` for what a program expects, and `.warn` for a problem
};
```

1. An entry holds its own text, so the program can keep it.
2. `PoolOptions.log_entries` is the size of the queue. An entry that finds it full is dropped, and the next entry
   counts it. So a program that never calls `take_log` loses entries alone. With 0, the pool keeps none.
3. `{f}` prints an entry as one line. The line has the SQLSTATE of the server's message and not the message, which can
   hold values from a table. `entry.server.?.message()` gives it.
4. An entry has no password, no token, no parameter and no SQL.
5. `EndCause` says why a session ended: `lost`, `server`, `protocol`, `tls`, `no_answer`, `timeout`, `unusable`, `age`,
   `retired` or `closed`.
6. A connection to a replica that finds the primary says `not_replica`. Its level is `.info`, because the pool looks
   at each endpoint.

[logs_and_traces.zig](../examples/logs_and_traces.zig) gives the entries to `stdx.log`, and each span to `stdx.trace` with
the names that OpenTelemetry has for its values.

### A `postgres://` URL

```zig
pub const ConnectionUrl = struct {
    pub fn parse(text: []const u8, buffer: []u8) Error!ConnectionUrl;
    pub fn needs_anchors(url: *const ConnectionUrl) bool;
    pub fn config(url: *const ConnectionUrl, anchors: []const tls.Anchor) Config;
};
```

1. The URL has the form of libpq: `postgres://user:password@host:port,host:port/database?name=value`. The scheme can
   also be `postgresql`. The texts go to `buffer`, and one with the length of the URL is always long enough.
2. What the URL leaves out has the default of `Config`. `Config.check` then refuses a URL without a host or a user.
3. The settings are `application_name`, `channel_binding`, `connect_timeout`, `min_protocol_version`, `options`,
   `sslcert`, `sslkey`, `sslmode`, `sslnegotiation`, `sslrootcert` and `target_session_attrs`. Another one is `error.UnknownSetting`, so a
   word with a spelling error never passes. A setting of PostgreSQL goes into `options`, as `options=-c%20geqo%3Doff`.
4. The session checks the certificate, also with `sslmode=require` and `verify-ca`, for which libpq checks less. The
   word `disable` gives cleartext. `allow` and `prefer` are `error.InvalidSetting`, because libpq then falls back to
   cleartext.
5. `sslrootcert` is a path, or the word `system`. The core opens no file, so the program reads the anchors.
6. `sslcert` and `sslkey` are paths too, of a certificate of the client and its key. A URL has both or none. The program
   reads the files and sets `Config.client_certificate`. Until then, `init` gives `error.MissingClientCertificate`.
7. A URL without a password means `Auth.certificate` when it has `sslcert`, and `Auth.trust` when it does not. A server that
   asks for a password is then refused. Only a password binds a login to the server's certificate, so
   `channel_binding=require` is `error.InvalidSetting` with `Auth.certificate`.

### Settings of a session

A program can set PostgreSQL's settings for each session of the pool, such as `search_path` or `lock_timeout`:

```zig
config.settings = &.{
    .{ .name = "search_path", .value = "shop, public" },
    .{ .name = "lock_timeout", .value = "2s" },
};
```

1. Each setting goes out in the startup message, so it costs no round trip. It is then the default of the session, and
   `RESET` goes back to it.
2. A server that does not know a setting, or does not let the user change it, refuses the session. The log then has an
   entry `start_failed` with the server's SQLSTATE.
3. The names `user`, `database`, `options`, `replication`, `client_encoding`, `application_name` and `statement_timeout`
   are `error.InvalidSetting`, because `Config` has a field for each or trompa needs its own value. So is a name that
   starts with `_pq_.`, which the protocol keeps for itself. A pool has 16 settings at most.
4. `Config.server_options` holds options as the command line of the server has them, such as `-c geqo=off`. It is
   libpq's parameter `options`, and a URL can have it by that name. Some hosted services read the name of a project
   from it.
5. `Config.session_sql` is SQL that runs once at the start of each session, before the first request. It is for what no
   setting can do, such as `LOAD`. It can hold several statements, as a script can, and it has the rest of
   `startup_ns`. When it fails or leaves a transaction open, the session ends, and the log has an entry `start_failed`
   with the cause `session_sql`.
6. The connections of `listen` and `replicate` have the settings too. They do not run `session_sql`.
7. A session goes back to the pool as a request leaves it. So a `SET` stays for the next request, and `SET LOCAL` in a
   transaction does not (§9).

### A server on the same machine

An endpoint can be the directory of a Unix socket, as `.{ .host = .{ .socket_directory = "/var/run/postgresql" } }`. The
name of the socket's file has the port in it, so `port` still counts.

1. PostgreSQL has no TLS on such a socket. So the pool uses none there, whatever `Config.tls` says. `Config.tls` still
   holds for the other endpoints.
2. A server that knows the user by `peer` asks for no password, and `Auth.trust` fits it. A password with SCRAM works too,
   without the channel binding. A token does not: `init` gives `error.TokenNeedsTls`.
3. Nothing proves the server with `Auth.trust`. The permissions of the directory alone say which program can listen
   there, so a program names a directory that no other user can write to.
4. In a URL the directory stands for the host, with `%2F` for each slash: `postgres://app@%2Fvar%2Frun%2Fpostgresql/shop`.
   The settings `host` and `port` do the same for a URL of one host: `postgres://app@/shop?host=/var/run/postgresql`.
5. The path has 103 bytes at most, because macOS takes no longer one.

### The core without rotor

The pool asks for I/O with values, so another loop, or a test, can run it:

```zig
pub fn turn(pool, now: Now, operations: []Operation) usize; // what the pool needs done now
pub fn complete(pool, id: OperationId, result: *const Result, now: Now) void;
pub fn deadline(pool) ?u64;                                 // when `take` or `turn` has something next
pub fn turn_deadline(pool) ?u64;                            // the same for `turn` alone
pub fn has_event(pool) bool;                                // whether `take` has an event
pub fn has_names(pool) bool;                                // whether an endpoint is a name to resolve
pub const operations_max, sockets_max, addresses_max: usize; // what one `turn` asks for, and one name gives

pub const Operation = struct { id: OperationId, kind: union(enum) {
    resolve: []const u8,
    connect: struct { address: Address, port: u16 },
    connect_unix: UnixSocket,   // `write_path` gives the path; it ends as a `connect` does
    receive: []u8,
    send: []const u8,
    close,
} };
pub const Result = union(enum) {
    resolved: []const Address, connected, received: usize, sent: usize, closed, failed,
};
```

The caller keeps these rules:

1. It takes events until `take` gives null. Then it calls `turn` and starts each operation.
2. It then waits for the end of an operation, up to the time of `deadline`. When that time has passed, it
   goes on at once. A null says that nothing comes by itself.
3. It calls `complete` once for each operation, with how it ended. A `send` can end with a part of its bytes.
4. A `close` ends each other operation of its connection. Their results come first, and that of the `close`
   comes last.
5. The memory of a `receive` or a `send` stays where it is until its `complete`.
6. After `close`, it goes on until `closed` is true.

`Now` holds the monotonic time, and the wall clock for the certificate's dates.

### The driver on rotor

`trompa_rotor.Driver` keeps the rules above for a pool on a rotor loop. The client has one. A program uses it
without the client when it passes the time and the random bytes itself. It maps each operation to rotor and each
event back:

```zig
pub fn Driver(comptime Pool: type, comptime options: DriverOptions) type {
    pub const loop_operations: u32; // how many it needs in `rotor.Loop.Options.operations`

    pub fn init(driver, pool: *Pool, loop: *rotor.Loop) error{NameNeedsResolver}!void;
    pub fn init_with_resolver(driver, pool: *Pool, loop: *rotor.Loop, resolver: *Resolver) void;
    pub fn drive(driver, now: Now) void;                     // starts what the pool needs
    pub fn apply(driver, event: rotor.Event, now: Now) bool; // false: another part's event
    pub fn limit(driver) rotor.WaitLimit;                    // for the loop's `wait_until`
};

pub const DriverOptions = struct {
    Resolver: type = void, // such as `cocuyo_rotor.Resolver(...)`
    tag: u32 = 0x7067,     // the high half of each `user_data`
    reactor: enum { hosted, attached } = .hosted,
};
```

1. The program owns the loop, and other parts of it can use the same one. The driver knows its own events
   by the tag, and it leaves the others.
2. An endpoint that is a name needs a resolver, which runs on the same loop and serves this driver alone.
   The driver takes the type of a question from the resolver.
3. A name is asked for both families. The pool tries one address of each in turn, and IPv6 first. So a family
   that leads nowhere costs one `connect_ns` before the other one gets its try.
4. In a loop without enough free operations, an operation waits in the driver until a later `drive`.
5. The program's clock and the loop's can differ, so `limit` counts only the time that is left.
6. The driver needs no end. Once the pool has `closed`, the loop holds nothing of it.
7. A connection whose last four answers were short leaves one receive in the loop for all that come. The kernel writes
   each answer into one of 32 buffers that the connections share, and the driver copies it into the connection's input.
   The kernel then starts no wait for each answer, and the copy of a short one costs less than that.
   - An answer that fills a buffer is a long one. The connection then receives into its own input again, with no copy.
   - A connection whose program is behind gives its receive up too, so it keeps no buffers from the others.
   - When the loop has no buffers for the driver, or the others have all of them, a connection receives by itself.
8. The driver sends with a call of its own, which never waits. The socket takes most sends whole and at once. The loop gets
   a send only when the socket has no space or the stream broke. It then waits for the space, or says what happened.

9. A driver of the kind `.attached` runs on a reactor. `init` takes `AttachedOptions`, whose task calls `run(now)` in place of
   `drive`, `apply` and `limit`. The program calls `wake` after each other call to the pool, or
   `start_operations(now)` before its next tick, which saves the tick that the task needs. It calls `leave` in the task once
   the pool has `closed`. The task can run once more after that, for the resolver, and a second `leave` does nothing. The
   pool has `turn_deadline`, which counts no event that waits for `take`, and `has_event`.

## 5. Three example programs

Each of them is a whole program, in [examples/](../examples). `zig build examples` builds them into
`zig-out/bin`. `zig build test` runs each one over TLS against a simulated server on the loopback, once for
each backend of rotor that the machine has.

- [one_query.zig](../examples/one_query.zig) runs one query and prints its rows.
- [answer_later.zig](../examples/answer_later.zig) has many callers on one loop, as an HTTP server has. Each
  gets its answer when its query ends, and one of them goes away before.
- [compare_and_swap.zig](../examples/compare_and_swap.zig) runs a transaction that happens once, however
  often it is tried. It shows what a program does with `unknown`.
- [common.zig](../examples/common.zig) is what each of them needs: the loop and the configuration. That comes
  from `DATABASE_URL`, or from `PGHOST`, `PGPASSWORD` and the other variables of PostgreSQL's own programs.

## 6. The state machine

One connection:

```text
 closed --turn--> resolving --> connecting --> tls_requested --'S'--> tls_handshake
   ^                 (a name)                    |  (direct TLS goes to tls_handshake)
   |                                             'N' or an error: closed, never cleartext
   |                                                                       |
   |                        +---- authenticating <-- startup_sent <--------+
   |                        |      SASL, then the key in steps
   |                        v
   |  backoff            greeting --ReadyForQuery--> idle <-----------+
   |                                                  | request       | ReadyForQuery, status I
   |                                                  v               |
   +---- closing <--- any failure ------ describing --> busy --------+
             ^                             (first use)   |
             |                                           | BEGIN
             |                                           v
             +------------------------------------ in_transaction --COMMIT--> committing --> idle
```

| State | Waits for | Then |
| --- | --- | --- |
| `closed` | the backoff, and a request or the health of the pool | `resolving`, or `connecting` for an address |
| `resolving` | the addresses | `connecting`, one address after another |
| `connecting` | the TCP connection | `tls_requested`; `tls_handshake` with direct TLS; `startup_sent` with `cleartext` |
| `tls_requested` | exactly one byte | `S`: `tls_handshake`. All else: `closing` |
| `tls_handshake` | the session to connect | `startup_sent` |
| `startup_sent` | an authentication request | `authenticating` |
| `authenticating` | SCRAM's messages, and its key | `greeting`, after the server's signature is checked |
| `authenticating`, with a token | the server's word on the token | `greeting`, or `closing` after a refusal |
| `greeting` | `BackendKeyData` and `ReadyForQuery` | `idle`, or `closing` when the server is not what the connection is for |
| `idle` | a request, a probe, or the end of the stream | `describing` or `busy` |
| `describing` | the statement's types | `busy`, or the request fails |
| `busy` | rows, the result and `ReadyForQuery` | `idle`, or `in_transaction` |
| `in_transaction` | the caller's next statement | `busy`, or `committing` |
| `committing` | the answer to COMMIT | `idle` |
| `closing` | the operations in flight to end | `closed` |

Rules:

1. A receive is always in flight on an idle connection. So a server that ends the connection is seen
   at once, and not by the next query.
2. `NoticeResponse` can arrive in every state after `startup_sent`. `ParameterStatus` and
   `NotificationResponse` can arrive in every state from `greeting` on. None changes the state. A notification is an
   event on the connection that listens, and any other connection drops it.
3. A message that its state does not allow, a length outside its limit, or an unknown type closes the
   connection with `cause = .protocol`. Bytes are not searched for the next message.
4. After an error, the server skips messages until Sync. So a request ends at the `ReadyForQuery` that
   answers its last Sync, as PostgreSQL's documentation requires. It never ends at a result.
5. A row longer than `message_bytes` is read and dropped. The request fails with `row_too_large`, and
   its outcome still says whether it committed.
6. `NegotiateProtocolVersion` lowers 3.2 to 3.0, and `Config.protocol_min` can refuse that. A server
   that names an option trompa did not send breaks the protocol.
7. The cancel key is 4 bytes in version 3.0, and 4 to 256 bytes in 3.2.
8. A connection prepares a statement at its first use there. It sends Close, Parse and Describe for each
   such statement of the request, then one Sync, and it waits for the types. The Close frees a name that
   an earlier Parse took, and it is no error when the name is free. When an error says that the server no
   longer has the statement, or that its plan changed, the next use prepares it again.
   A statement that names types of the database (§11) sends Parse and Describe of the query with those names before
   its own, under the same Sync. The connection keeps the statement as prepared only when the names are right too.
9. BEGIN goes out in the extended protocol, before the first statement and under the same Sync. When BEGIN
   fails, the server then skips the statements. A BEGIN in a query of its own could fail, and each
   statement after it would commit by itself.
10. The requests of one transaction can go out together. A request that waits for its types holds back
    those behind it. No request goes out behind one that belongs to another transaction. Statements that
    wait together, up to `batch_statements_max` of them, share one Sync, and each has its own end.
11. A COPY that is no `submit_copy` or `submit_load` is refused. A COPY from the client makes the server drop each Sync until the refusal. So a refusal carries a Sync of
    its own when that of the request is out. When another message of the request reaches the server before
    the refusal, the server ends the session.
12. A session has UTF-8 text. When the server reports another `client_encoding`, the connection closes.
13. A connection that closes says so when it can: `Terminate` from an idle session, then the end of the TLS
    session, or the alert that says why TLS failed. When a part of a request waits for the socket, nothing
    more goes out. The rest of that request could commit it.

14. When a statement of a transaction does not run, no other one of it can commit. Its statements that wait
    end with `transaction_aborted` and no round trip, and its commit goes out as a ROLLBACK. The server knows
    nothing of a statement with a wrong type, so it would commit the others.

15. A COPY sends Flush and not Sync after its Execute. While the server waits for data, it drops each Sync. But
    when a trigger fails before the server reads the first data, it does not drop that Sync, and an early Sync
    would then have an answer of its own. So the Sync goes out once, at the one place where the server cannot
    drop it: behind the end of the data, or as soon as the server says that it takes none. It says so with the
    data of a COPY to the client, with a result, or with an error.
16. When the pool stops a COPY from the client, it sends `CopyFail` and a cancel. The server does not act on a
    cancel while it waits for data, and it does not see `CopyFail` while it waits for a lock.
17. SAVEPOINT goes out as BEGIN does: before the first statement of its transaction, and under the same Sync. The way back
    to a savepoint is a query of its own, because the server takes nothing else after an error. It runs `ROLLBACK TO
    SAVEPOINT` and `RELEASE SAVEPOINT`, and the connection then takes statements again. The rules of §7 decide when each of
    them goes out.

### The short way of a plain request

Most requests are statements that run, with no error, no BEGIN and no COPY. Such a request is plain. The rules above cover
it, and most of them have nothing to say about it. So a connection has a short way for it, which runs first:

- **Out.** One statement that the server has prepared goes out in one step: its values, its Execute and its Sync.
- **In.** The short way reads four messages: BindComplete, the rows, CommandComplete and ReadyForQuery. When a message is not
  one of them, or says anything unusual, the general way has it.

The short way is no second set of rules. It says no to all that it does not know, and it changes nothing then. A proof
compares both ways for each plain state and each message: they lead to the same state and to the same claim (§13).

One request: `queued`, then `sent`, then `ending`, then `ended` when `take` hands over its final event.
Its slot is free at the `take` after that one.

## 7. Whether a transaction committed

Each final event says what is known. trompa says `committed` or `not_committed` only on evidence. It
never sends a request again by itself. The one exception changes nothing: the primary answers a read when a replica has
said that it is too late for it (§9, "Reads after a write").

| What happened last | One statement or a batch | A statement in a transaction | COMMIT |
| --- | --- | --- | --- |
| The last byte did not go to the socket | `not_committed` | `not_committed` | `not_committed` |
| The server was asked for the types alone | `not_committed` | `not_committed` | - |
| The server sent an `ERROR` | `not_committed` | `not_committed` | `not_committed` |
| `ReadyForQuery` came after a result | `committed` | `in_transaction` | `committed` |
| COMMIT was answered with the tag `ROLLBACK` | - | - | `not_committed`, cause `transaction_aborted` |
| The connection ended after the last byte was sent | `unknown` | `not_committed`; `unknown` once COMMIT was sent | `unknown` |
| The server sent `FATAL` or `PANIC` | as the row above | as the row above | as the row above |

A script is one request too. It ends as a statement does, with three differences:

| What the script did | Its outcome |
| --- | --- |
| It ran a COMMIT of its own, and an `ERROR` came after that | `unknown`, because a part is committed |
| It ran a ROLLBACK or a PREPARE TRANSACTION of its own, and no `ERROR` came | `unknown`, because a part is not committed |
| It left a transaction open | `not_committed`, cause `transaction_left_open`, and the connection closes |

A COPY from the client is one request too. Its last byte is that of the Sync behind the end of the data. So a COPY
whose data did not end is `not_committed`, whatever happens to its connection.

ROLLBACK and a probe change nothing, so they are `not_committed` at each end.

The question for a position (§9) goes out behind the commit, and it is a transaction of its own. When it has no answer,
the outcome stays what it was, and `Done.position` is null.

`failed` and `committed` can come together. A deadline or a cancel makes the pool drop the rows that the
program has not taken. When the statement commits all the same, its final event is `failed` with the cause of
the stop, because rows are missing, and its outcome is `committed`.

The facts behind the table, each from PostgreSQL's source or its documentation:

- **A result comes before the commit.** Outside a transaction block, `exec_execute_message` sends
  `CommandComplete` before the commit, which Sync then causes. A deferred constraint can still fail
  there. So `rows_affected` arrives with the final event and not before.
- **The last message starts the commit.** The server runs a request when it has the Sync, or the whole
  text of a query. So a request whose last byte did not go to the socket has not committed.
- **COMMIT differs.** For a statement such as COMMIT, the server commits and then sends the result. So
  its `CommandComplete` is proof, even when `ReadyForQuery` never comes.
- **FATAL proves nothing.** A server can end the connection after the commit and before
  `ReadyForQuery`. Only an `ERROR` says that the transaction ended without a commit.
- **A wait for a standby can end early.** A cancel during that wait gives a WARNING and then a normal
  result. The commit is then local, and the standby may not have it. `Done.warning` carries the
  WARNING, so a program that needs the standby can see it.

Limits of the claim:

- `committed` means what the server means by it. With `synchronous_commit = off`, or after a failover
  to a standby that was behind, the server can lose a commit that it reported.
- Some commands commit in the middle: `CALL` of a procedure that commits, `VACUUM`, and
  `CREATE INDEX CONCURRENTLY`. A command such as `CREATE DATABASE` commits at once, in a batch too.
  For these, `not_committed` speaks of the last part alone.
- A transaction's own COMMIT must go through `commit`. A statement whose first word is `BEGIN`,
  `START`, `COMMIT`, `END`, `ROLLBACK`, `ABORT` or `PREPARE` is refused at compile time, and at
  `submit_dynamic`. `ROLLBACK TO` a savepoint is allowed.

**After `unknown`.** A read that finds no row does not prove that nothing happened, because the old
server process can still commit. The safe way is a unique key for each request, with the insert first.
A second try then waits for the first one to end. `examples/compare_and_swap.zig` shows it.

### Nested transactions

A transaction can hold another one. `begin_in` starts it, and it ends with `commit`, `rollback` or `abandon`, as any other
does. When a statement inside it fails, the inner transaction is undone and the outer one goes on. So a program can try a
part that is allowed to fail. PostgreSQL has savepoints for this, and trompa sends their commands.

What a program sees:

1. **An inner transaction commits with the outer one.** Its commit ends with `done` and the outcome `in_transaction`. Only the
   commit of the outer one can say `committed`, and then everything that was kept inside is committed too.
2. **An inner one that was undone is `not_committed`.** After a failure, its commit ends with `failed` and
   `transaction_aborted`. A rollback ends with `done`.
3. **Only the innermost open transaction takes statements.** For the ones around it, `submit_in`, `begin_in` and `commit`
   fail with `NestedTransactionOpen`. The names of the handles then always say where a statement runs.
4. **A rollback of the outer transaction also ends those that are open inside it.** They give no event of their own. The same
   is true of `abandon`.
5. **A failure in the outer transaction ends the inner ones.** Its deadline and the loss of its connection do so too.
6. An inner transaction has no deadline of its own. Each of its statements and its end have one.
7. Each open transaction takes one slot of `requests`, for its end. At most `nested_transactions_max` of them can be open
   inside one transaction.
8. The commit of an inner transaction does not look at deferred constraints. The commit of the outer one does.
9. The savepoints have the names `trompa_1` to `trompa_8`. SQL of the program can have savepoints with other names.

What trompa sends for a statement in the outer transaction and two in the inner one, when the program submits all of it at
once:

```text
BEGIN; INSERT ...; Sync
SAVEPOINT trompa_1; INSERT ...; UPDATE ...; RELEASE SAVEPOINT trompa_1; Sync
COMMIT
```

Each line waits for the answer to the one before it, so this takes three round trips. Without the inner transaction, all
of it goes out at once. After a failure there is one more, for the way back.

The rules that keep the claims true:

1. **One Sync holds the statements of one transaction alone.** After an error, the server skips what is left up to the Sync. It
   must not skip a statement of the outer transaction, which goes on. A cancel ends the statement that runs, and that must
   not be one of the outer transaction either.
2. **The end of the outer transaction waits for the answer to the inner ones.** COMMIT behind a statement that fails would
   roll back all of it.
3. **Nothing goes out behind a way back until the server has answered it.** When the way back fails, the outer transaction can
   only roll back.
4. **An error in the SAVEPOINT command itself belongs to the transaction around it.** The server has no savepoint then, so
   the way back goes to the one before it.
5. **The server never learns of a transaction that has no statement.** One that ended before its first statement went out ends
   with no round trip.
6. **When the outer transaction is undone, what still runs inside it counts as its own.** The program can already have the end
   of the inner one, and its slot can have a new request.
7. **No cancel goes out during a way back.** It would hit the command that saves the outer transaction. The way back then has
   `cancel_wait_ns`, and after that the connection closes.
8. **A cancel that can still act ends the outer transaction too.** The connection must close then (§8), and the transaction
   closes with it. Its cause is `connection`.
9. **A stop of the end of an inner transaction takes two waits at most.** One is for the statement that runs, and one is for
   the way back. Each has `cancel_wait_ns`.

Random programs found that rules 6 to 9 were missing in the first form of this code (§13).

## 8. Deadlines, cancel and timeouts

Three limits, from the inside out:

1. `Config.statement_timeout_ms` is sent when the connection starts, and the server enforces it. It
   holds even when the client has died. The default is 30 s. Zero sends nothing, so the server's own setting holds.
2. `RequestOptions.deadline_ns` covers the queue, the connection and the query. The pool has no
   default for it, and the client's `timeout` has 30 s. So no query waits forever by accident.
3. `cancel` ends a request early.

When the deadline passes, or the program cancels:

1. A request that was not sent ends at once, with `not_committed`.
2. For one that was sent, the pool opens a second connection with TLS and sends `CancelRequest`. It
   then waits for the first connection's answer, because PostgreSQL gives none to a cancel.
3. When no answer comes in `cancel_wait_ns`, the pool closes the connection. The outcome follows §7.

Rules:

- **A request that found no connection says why.** It fails with `deadline`, and `Failure.connect` has the last connection
  that did not start: the endpoint, the cause, the server's error and the TLS alert. For a request to a replica, that is a
  connection to a replica. The exception is a request that the primary can also answer, when the primary does not work
  either and has failed. `Failure.connect` is null when a connection started after the one that failed, when none has
  failed yet, and for a statement whose transaction had a connection. So a deadline should be later than `connect_ns`,
  which is 5 seconds. The pool reads the reason when the program takes the event. `Status.last_failure` has it before the
  deadline.
- **A cancel never hits the next query.** The connection takes no new request until its own
  `ReadyForQuery` has come and the cancel's connection has ended. PostgreSQL's source sends the signal
  before that process ends. A proxy that ends the cancel's connection earlier breaks this rule.
- **A COMMIT is never canceled on the server.** After COMMIT is sent, the pool sends no
  `CancelRequest`. It waits until `cancel_wait_ns` and then reports `unknown`. A cancel there could
  only end the wait for a standby.
- A cancel of one statement of a transaction ends the transaction, because PostgreSQL aborts it. The
  statements that went out with it end with the same cause. When the statement is in an inner transaction, the inner one
  ends and the outer one goes on (§7).
- A `CancelRequest` goes to the address that has the session, and not to another address of the same name.
- **A cancel that can still act is a danger.** When its connection fails, nobody knows whether the server has
  it. The pool then closes the connection that it names, after the requests there have ended.
- A cancel of a single statement can meet its commit. The event then says `committed`.
- A transaction has a deadline of its own, from `begin`. When it passes, the pool rolls back. The program
  still ends the transaction: `commit` then fails with the cause, and `rollback` is done.

## 9. The pool

- **Size.** `connections` and `requests` are fixed. A request waits in one queue, in order of arrival,
  and `submit` returns `error.QueueFull` when no slot is free. The pool opens each connection at the start,
  and keeps it open. `handshakes` bounds how many log in at one time.
- **One request at a time.** A connection runs one request, one batch or one transaction. §15
  decision 6 says why independent requests do not share one.
- **Batches.** `submit_batch` sends several statements with one Sync, in one round trip. They commit
  together or not at all, and one handle covers them. Each `rows` event says which statement it is of.
- **Transactions.** `begin` takes no round trip: BEGIN goes out with the first statement. Statements
  that are submitted together go out together. `begin` also reserves the slot of the commit or the
  rollback, so neither can fail for want of a slot. A transaction joins the queue at its first statement. One
  with no statement ends without a round trip. A transaction can hold others (§7, "Nested transactions").
- **Health.** The receive of §6 rule 1 sees a connection that the server ended. For a network that
  drops packets silently, an idle connection sends a Sync every `idle_probe_ns` and must get
  `ReadyForQuery` in `probe_wait_ns`. A probe runs no SQL.
- **Channels.** With `.listener = true`, the pool has one connection more. It runs each LISTEN and UNLISTEN, one at a
  time, and no other request. Its session can be lost at any time, so the next one gets a LISTEN for each channel
  again. An UNLISTEN that waits then has nothing left to do, and its request ends. It has the login, the backoff,
  the endpoints and the probes of the others. A probe also finds that a session is gone, and with it the
  notifications.
- **Changes.** With `.replicated`, the pool has one connection more, which is open while a replication goes on. It takes no
  other request. It has the login, the backoff and the endpoints of the others, and it has no age. The status that it sends
  every 10 seconds asks for an answer, so it needs no other probe.
- **Age.** A connection of the queue is replaced after `connection_age_ns`, less a random part, so that all of them
  do not reconnect together.
- **Reconnect.** After a failure the pool waits a random time up to a bound that doubles from
  `backoff_ns_min` to `backoff_ns_max`. It resolves the name again each time. A request that waits
  keeps its place until its deadline. While no server takes a session, one connection tries at a time. A
  session that is lost waits up to `backoff_ns_min`, so that all of them do not return together.
- **Failover.** `Config.endpoints` holds up to `endpoints_max`, tried in order. The pool stays with the one
  that worked last, and it tries each of them before it waits. With
  `require = .primary`, the default, the pool refuses a server that reports `in_hot_standby` or
  `default_transaction_read_only` as on. Both are in the greeting, so the check costs no round trip. A
  SQLSTATE of `read_only_sql_transaction` closes that connection too, unless the transaction asked for
  read only.
- **Stale statements.** After "cached plan must not change result type" (`0A000`) or an unknown
  statement (`26000`), the connection forgets that statement. The request still fails, and the next
  use prepares it again.
- **Session state.** The pool does not reset a session. A program uses `SET LOCAL` in a transaction,
  and not `SET`.
- **The end.** `close` ends each request at once, with the cause `closed` and the outcome of §7. An idle
  session sends Terminate, for `terminate_ns_max` at most.
- **A deadlock that the pool cannot see.** A caller that holds a transaction and waits for a request
  outside it can wait for its own connection. The deadline ends it.

### Behind a connection pooler

A pooler such as PgBouncer stands between the clients and the server. It has fewer sessions with the server than it has
clients. With `pool_mode = transaction`, a client has one of them for one transaction, and maybe another one for the next.
With `pool_mode = session`, a client keeps its session until it goes.

What works through both modes: statements, batches, transactions, scripts, COPY, database migrations, deadlines and
cancels. PgBouncer 1.21 and later follow prepared statements when `max_prepared_statements` is more than zero, which is
the default since 1.24.

1. **PgBouncer refuses a setting that it does not know, and `statement_timeout` is one of them.** trompa sends that one
   unless `Config.statement_timeout_ms` is zero. The log then has `start_failed` with the server's error `08P01`,
   "unsupported startup parameter: statement_timeout". There are two ways out:
   - `track_extra_parameters = IntervalStyle, statement_timeout` in the configuration of PgBouncer. It then gives the
     timeout to each session of the server that it takes for this client.
   - `Config.statement_timeout_ms = 0`. The timeouts of the requests still hold, because trompa cancels a statement that
     is late. What is lost is the limit that holds when the program itself has died. The role can have one:
     `ALTER ROLE app SET statement_timeout = '30s'`.
2. The same holds for each name in `Config.settings`. A setting of the role or of the database needs nothing from the
   pooler.
3. With `pool_mode = transaction`, what belongs to a session is lost or goes to another client: `listen`, `SET` without
   `LOCAL`, temporary tables, advisory locks of a session, and `Config.session_sql`. trompa cannot see the mode, so it
   does not refuse them.
4. A replication goes to the server itself.
5. **An error of a pooler proves nothing.** When the server dies in a commit, the pooler ends its client with a FATAL error
   of its own. FATAL says nothing of the commit (§7), so the outcome is `unknown`.
6. trompa asks each session at its start whether the server is a standby. A pooler answers that for the server which it
   knew first. So an endpoint is a pooler in front of one server, and not one that shares its clients between a primary and
   its replicas.
7. PgBouncer has no SCRAM-SHA-256-PLUS, so `is_binding_required` must be false there.

### What a turn looks at

A pool can have 64 connections, and most calls are about one of them. So no call goes through them all.

- **A mark.** Each call that changes a connection marks it: the end of an operation, an event that the program let go, a
  new statement of its transaction, a cancel. `turn` looks at the marked connections alone, and then it takes the marks
  away.
- **The next time.** A connection without a mark has the time at which it next has work, such as its probe, its age or
  the end of a wait. `turn` marks it when that time has come. The pool keeps the first of these times, so a turn compares
  the time of now with one number.
- **A second mark** is on a connection that can have something for the program. `take` reads those alone. A connection
  that waits for its server has none.
- **A list of events.** The events wait in the order in which they came, so `take` finds the next one without a search.
- **No mark after most sends.** When the socket took all that a connection had, nothing follows from it.
- **The rare work apart.** A connection that starts, logs in, cancels or closes is in a set of its own. When that set is
  empty, a turn does not run the code for those. The same is true of a read that waits for a replica.

A mark too many costs time. A mark too few is a fault, because a connection then stops with work left. So the tests run
each random program twice. The second pool has a mark on each connection before each turn, and both pools must do the
same.

### Replicas

With `replica_connections`, the pool also has connections to read-only replicas. A request, a transaction or a COPY with
`.server = .replica` goes to one of them. All others go to the primary.

- **Which server is one.** `Config.endpoints` holds the primary and the replicas, in any order. A server that reports
  `in_hot_standby` as on is a replica. The pool must know the primary, so `require = .any` and `replica_connections` do
  not go together.
- **Which replica.** A new connection goes to the endpoint with the fewest connections of this kind. Chance picks among
  equals, so the pools of many programs do not all start at the same replica. Each replica needs an endpoint of its own.
  A name that leads to several replicas counts as one, and all connections can then go to the same replica.
- **Failures.** Each endpoint has a backoff of its own, because one replica can fail while the others answer. While an
  endpoint does not work, one connection at a time tries it.
- **A replica that comes back.** The connections that the others have stay there. They move as they reach
  `connection_age_ns`.
- **The queue.** Requests for a replica wait in a queue of their own. So reads that wait for a replica do not hold up
  the primary.
- **No replica.** `Config.without_replica` says who answers while no replica works. With `use_primary`, the default,
  the primary does. With `wait`, the request waits for a replica until its deadline.
- **A replica that becomes the primary.** The server says so. The pool ends that connection after the request that runs
  there, and it finds both servers again.
- **Writes.** A replica refuses a write with `read_only_sql_transaction`. The pool reports that error, and it does not
  give the write to the primary. A transaction for a replica starts with `READ ONLY`, so it is the same on both servers.
  But a single write with `.server = .replica` runs when the primary answers in the place of a replica.
- **A read that a replica ends.** A replica must apply the changes of the primary, and it can end a long read for that.
  The request fails with the server's error.

### Reads after a write

A replica gets each change some time after the primary. So a read there can miss a write that the program has just made. A
position closes that gap. It is a place in the log of the server, which PostgreSQL calls an LSN.

```zig
const write = try client.submit(Rename, .{ .id = id, .name = name }, .{ .wants_position = true });
// At its `done` event:
_ = try client.submit(ReadName, .{ .id = id }, .{ .server = .replica, .after = done.position });
```

1. `wants_position` puts a query for the position behind the request or the commit, in the same round trip. `Done.position`
   holds the answer. The `done` event waits for it, and for no longer than `probe_wait_ns`.
2. `after` puts the same query before the request, on the connection to the replica and in the same round trip. When the
   replica has the log up to that position, its rows go to the program.
3. When it has not, the pool drops the rows, and the primary runs the request. The program sees the rows of one server
   and one final event. The span is that of the last run.
4. A transaction with `after` waits for the answer to that query before its BEGIN. This costs one more round trip. When the
   replica is late, the primary runs the whole transaction.
5. The primary has each of its own changes. So a request that goes to the primary asks for no position.
6. A request that fails on the replica ends with that error, also when the replica is late. One that was stopped, or that
   lost its connection, ends too. None of them goes to the primary.
7. A position is a number. A program can keep it with a session of its user, or send it to another program that uses the
   same primary.

Limits of a position:

- It says how far a server is, and not which changes it has. A failover to a replica that was late can lose a commit that
  the old primary reported. The log of the new primary then grows past the position without it. §7 has the same limit.
- At the end of a page of the log, the primary can report a place behind the header of the next page. A replica gets there
  with the next change. Until then, the primary answers.

## 10. TLS and SCRAM

**The default is verified TLS.** `Config.tls` has no default value and three forms:

- `verify`: the certificate must reach an anchor of the caller, be valid now and carry the host's name. Pins
  can be added. An endpoint that is an address must set `server_name`, or `init` fails.
- `pins`: the server must hold a pinned key. This is the way for a self-signed certificate, whose key is
  pinned.
- `cleartext`: the program writes this word itself. No other form ever turns into it.

**Anchors.** `tls.read_anchors` reads them from the text of a PEM file. The caller names the rules for the
chains that end there, and there is no default:

| Rules | For | A server's certificate |
| --- | --- | --- |
| `web` | a public CA | lists its names, and says that it is for a server |
| `private` | a CA of one's own | RFC 5280 alone. With no list of names, its common name must match |

The certificate that PostgreSQL's documentation tells a reader to make has a common name alone, so it needs
`private`. OpenSSL before 3.2 makes it with version 1 of X.509. stdx refuses that version under each form of
trust, and libpq takes it. Such a server needs a new certificate.

**The start of TLS.**

- By default the pool sends `SSLRequest`, and reads exactly one byte. What follows that byte is read as TLS,
  and bytes that someone added fail there (CVE-2021-23222). An error message at that point is not shown to
  the program as the server's, because nothing has proved who sent it (CVE-2024-10977).
- `tls_start = .direct` saves a round trip on PostgreSQL 17 and later. An older server ends the
  connection. Each session offers the ALPN name `postgresql`, and direct TLS requires the server to select
  it.
- Sessions ask for no tickets. A resumed session carries no certificate, so it has nothing to bind.
- The startup message goes out with the client's last message of the handshake.
- A server that asks for records under 512 bytes is refused (RFC 8449). Each record adds 22 bytes, so
  shorter ones would leave no bound for the output. PostgreSQL's server asks for nothing.
- **AES needs a mode of the thread on arm64.** stdx runs AES only where its time does not depend on the data. An
  x86-64 processor always gives that. An arm64 one gives it on a thread whose bit PSTATE.DIT is set, and the client
  of `trompa_rotor` sets it. A program that runs the pool with a driver of its own calls
  `stdx.platform.set_data_independent_timing` on its thread. Without the mode, trompa offers ChaCha20-Poly1305
  alone, and a server that takes only AES refuses it. An arm64 processor before Armv8.4 has no such mode.
- When TLS fails, the program gets the alert of the side that ended it, such as `certificate_expired` or
  `unknown_ca`. The server gets it too, and writes it to its log.

**SCRAM.**

- When the server offers SCRAM-SHA-256-PLUS over TLS, the client selects it and binds
  `tls-server-end-point`. When it offers SCRAM-SHA-256 alone, the client says that it could bind. A
  server that did offer PLUS then sees that someone removed it, and refuses.
- `is_binding_required = true` refuses a server that does not offer PLUS.
- `AuthenticationOk` before the server's signature is checked closes the connection. So a false server
  cannot skip the password. `auth = .trust` is the only way to accept no authentication.
- A server that asks for MD5 or for the password itself ends the connection, and nothing is sent.
- The iteration count must be from 4,096, which RFC 7677 §4 asks for, to `iterations_max`.
- The pool draws 18 bytes for the nonce of each login from the random source of `crypto`.
- The key is derived in steps of `step_iterations_max` iterations, about 0.25 ms each on the machine
  of §2. The loop serves other work between two steps.
- The pool keeps the client's and the server's key for one salt and count, not the password's own
  derived key. A reconnect then costs no PBKDF2. `set_password` and `close` wipe them.
- A password must be ASCII without control characters (§16 ruling 4).

### Tokens and passwords that change

An identity provider gives a program a token that is good for some minutes or hours. trompa has no HTTP client, so the
program gets the token, and the pool asks for it.

```zig
.auth = .{ .token = .{ .form = .oauth } },    // or .password_in_clear_text
.auth = .{ .scram = .{ .password = null } },  // a password that the program gives later

.credential_wanted => {},                     // the program gets a token, now or later, and then:
try client.set_token(token, .{ .valid_for = .fromSeconds(900) });
```

| `form` | What the server asks for | Where it works |
| --- | --- | --- |
| `oauth` | the SASL mechanism OAUTHBEARER (RFC 7628) | PostgreSQL 18 and later, with a validator module |
| `password_in_clear_text` | the password as it is | servers that check a token, or that ask PAM or LDAP |

1. **The pool asks once.** `credential_wanted` comes when a connection must log in and the pool has nothing that it can
   show. No connection starts until the answer. The requests keep their places in the queue, and their deadlines.
2. **The answer is `set_password` or `set_token`,** at any time. A program can also call it before the pool asks, and
   the pool then does not ask. The pool copies the text.
3. **A token has a time.** When `valid_for` has passed, the next login needs another one. The sessions that run go on,
   because the server looks at a token in the login alone.
4. **A refusal ends a token too.** The server says with the code 28P01 or 28000 that it does not take what the client
   showed. The pool then waits its backoff, and asks. A password in `Config` stays, as before: the pool shows it again.
   A server that gives one of these codes before it asked says nothing of the token.
5. **`Status.wants_credential`** is true from the event to the answer. `Status.token_demand` is what a server says that
   refused a token of OAuth: JSON with the issuer and the scope that it wants. It is text of the server, cut at 512
   bytes.
6. **A token needs TLS.** Who gets a token can use it, and in this login the server proves nothing beside its
   certificate. So `init` refuses a token with `cleartext`, and both other forms of `Config.tls` check who the server is.
7. A server that takes the login and did not ask for the token is refused, as with SCRAM.
8. A token of `oauth` has the characters of RFC 6750 §2.1. The other form takes each text without a zero byte. The
   longest is `PoolOptions.token_bytes`.
9. The pool wipes the text when a new one comes, and when it closes.

### A certificate of the client

A server can ask who the client is in the handshake of TLS. In its `pg_hba.conf`, the method `cert` takes a certificate in
place of a password, and `clientcert=verify-full` asks for one beside the password.

```zig
.auth = .certificate,
.client_certificate = .{ .certificates = certificates, .key = key }, // the texts of two PEM files

try client.set_client_certificate(.{ .certificates = renewed, .key = renewed_key }); // before the first one expires
```

1. **The certificate is apart from `auth`.** A program that logs in with a password sets `client_certificate` beside `.scram`.
   `Auth.certificate` says that the server asks for nothing more. On the wire it is as `.trust`: the server says that the
   login is good, and does not say how it knows the client.
2. **The texts.** `certificates` begins with the certificate of the program. Each one between it and an authority that the
   server knows comes behind it. `key` is the block `PRIVATE KEY` or `EC PRIVATE KEY`, without a passphrase. The key is of
   P-256, or of RSA with 2,048 to 4,096 bits. `init` refuses a key that is not of the first certificate.
3. **The core opens no file.** The pool copies what it needs in `init`, so the texts can go after that. It wipes a key when
   the last handshake with it is over and a new certificate has come. It wipes each key when it closes, and
   `trompa_rotor`'s client does that also when its `init` fails.
4. **A certificate needs TLS.** `init` refuses one with `cleartext`. A Unix socket has no TLS, so `Auth.certificate` with a
   socket directory is refused too.
5. **Each connection shows it,** also the one that brings a cancel. PostgreSQL reads no login there, but PgBouncer with
   `client_tls_sslmode = verify-full` refuses a client that shows none. A server that does not ask gets nothing.
6. **The server refuses late.** With TLS 1.3 the client is connected before the server reads the certificate (RFC 9846 §2).
   The failure is then `tls` with the alert of the server, such as `certificate_expired` or `unknown_ca`. PostgreSQL takes a
   client that shows no certificate, and refuses it later with the code 28000.
7. **A new certificate** is for the handshakes that start after the call. The sessions that run go on, because the server
   looks at a certificate in the handshake alone. A handshake reads the certificate until it is over, so the pool has memory
   for two. A third one while the first is in use is `error.HandshakeRunning`, and works some seconds later. After an
   error, the certificate from before stays.
8. **P-256 is the better key.** Before it takes a key, stdx signs with it and checks the signature. On the machine of §2,
   that takes 13 µs for P-256. It takes 69 ms for RSA with 2,048 bits, and 0.49 s with 4,096. The loop does nothing else in
   that time. Each handshake then costs 0.12 ms more with P-256, and 1.4 ms more with RSA of 4,096 bits.

### A password for another role

A program that makes roles gives the server a password for each one. SQL has no parameters there, so the password would
stand in the text of the command, and in the server's log. The program sends what the server stores instead:

```zig
var salt: trompa.stored_password.Salt = undefined;
try io.randomSecure(&salt);
var buffer: [trompa.stored_password.text_bytes_max]u8 = undefined;
const text = try trompa.stored_password.write(crypto, &buffer, password, .{ .salt = &salt });
// CREATE ROLE app LOGIN PASSWORD '<text>'
```

1. The text is `SCRAM-SHA-256$<iterations>:<salt>$<StoredKey>:<ServerKey>`, as `scram_build_secret` of PostgreSQL makes
   it. It has no quote and no backslash.
2. The text lets nobody log in, because the server keeps a hash of the client's key. But someone who has it can guess
   passwords, so a program keeps it as a secret.
3. The password has the rules of a login. An empty one is an error, because the server then takes the password away.
4. `crypto` is the value of `stdx.crypto.init`, which a program makes once from the features of its CPU.
5. The count of iterations is 4,096 by default, as the server's own is, and 100,000 at most. The call does all the work
   at once, about 1 us for each iteration.

## 11. Types

| PostgreSQL | Zig | Notes |
| --- | --- | --- |
| `bool` | `bool` | |
| `int2`, `int4`, `int8` | `i16`, `i32`, `i64` | exact: an `i64` field does not read an `int4` column |
| `oid` | `u32` | |
| `float4`, `float8` | `f32`, `f64` | |
| `numeric` | `trompa.Numeric` | exact: an `i128` and the count of its decimals; `NaN` and the infinities are kinds of their own |
| `text`, `varchar`, `bpchar`, `name` | `[]const u8` | checked as UTF-8 on the way in and out |
| an enum that a database made | a Zig `enum` with the same names | a name that the Zig enum does not have is `error.UnknownEnumLabel` |
| `bytea` | `trompa.Bytes` | |
| `uuid` | `trompa.Uuid` | 16 bytes |
| `date` | `trompa.Date` | days from 1970; `infinity` is a value of its own, here and in the next rows |
| `time` | `trompa.Time` | microseconds from midnight |
| `timestamp` | `trompa.LocalTimestamp` | a day and a time with no zone, so it is no moment |
| `timestamptz` | `trompa.Timestamp` | microseconds from 1970 |
| `interval` | `trompa.Interval` | months, days and microseconds, because no part is a fixed count of another |
| `json`, `jsonb` | `trompa.Json`, `trompa.Jsonb` | the JSON text, for `stdx.encoding.json`; the version byte of a `jsonb` must be 1 |
| `inet`, `cidr` | `trompa.Inet` | an address and the bits of its prefix |
| arrays of these | `trompa.Array(T)`; `[]const T` as a parameter | one dimension; `Array(?T)` allows NULL elements |
| any, as NULL | `?T` | NULL into a field that is not optional is `error.UnexpectedNull` |

- `client_encoding` is set to UTF-8 at the start, and a server that reports another one is refused.
- A column of a domain reads as its base type.
- Each database gives an enum an id of its own, which trompa cannot know when a program compiles. So a Zig enum
  without `postgres_type` takes each type that is not built in, and it checks the names in each value.
- The server chooses the type of each parameter, and trompa checks it. PostgreSQL gives a parameter of a
  domain the type of the domain, so such a parameter needs a cast in the SQL, as `$1::text`. A `[]const u8` goes to each
  of the four text types, and a `[]const []const u8` to an array of each.
- `$1 IS NULL` alone gives the server no type to choose, and it answers with an error. A cast helps here
  too.
- A `timestamptz` or a `timestamp` later than January 294247 reads as `error.TimestampOutOfRange`. PostgreSQL
  can hold almost 30 years more, and an `i64` that counts from 1970 cannot.
- A `numeric` with more digits than an `i128` holds reads as `error.NumericOutOfRange`, and it is never cut. Each
  number of 38 digits fits, whatever its scale. PostgreSQL can hold 131,072 digits, and SQL can cast such a number
  to `text`.
- `Numeric`, `Date`, `Time`, `Timestamp` and `LocalTimestamp` have a `format`, so `{f}` prints them. No type here
  reads a text of a date or a time, because PostgreSQL has a setting for the order of its parts.
- An array is read in place by an iterator, so its length needs no limit of its own. The read of the row
  checks each element first, so no step of the iterator can fail.

### Ranges

`trompa.Range(T)` holds a range of `i32`, `i64`, `trompa.Numeric`, `trompa.Date`, `trompa.LocalTimestamp` or
`trompa.Timestamp`, which are PostgreSQL's six ranges. `trompa.Multirange(T)` holds a list of ranges, such as an
`int4multirange`.

```zig
const stay: trompa.Range(trompa.Date) = .from(arrival, departure); // with the first day and without the last one
```

A range is `empty`, or it is `between` two bounds. A bound is `none`, `included` or `excluded`. PostgreSQL writes a range of
whole numbers or days with its lower bound included and its upper bound excluded.

### Types that a database made

Such a type has a name in the SQL of the database, and an id that is another one in each database. A Zig type says the name in
`postgres_type`, as SQL writes it:

```zig
const Address = struct {
    street: []const u8,
    zip: ?i32,

    pub const postgres_type = "shop.address"; // CREATE TYPE shop.address AS (street text, zip int4)
};
```

| PostgreSQL | Zig |
| --- | --- |
| a composite type, or the row type of a table | a struct with the attributes in their order, and `postgres_type` |
| `record`, as `ROW(id, name)` gives | the same, with the name `record`; for a column alone |
| an enum | an enum with `postgres_type`; it then takes that type alone |
| `vector` and `halfvec` of pgvector | `trompa.Vector`, `trompa.HalfVector` |
| `hstore` | `trompa.Hstore` |
| another type, such as `geometry` of PostGIS | `trompa.Binary("geometry")`, with the bytes that PostgreSQL sends and takes |
| another type that the program reads and writes itself | a struct with `postgres_type`, `from_postgres` and `to_postgres` |
| arrays of these | as arrays of the other types |

1. **trompa checks such a type before the statement runs, as it checks each other one.** When a connection prepares a
   statement, it also asks the server to describe the names, with a query that never runs:
   `SELECT NULL::shop.address, (NULL::shop.address).*`. The answer has the id of each name, and the name and the type of each
   attribute. It comes in the round trip that the preparation takes anyway.
2. The attributes must have the names, the order and the types of the struct's fields. When one differs, the request fails
   with `type_mismatch`.
3. A name that the database does not have fails the request with the server's own error. The next use asks again. So a
   program can make an extension with a migration, and then use its types on the same connections.
4. The name is looked up as in all SQL, along the `search_path` of the session.
5. A value of a composite type also holds the count of its attributes and the id of each. trompa checks them in each value,
   up to the ids that only the database knows.
6. The server gives no names for a `record`. So a field of one cannot have a type with a `postgres_type`.
7. `rows.get` for SQL that is known only at run time does not take such types, because nothing has checked them. A cast to
   a built-in type helps, such as `embedding::real[]`. `Replicated` does not take them yet.
8. `trompa.Vector.from(numbers)` is a parameter. A vector from a row keeps its numbers there: `count`, `at` and `copy_to`
   read them. `trompa.Hstore` has the same two forms, and an iterator.

A type of the program's own has two functions. `from_postgres` reads what `typsend` of the type writes, and `to_postgres` writes
what `typreceive` reads:

```zig
const Point = struct {
    x: f64,
    y: f64,

    pub const postgres_type = "point";

    pub fn from_postgres(bytes: []const u8) trompa.ReadError!Point {
        var reader: trompa.BinaryReader = .init(bytes);
        const point: Point = .{ .x = try reader.float(f64), .y = try reader.float(f64) };
        try reader.finish();
        return point;
    }

    pub fn to_postgres(point: *const Point, writer: *trompa.BinaryWriter) trompa.WriteError!void {
        try writer.float(f64, point.x);
        try writer.float(f64, point.y);
    }
};
```

trompa writes the length before the value itself. `from_postgres` gets bytes that a server sent, so it must check each length.

## 12. Named limits and memory

Each limit is in its module's `limits.zig` with the reason for its value. "Option" means that
`PoolOptions` or `Config` sets it, and the value here is the default. Values are chosen and not
measured, unless the reason says otherwise.

| Limit | Value | Reason |
| --- | --- | --- |
| `connections` | 8, option | at most 64, with those to replicas |
| `replica_connections` | 0, option | each takes as much memory as one to the primary |
| `requests` | 64, option | at most 4,096; bounds the queue |
| `statements_max` | 256 | one bit each on every connection |
| `parameters_max` | 64 | the protocol allows 65,535 |
| `columns_max` | 64 | PostgreSQL allows 1,664 in a result |
| `named_types_max` | 32 | the types of one statement that have a name, with those inside a composite type |
| `named_columns_max` | 128 | those types and their attributes, which are the columns of the query that names them |
| `batch_statements_max` | 16 | bounds the results that one handle waits for |
| `nested_transactions_max` | 8 | the transactions that are open inside one, each as a savepoint of the server; a program with more is probably in a loop |
| `numeric_scale_max` | 16,383 | PostgreSQL's own limit for the decimals of a `numeric` |
| `numeric_digits_max` | 11 | the digits of base 10,000 that an `i128` can fill |
| `requests_max` | 32 | the requests of one transaction that a connection has sent or will send |
| `session_settings_max` | 16 | the settings that a program gives to each session |
| `settings_max` | 7 | what trompa sets in a startup message, beside the settings of the program |
| `request_bytes` | 8,192, option | the parameters of one request; more is `error.RequestTooLarge` |
| `message_bytes` | 65,536, option | the longest server message that is kept whole, such as a row |
| `record_bytes_max` | 16,645 | RFC 9846: 5 for the header, 16,384, and 256 for expansion |
| `peer_record_bytes_least` | 512 | the shortest records that a server can ask for |
| `anchors_max` | 256 | a system's own list has about 150 |
| `handshake_bytes_max` | 20,480 | a chain of four certificates of 3,072 bytes, which is stdx's limit for each |
| `flight_bytes_max` | 2,421 | the client's first message with the longest name; the output has this much space |
| `client_certificates_max`, `client_certificates_bytes_max` | 4 and 8,192 | what a client shows. One with an RSA key of 4,096 bits has about 2,000 bytes |
| `shown_flight_bytes_max` | 11,609 | `flight_bytes_max`, and 9,188 for the messages that show them, in their records; the output of such a client has this much space |
| `identities_max` | 2 | the certificate that new handshakes show, and the one before it |
| `output_bytes` | 32,768, option | one sealed write; a longer request takes several, but it holds the longest statement, sealed |
| `statement_overhead_bytes_max` | 512 | what a statement needs in the output beside its SQL and its parameters |
| `handshakes` | 2, option | logins at one time, with 40 KiB of memory each; a pool with one connection has one |
| `cancels` | 1, option | `CancelRequest` connections at one time, at most 8; others wait |
| `cancel_message_bytes_max` | 1,024 | what such a connection sends and receives beside its handshake |
| `begin_bytes_max` | 80 | the longest BEGIN |
| `endpoints_max` | 8 | |
| `addresses_max` | 16 | cocuyo's own limit for one name |
| `host_bytes_max` | 253 | the longest DNS name in text |
| `socket_path_bytes_max` | 103 | the longest path of a Unix socket on macOS; Linux takes 107 |
| `password_bytes_max` | 1,024 | |
| `token_bytes` | 8,192, option | the longest token; `output_bytes` must hold it. At most 65,471, because PostgreSQL takes 65,535 bytes in a message of a login |
| `token_demand_bytes_max` | 512 | what the pool keeps of the server's word on a token |
| `channel_bytes_max` | 63 | PostgreSQL's limit for a name; it cuts a longer one |
| `channel_request_bytes_max` | 200 | the name, and an UNLISTEN with each byte of the name written twice |
| `notification_bytes_max` | 8,068 | the longest NOTIFY of PostgreSQL; a pool that listens needs this `message_bytes` |
| `error_field_bytes_max` | 512 | each text field of a server error, then cut |
| `cancel_key_bytes_max` | 256 | the protocol's documentation, version 3.2 |
| `scram`'s `message_bytes_max` | 2,048 | PostgreSQL's own messages are far shorter |
| `nonce_bytes_max`, `salt_bytes_max` | 256, 128 | PostgreSQL's have 48 characters and 16 bytes |
| `scram`'s `iterations_min`, `_max` | 4,096 and 100,000, options | RFC 7677 §4; about 96 ms of CPU in all, measured in §2 |
| `scram`'s `stored_password_bytes_max` | 135 | the text of a stored password with the longest count |
| `step_iterations_max` | 256 | one step of the login's key: about 0.25 ms, computed from §2 |
| `connect_ns` | 5 s, option | for each address |
| `startup_ns` | 10 s, option | from the TCP connection to `idle` |
| `cancel_wait_ns` | 5 s, option | then the connection is closed |
| `idle_probe_ns`, `probe_wait_ns` | 30 s and 5 s, options | |
| `connection_age_ns` | 30 min, option | less up to a tenth, at random; the connection that listens has none |
| `backoff_ns_min`, `_max` | 100 ms and 10 s, options | |
| `replication_status_ns` | 10 s | how often the server of a replication receives how far the program is |
| `replication_timeout_ns` | 60 s, option | the default of PostgreSQL's own `wal_receiver_timeout` |
| `replication_command_bytes_max` | 1,024 | the longest command that starts a replication |
| `name_bytes_max` | 63 | PostgreSQL's limit for the name of a slot, a publication, a schema or a table |
| `terminate_ns_max` | 1 s | how long the last words of a connection wait for the socket |
| `backoff_doublings_max` | 32 | `backoff_ns_max` stops the wait earlier |
| `operations_per_connection_max` | 3 | a receive, a send and a close |
| `family_addresses_max` | 16 | the driver's, for each family of a name; the pool takes as many in all |
| `request_timeout_default` | 30 s, option | the client's, for each request |
| `hosts_line_bytes_max`, `hosts_lines_max` | 4,096 and 1,000,000 | the client's, for `/etc/hosts`; it passes over a longer line |
| `resolv_conf_bytes_max` | 16,384 | the client's; cocuyo reads 256 lines of that file |
| `questions_per_name_max` | 2 | one for each family |
| `datagram_buffers_max`, `stream_buffers_max` | 8 and 2 | the client's, for the answers of name servers |
| `buffer_gap_bytes` | 192 | the space behind each output and each request's parameters. Without it, those buffers begin at one place of the processor's first cache, which has 4 to 8 places for them |
| `log_entries` | 64, option | at most 4,096; more is dropped and counted |
| `log_message_bytes_max` | 256 | the server's words in an entry of the log, then cut |
| `shared_buffers_max`, `shared_buffer_bytes_max` | 32 and 2,048 | the driver's, for short answers (§4) |
| `short_answers_min` | 4 | the short answers in a row before a connection uses them |
| `events_per_tick_max` | 64 | what `wait` takes from the loop at one time |
| `own_tokens_max` | 4,096 | the tokens of the program's own requests, beside polled queries; the first page of the memory has no query |
| `schema_table_bytes_max` | 58 | the name of the table of versions; its key has 5 bytes more, and a name of PostgreSQL has 63 |

**Memory at the defaults, measured.** `Pool(.{})` takes 2,148,288 bytes, which is 2.05 MiB:

| Part | Bytes for each | Count | Bytes |
| --- | --- | --- | --- |
| A connection's input, for a message and a record | 82,181 | 8 | 657,448 |
| A connection's output, and the gap behind it | 32,960 | 8 | 263,680 |
| A connection's state, with 24,352 for its TLS session | 41,824 | 9 | 376,416 |
| The memory of a handshake | 40,960 | 3 | 122,880 |
| A request, its parameters and the gap behind them | 9,776 | 64 | 625,664 |
| An entry of the log | 336 | 64 | 21,504 |
| The input and the output of the connection for a cancel | 30,302 | 1 | 30,302 |
| The password or the token | 8,192 | 1 | 8,192 |
| A certificate of the client and its key | 10,688 | 2 | 21,376 |
| Why the last request found no connection | 4,456 | 1 | 4,456 |
| The rest of the pool | | | 16,370 |

A connection to a replica takes 156,928 bytes more. For their handshakes, the pool has the memory of up to `handshakes` more logins. The
connection of a replication takes 197,952 bytes more, with the memory for its handshake. The shared buffers of a driver take
131,616 bytes. Half of them are lost, because the kernel wants the buffers at a multiple of 64 KiB, and a program cannot give
that to each variable.

TLS opens a record where it lies in the input buffer. The plaintext then moves down to join the part
of the message before it. That is one copy for each byte, and rows are read in place after it.

**Cost, measured.** `bench/` runs a pool against recorded words of a server. So the numbers hold the work of
trompa alone, with no socket and no server. They are of the machine of §2 on 2026-12-24, in
ReleaseSafe. A request goes from `submit` to its last event, on a pool of the default sizes with all its
connections open, in cleartext. A row has four columns.

| Work | Instructions | Fastest time |
| --- | --- | --- |
| Read a row with no column | 43 | 2 ns |
| Each scalar of §11 in a row, beside that | 12 to 117 | 1 to 9 ns |
| A `numeric` of 10 digits, beside that | 349 | 20 ns |
| An array of 8 `int8`, beside that | 477 | 18 ns |
| A statement with no row | 4,643 | 0.24 µs |
| A statement with one row | 5,471 | 0.29 µs |
| A statement with 100 rows | 22,632 | 1.1 µs |
| SQL that is known only at run time, with one row | 10,295 | 0.60 µs |
| A batch of three statements | 8,124 | 0.44 µs |
| A transaction of two statements, in three round trips | 21,985 | 1.2 µs |
| A transaction of one statement, with one of one statement inside | 25,647 | 1.6 µs |
| A load of 500 rows of five columns | 154,011 | 6.7 µs |
| A new pool of one connection, in cleartext | 74,239 | 35 µs |
| The same with TLS and SCRAM, at 4,096 iterations | 56,224,948 | 4.1 ms |

The times are the fastest of three runs, because other work on that machine slowed the medians by up to half.
The counts are for the oldest x86-64 processor, and the times are for that machine's own.

These rules keep the counts low:

- **A turn looks at the connections with work alone** (§9), and an event stays in its connection until `take`.
- **A row is read once.** When it comes, trompa looks at its length alone. The read of a row checks its count of columns
  and the place of each value. The next event does the same for each row that the program did not read. A row that breaks
  the protocol ends the rows, and then the session. A row is written where it stays, because the processor waits for a
  value that is copied right after its write.
- **A value of one size is one read.** Its length and its bytes get one look at the end of the row. A short text of ASCII
  is two reads that overlap, and any other text goes to stdx.
- **The next request takes the slot of the one that ended last**, because the processor still has that slot in its cache.
- **The messages that never change are made at compile time**, such as the names of the statements and "Execute".
- **A request is planned once**, when it can go out.

The key of the password is almost all of a login's time. The pool keeps the key, so a reconnect does not pay for it
again (§10).

## 13. Tests and proofs

- **The simulated server.** `sim` holds a server of the protocol on a virtual clock and one seed. It runs a
  script: rows, errors, notices, delays, and an end at any point. Its SCRAM is apart from the client's,
  over stdx's hashes, and it can play a server that does not know the password. Its TLS is stdx's server
  side, so both sides of that test share one library. A real server is the check of that library.
- **Recorded conversations.** A test that trusts a wrong model of the server proves nothing. So a script
  records conversations with a real PostgreSQL: errors, transactions, deferred checks, timeouts, cancels
  and a COPY. The simulated server must send the same messages, and commit the same change. Another script
  records logins. With the same random bytes, trompa must send what the real server accepted.
- **Every byte.** Each script runs once for each position in the stream, cut there into two reads. It
  runs again with the stream ended there. The simulated server knows whether it committed, and the
  test compares that with the outcome of §7. `unknown` is allowed, and a false claim is not.
- **Random programs.** A simulated network joins a pool to three simulated servers, over TLS or not. It
  gives each piece of the stream a time of its own. Connections are refused, streams go silent, servers
  crash and come back, and a cancel can act late. From each seed, a program submits, cancels, pauses and
  ends transactions at random. A ledger holds each claim of an event against what the servers committed. In half of
  the seeds, two of the servers are replicas that apply the log late, and one of them can become the primary. The ledger
  then also checks that a read after a position has each change before it. In half of the seeds the pool also replicates. The
  program then confirms late, stops and starts again, and the ledger checks that it misses no change.
  In a quarter of the seeds, the transactions hold others, up to the limit. The ledger knows which writes each of them keeps.
  The network also refuses work that a driver would start late, because `deadline` did not say so.
- **Real sockets.** The simulated server also listens on the loopback, beside a small name server. The tests
  of the driver and the examples run against it, once for each backend of rotor: io_uring and epoll on
  Linux, and kqueue on macOS. Each test ends with a look at the descriptors, so a socket that stays open is
  found.
- **Fuzz.** The decoder of `wire` takes any bytes, and so do the array, `hstore` and SCRAM parsers. Nothing may
  halt, and nothing may read past its input. A seed corpus holds one of each message.
- **Cost.** `zig build bench` times each case of `bench/`. A time says something of one machine, so nothing
  checks it. `zig build instructions` counts the instructions of each case under valgrind, and a count that
  moves by 2% fails. valgrind is a tool of that check alone, and nothing links it.
- **Mutations.** Each check has a mutation that breaks it and a test that fails, in
  `docs/mutations.md`.
- **Real servers.** `tools/check_servers.py` starts PostgreSQL 15, 16, 17, 18 and 19, each with TLS and a
  private CA. It checks protocol 3.0 and 3.2, direct TLS, both SCRAM forms, both forms of a token, certificates of the
  client, and each end of a request in §7 that a server can cause. It compares each type, both ways, with the server's text. It kills a server in
  three places: when a commit is done but not answered, in the middle of a commit, and before one. After the
  restart, it compares the outcome with what the database holds. Then it fails over to a standby. A primary with two
  replicas comes last. The replicas stop applying changes, die and come back, and one becomes the primary while
  requests run. In all of that, no read misses the write whose position it has. Transactions inside others are kept, undone
  and canceled, and the table then holds what the events say. A replication gets each kind of change and
  each type. Its server is killed, also in a long transaction. Another database then writes more log than a slot may keep,
  and the slot of the quiet program is not lost. The slot of a program that confirms nothing is.
- **PostgreSQL's own recordings.** The research for this design found no official conformance suite
  for clients. PostgreSQL's source holds recorded conversations of libpq, in
  `src/test/modules/libpq_pipeline/traces/`. trompa does not use them. They hold the fields of each
  message and not its bytes, and the recorded conversations above cover the same cases with bytes.
- **The specification at hand.** `docs/specs/` keeps the protocol's documentation from PostgreSQL's
  source and RFC 5802, 5929 and 7677, unmodified, with their SHA-256 sums. The code cites them.

**Proofs.** A test takes samples, and a proof covers each input up to a bound. Two tools share the work:

| Tool | Covers | Where | When it runs |
| --- | --- | --- | --- |
| sapo | the Zig code that runs, for each input | `spec/sapo/`, as in colibri | `zig build verify`, on each push |
| TLA+ | the order of events between the client, the server, a cancel and a lost connection | `spec/tla/` | `zig build tla`, on each push |

sapo proves the decoder, for a body of up to 64 bytes:

- A frame lies in its input and in its limit. A cut at any byte gives the same frame or none.
- Each reader of a body, or of an array in it, reads each byte once, and none past the end.
- Each value that is written reads back as itself.
- No input makes a safety check or an assertion fail.

sapo proves the state machine by induction. The proof takes any state that keeps the invariant and any
message, and shows that the next state keeps it. So the invariant holds for a stream of any length:

- `committed` comes only after the server's own answer to the commit.
- `not_committed` comes only after an error or a rollback, or when the commit never went out.
- After an error, only `ReadyForQuery` can follow.
- A transaction goes on after the way back to a savepoint only when the server went back and has it open.
- The short way of a plain request does what the general way does (§6).

The TLA+ models cover what one process cannot see. The first is `spec/tla/commit_outcome/`. It holds a client with one
connection, the server's process, a cancel on a connection of its own, and a network that breaks any of
them. It is written from §6 to §8 and not from the code. TLC visits each state that it can reach with two
requests, and with two breaks or two stops. It finds none of these:

- A request that was reported as `not_committed`, and that committed before that or later.
- A request that was reported as `committed`, and that is not durable as a whole.
- A cancel that ends another request than its own.
- A request that never ends, or a client that waits for ever.

A model can also hold because it reaches nothing. So six more runs show that the cases of interest occur, such
as a server that commits after the client has lost it. Eleven others each break one rule of the client, and TLC
finds a violation in each.

Four more models have the same three kinds of runs:

- `spec/tla/copy_data/` holds the Sync of §6 rule 15 and the stop of rule 16. Each Sync has one answer, a COPY that was
  stopped keeps no row, and each stop ends.
- `spec/tla/listen/` holds the channels of §4. It has writers that notify in their transactions, the queue of the
  server, and sessions that end without a word. A program that reads its table at each event knows each change once
  no message is on its way. TLC finds no state in which it waits and has missed one.
- `spec/tla/replicate/` holds the slot of "Logical replication", with a server that dies, a standby that takes over, and a
  slot that somebody makes again. The program misses no commit that it is not told of, and a slot with no change for the
  program keeps no log for ever. A replication that ends with `slot_lost` has a reason.
- `spec/tla/nested_transactions/` holds the rules of §7, "Nested transactions", with a cancel that can act late and a
  connection that breaks. Each claim is true of what is durable. A transaction that the program commits is lost only for an
  error of its own, or with one around it.

A probe sized the sapo proofs on small stand-ins for this code, on the machine of §2:

| Proof | Result |
| --- | --- |
| A frame, and a frame cut at any byte, 64 bytes of input | proved, 1.7 s each |
| The end of a string in 64 bytes, with a loop invariant | proved, 2.0 s |
| A row of any count of columns in 64 bytes, with a loop invariant | proved, 8.3 s |
| A row of up to 4 columns in 64 bytes, with each loop unwound | proved, 34 s |
| The fields of an error in 16 bytes, with each loop unwound | no result in 55 s |
| One step of a machine with five states, by induction | proved, 0.7 s |

The first run of the last proof failed, because the probe's invariant left out one case. sapo printed
the state and the message that broke it.

So each reader is a function with one loop at most, and each loop has an invariant. The two proofs with
an invariant gave no result in 45 s for a body of 65,536 bytes, so 64 bytes is the bound. Fuzzing and
the every-byte test cover longer bodies.

## 14. Build plan

Each step ends when its gate passes. `zig build test` runs the lint first in every step.

1. **The tree.** Build files, `CLAUDE.md`, pepegrillo's lint and the complexity limit of 15, the pins
   of the tools, and `zig build verify`. Gate: the lint passes, and each rule fails on a planted fault.
   Done on 2026-12-22. stdx, rotor and cocuyo are pinned in the step that first uses each.
2. **`core` and `wire`.** Gate: golden bytes for each message, sapo's proofs of the decoder, and the
   fuzzer finds nothing in an hour. Done on 2026-12-22. `Handle` and `Outcome` join `core` in the steps
   that use them, 8 and 5.
3. **`value` and `Statement`.** Gate: golden bytes for each type, with NULL, the limits and arrays.
   Done on 2026-12-22, with bytes from PostgreSQL 16.
4. **`sim`, in cleartext.** The scripted server and the virtual clock, before the code that they test.
   Gate: one seed replays the same bytes. Done on 2026-12-22. It also answers 35 conversations as
   PostgreSQL 16 did.
5. **`connection`, in cleartext.** Start, simple requests, errors, batches and transactions. Gate: the
   every-byte test, each row of §6 and §7, and sapo's proof of the state machine. Done on 2026-12-22.
   The pool uses it, so the root exports only `Outcome`, `Cause` and `ServerError` from it.
6. **`scram`.** Gate: the example of RFC 7677 §3, a wrong server signature, and each limit. Done on
   2026-12-22. It also sends what a PostgreSQL 16 server accepted, with and without the binding.
7. **`tls`.** The session, the binding and direct TLS. Gate: the every-byte test over TLS, and each bad
   certificate of a table is refused. Done on 2026-12-23. It also logged in to a PostgreSQL 16 server, with
   the login bound to certificates of each kind. That server has no direct TLS, so step 10 checks it.
8. **`pool`.** The queue, transactions, deadlines, cancel, probes, backoff and endpoints. Gate: random
   scripts from 10,000 seeds keep the rules of §4 and §7. Done on 2026-12-23.
9. **`trompa_rotor`.** The driver, with cocuyo for names. Gate: the three examples run against a
   simulated server on the loopback, with io_uring, epoll and kqueue. Done on 2026-12-23. The client came
   before the first release, and its gate is the same with its own tests.
10. **PostgreSQL 15 to 19.** Gate: the real servers' checks of §13, over TLS, on each version. Done on
    2026-12-23, on 15.20, 16.16, 17.12, 18.7 and 19.0.
11. **The model.** A TLA+ model of a commit, a cancel and a lost connection. Gate: TLC finds no
    `not_committed` for a transaction that committed, and no cancel that hits another request. Done on
    2026-12-23.
12. **Cost.** Benchmarks, an instruction count for each decode, and a first release. The benchmarks and the
    counts were done on 2026-12-23. The first release is 0.1.0.
13. **COPY**, for 0.2.0. First the messages and `sim`, then a TLA+ model of §6 rule 15, then the connection, the
    pool and the client. Gate: the every-byte test, sapo's proofs, random scripts with COPY from 10,000 seeds, and the
    checks on PostgreSQL 15 to 19. Done on 2026-12-23.
14. **LISTEN and NOTIFY**, for 0.2.0. First `sim` with the queue of the server, then the connection, the pool and the
    client, and a TLA+ model of §4's rules 1 and 2. Gate: random scripts from 10,000 seeds in which a program that
    reads the changes at each event misses none, and the checks on PostgreSQL 15 to 19. Done on 2026-12-23.
15. **Logs and traces**, for 0.2.0. The messages of the server that are no errors, then the span of a request and the
    log of the connections. Gate: random scripts from 10,000 seeds in which each span and each entry agrees with what
    the network did, and the checks on PostgreSQL 15 to 19. Done on 2026-12-23.
16. **Tokens and passwords that change**, for 0.2.0. First `sim` with a server that takes a token, then the login, the
    pool and the client. Gate: the every-byte test, sapo's proofs, random scripts from 10,000 seeds in which the pool asks
    for a login and gets a wrong one, an old one or none, and logins with both forms of a token on real servers. OAuth
    needs PostgreSQL 18 or 19. Done on 2026-12-23.
17. **Replicas**, for 0.2.0. First `sim` with a server that is late and one that becomes the primary, then the connection,
    the pool and the client. Gate: random scripts from 10,000 seeds with a primary and two replicas, in which no read
    misses the change before its position. Also a primary with two replicas on PostgreSQL 15 to 19, with a failover while
    requests run. Done on 2026-12-23.
18. **Stored passwords, versions of a schema and polled queries**, for 0.3.0. Gate: a login with a stored password, two runs
    at once that apply each version once, and queries that are polled and stopped, each on a real server. Done on
    2026-12-23, on 15.20, 16.16, 17.12, 18.7 and 19.0.
19. **Logical replication**, for 0.3.0. First the model, and `sim` with a log and its slot. Then the messages, the
    connection, the pool and the client. Gate: the every-byte test, sapo's proofs of the messages, random scripts from 10,000
    seeds in which a program that stores each change misses none, and the checks on PostgreSQL 15 to 19. Done on 2026-12-24.
20. **Settings of a session**, for 0.4.0. Gate: `sim` refuses a setting and ends a session whose SQL fails, and real servers
    show each setting in the session. Done on 2026-12-24, on 15.20, 16.16, 17.12, 18.7 and 19.0.
21. **Connection poolers**, for 0.4.0. Gate: the checks of real servers run through PgBouncer, with its session and
    transaction modes, and a program learns what PgBouncer refuses. Done on 2026-12-24.
22. **Types that a database made**, for 0.4.0. First the values, then the names in the connection, the pool and the client.
    Gate: the every-byte test, sapo's proofs of each new reader and of the names, and each kind of type on PostgreSQL 15 to
    19, with `hstore` and pgvector. Done on 2026-12-24.
23. **Certificates of the client**, for 0.5.0. First `sim`, which asks for one and checks it, then the TLS session, the pool
    and the client. Gate: the every-byte test, the longest certificates, and a change while a handshake runs. Real servers
    ask for a certificate in place of a password and beside one, on PostgreSQL 15 to 19 and in PgBouncer. Done on 2026-12-24.
24. **Transactions inside a transaction**, for 0.5.0. First the model, and `sim` with savepoints that are recorded from a real
    server. Then the connection, the pool and the client. Gate: the every-byte test, sapo's proofs, random programs from
    10,000 seeds with a ledger that knows what each transaction keeps, and the checks on PostgreSQL 15 to 19. Done on
    2026-12-24.
25. **The reason in a failure**, for 0.5.0: `Failure.connect` (§8). Gate: a request, a transaction and a read from a replica
    that find no connection say why, and a real server that refuses a certificate gives its message. Done on 2026-12-25.

Steps 1 to 5 and 8 and 9 let another program start against a server without TLS on a development
machine, with `cleartext` and `trust`. Steps 6, 7 and 10 must pass before any other use.

## 15. Decisions, with the alternatives they beat

1. **Events, and no callbacks.** A callback runs the program's code inside the pool, which can then
   call the pool again. `cocuyo_rotor` gives results with `take` too.
2. **TLS from `stdx.crypto.tls`, and not from colibri's `tls`.** colibri's client does not give the
   server's certificate, which channel binding needs. A PostgreSQL client also has no use for HTTP. The
   program still links one stdx.
3. **Statements are types.** Text and a tuple at each call would find a wrong type only when the query
   runs. A cache of prepared SQL by its hash would need eviction, and the list needs none.
4. **Prepare before the first run.** Parse, describe and run in one round trip would be faster once
   for each connection. But a wrong column type would be found after an UPDATE had run.
5. **One final event with an outcome.** An error alone, such as `ConnectionLost`, leaves the caller to
   guess whether the commit happened.
6. **One request at a time on a connection.** Independent requests on one connection would raise
   throughput. But one slow query would delay the others, and a cancel could hit the wrong one. Batches
   and transactions give most of the gain without those faults.
7. **No retry inside the library.** The pool could safely repeat a request that never left it, but it
   keeps such a request in the queue instead. All else is the caller's choice.
8. **Backpressure from the socket.** Execute with a row limit costs a round trip for each part, and
   the server keeps the connection and the snapshot either way.
9. **Wait after a cancel, and keep the connection.** To close it each time is simpler. But a slow
   server would then meet many cancels and many new TLS handshakes at once.
10. **A probe with Sync.** `SELECT 1` runs a transaction and appears in the server's statistics. TCP
    keepalive is not in rotor, and it cannot see a server process that hangs.
11. **Verified TLS or a written `cleartext`.** libpq's `prefer` falls back to cleartext silently.
12. **Ask for protocol 3.2, and accept 3.0.** libpq still asks for 3.0 by default, for old middleware.
    3.2 has the longer cancel key, and the server lowers the version when it must.
13. **A plain rotor loop first.** Decision 69 adds the reactor. rotor's reactor has records and pollers for libraries that share a
    loop. `turn`, `complete` and `deadline` are the shape that rotor's guide gives for both. So a second
    driver can follow without a change to the core.
14. **A place for replication from the start.** The decoder knew its messages. It needed a new kind of event and a
    connection outside the queue, as LISTEN has, and it did not change §4's rules. Version 0.3.0 has it.
15. **`message_bytes` for each connection.** A shared set of large buffers would save memory. But one
    large row could then stop every other connection.
16. **sapo and TLA+, and no Lean at first.** Lean proves a definition that follows the code, and sapo
    proves the code. Induction in sapo already covers a stream of any length. Lean would add a proof for
    any number of connections. But each one runs one request at a time (decision 6), so a small TLA+
    model covers how they meet.
17. **PostgreSQL 15 to 19, and not 18 alone.** Version 18 ran on about 3% of the instances in §2. The
    other versions need no second code path, only a server each in the tests.
18. **One address at a time.** To try both families at once, as RFC 8305 does, finds a server sooner when one
    family leads nowhere. But the pool opens its connections before a request needs them, and it keeps them. So
    the time counts little, and one try for each connection is simpler.
19. **A client over the pool, and not the pool alone.** The first form of the API gave a program the pool and the
    driver. Each program then wrote the same code: two clocks, a random source, a resolver and the order of the
    calls. It also passed a time to each call. The core still takes the time and the random bytes, because the
    simulated server and a replay need that.
20. **One package, and `use_rotor`.** The first form took three packages, and the program joined them. A program
    that adds trompa alone cannot join them wrongly.

21. **The pool asks for the data of a COPY.** A call `put(handle, row)` at any time is the other way. But then each
    call must look up the handle, and most calls would come when the send buffer is full. An event says when the buffer
    has free space, as it says when there are rows, and the program writes into the memory that the socket sends. So
    a row is copied once.
22. **A load checks the types of its table each time.** One check for each connection would save the work of a
    second parse. But a table can change after it, and the binary format would then load wrong values without an
    error. The check adds no round trip.
23. **No typed read of a COPY to the client.** The rows of a `Statement` come in the same binary format, with their
    types checked, and with the same flow. A COPY to the client is for its text formats, such as a CSV file.
24. **The transaction of a COPY is an option.** `submit_in` has it as an argument. A name such as `submit_copy_in`
    would say the direction of the COPY and not the transaction.
25. **A connection of its own for the channels.** A LISTEN lasts as long as its session. On a connection of the
    queue, each notification would wait for the request that runs there, and the age of the connection would end the
    LISTEN. One connection receives all channels, so a program with many channels needs no more.
26. **`listening` after each reconnect, and no list of what was lost.** A session that is gone can not say what it
    missed. The other way is an error that ends the handle. But then each program writes the same loop that listens
    again, and one that forgets it goes deaf.
27. **A channel takes a slot of `requests`.** It has a handle, a token and a final event as a request has. A
    second table would need a second limit and a second set of rules.
28. **A notification before `listening` is dropped.** The server can send one between its answer to the LISTEN and the
    end of that command. The program reads its table at `listening`, so it sees that change.
29. **A queue for the log, and no callback.** A callback would run inside `turn` or `take`. It could call the pool again,
    or it could block, and each case needs a rule. A queue has none of this, and it fits how a program takes events.
    A queue can drop an entry, so an entry counts those that were dropped.
30. **The span is on the last event, behind a pointer.** Two events more, for the send and the first answer, would
    cost each program a branch for what few of them read. The span lies in the slot of the request, so an event does
    not grow by 88 bytes.
31. **No comment with the id of a trace in the SQL.** Some libraries add one, so that the server's log shows it. But
    each request would then have its own SQL, and no statement could stay prepared.
32. **An event asks for the token, and no callback.** A callback would have to give the token at once, so it would block
    the loop while a provider answers. With an event, the program answers when it has the token.
33. **A password in clear text, when the program writes that word.** The first version refused it always. But that is
    how a server asks that takes a token in the place of a password. The certificate of the server is checked before,
    so the password goes to that server alone. A program with `scram` still never sends its password.
34. **The program says how long a token is good.** Many tokens hold their end, but each kind has its own form, and some
    have none. A program that says nothing loses one login when the token ends, and the pool then asks.
35. **The program says which request a replica can answer.** The pool could look for the word SELECT. But a SELECT can call a
    function that writes, and only the program knows whether a read can be late.
36. **One pool with two kinds of connections.** A second pool for the replicas would have its own events and its own
    memory for requests. It also could not give a read to the primary.
37. **The primary answers when no replica does.** An error would make each program write the same second try. But it adds load
    to the primary when a replica dies, so a program can choose `wait`.
38. **The position in the round trip of the read.** To ask for it first costs a round trip for each read. To wait on the
    replica until it has the write holds a connection there, and PostgreSQL 15 to 18 have no command for it. The way
    here costs a wasted read when the replica is late.
39. **No measure of how late a replica is.** The pool could ask each replica on a timer, and pass over a late one. That
    would be more work and more settings, and the check at the read would still be needed.
40. **Fewest connections, and no measure of speed.** To prefer the fastest replica would send all reads there until it is
    slow. An even count is easy to predict, and each pool keeps it without knowing of the others.
41. **An event has the address of an error.** `ServerError` has 144 bytes, and almost no event has one. When an event held
    the error itself, each query copied that space several times, for 6% of its instructions.
42. **Marks on the connections, and no search.** The first pool asked each connection on each turn whether it had work.
    That can forget none, but with eight connections it took more than a quarter of the instructions of a query. A mark can
    be forgotten, so a second pool without marks checks the first one in the tests (§9).
43. **One receive for many short answers, and a copy.** A receive for each answer puts the bytes in their last place, and
    needs no memory. But the kernel then starts and ends a wait for each one. For long answers that is the cheaper way, so
    each connection has the way that fits its last answers. A switch of the program's would have to be known and set.
44. **A Unix socket as the directory, and not the path of its file.** PostgreSQL makes the name of the file from its port,
    and a request to cancel goes to the same place. The other libraries and `PGHOST` take the directory too.
45. **No error for `Config.tls` with a Unix socket.** One configuration can hold a socket and a server behind a network. An
    error would need a TLS setting for each endpoint. PostgreSQL's own libpq passes over `sslmode` there too.
46. **A send with a call, and not as an operation of the loop.** The end of an operation wakes the loop, and the end of a
    send tells the pool nothing that it waits for. With io_uring, several sends went into the kernel with one call. But the
    wake cost more than those calls: without it, a query of one row took 2% to 8% less CPU time on four Arm machines.
47. **A polled query has the calls that a waiting function needs, and imports no library for them.** Each such library
    polls and stops what it waits for. trompa could have a form for one of them, but then it would name it. The program
    can also write the calls itself, and each program would then write the same 200 lines.
48. **The program's rules see a failure at its event.** The result could hold the failure for the program to read later. But
    the texts of the server are valid until the next `take` alone, and each query would need 4 KB to keep them.
49. **The primary key as the lock of the versions.** Many tools take an advisory lock. Its number must be one that no other
    program of the database takes, and nobody can check that. The insert of the version waits in the same way.
50. **A schema version is a number, and no name or hash.** A hash would find a version that changed after a database ran it.
    But it also changes with a comment, and a program could then not start.
51. **The program confirms a commit, and `take` does not.** The other way confirms each change that `take` gave. When a
    program then dies before it stores a change, the server has already dropped the log of it.
52. **A quiet slot moves with the log of the server.** The other way is a heartbeat table that the program writes to. It
    needs a right to write, a job that runs, and a place in the publication. The server already says how far it has read.
53. **trompa makes no slot, no publication, and drops neither.** A slot keeps log for as long as it exists. A library that
    makes one at each start leaves slots behind, and a full disk stops the server.
54. **A slot without a limit is refused by default.** `accept_unlimited_log` allows it. A warning in a log is too late
    for a program that nobody watches.
55. **The program names its tables as types.** A change could give the names and the texts of its columns. Then a column with
    another type gives a wrong value in the program and no error. The types are checked once for each session and table.
56. **A key struct of its own.** The other way marks the key in the struct of the row. But the server sends the key alone for
    a delete, so the other fields of that row would have no value.
57. **A short way for plain requests, beside the general one.** One way for all requests is less code to read. But each query
    then ran through the code for errors, cancels, COPY, logins and replicas, and each step asked whether one of them was
    there. A processor also waits for code that it has not run for some time. The proof makes the second way safe.
58. **The names of types go out with each statement, and not once for each session.** Other libraries read the catalog when a
    session starts, and keep the ids. Then a type that a migration makes later is unknown until the program connects again.
    The query with the names takes no round trip of its own, because the preparation waits for the server anyway.
59. **A query that casts NULL, and no read of `pg_type`.** The catalog gives the ids too. But a read of it is a query that
    runs, with rows to keep between two steps. The description of `SELECT NULL::name` gives the same facts and runs nothing.
    The server also finds the name along the `search_path`, as it does in each statement.
60. **The attributes are checked, and not only the name.** The value of a composite type says the types of its attributes,
    but not their names. Two attributes of one type could then change places, and no error would say so.
61. **`Binary` for a type that trompa does not know.** An error for each such column is stricter. But a program that only
    stores or passes on the shape of a map needs its bytes alone, and it must not wait for a release of trompa.
62. **The texts of the certificate, and no path.** libpq takes the paths of two files. But the core opens no file, and a program
    can get its key from a service that has no files. The program also knows when the certificate has changed.
63. **A call that changes the certificate.** The other way is a new pool with the new certificate. But a certificate can live
    for one hour, and a new pool loses its sessions, its statements and the requests that wait.
64. **A transaction inside a transaction, and no calls for savepoints.** A program can send `SAVEPOINT` itself. But it then
    writes the way back after each error, and it can forget one. It also gets the names and the order of the savepoints to
    keep. A second `Transaction` has the calls that the program knows, and no text of SQL.
65. **`begin_in` beside `begin`, and one type for both.** A type of its own for the inner transaction would need each call that
    takes a transaction a second time. A function that takes a transaction then works at each depth.
66. **An error while an inner transaction is open, and no statement in the outer one.** The other way sends the statement
    behind the savepoint of the inner one. A rollback of the inner one would then undo a statement of the outer one, and no
    event would say so.
67. **The end of an inner transaction has an event.** It could end silently, because nothing is committed yet. But the
    program must know whether the inner part is kept before it can say so to its caller.
68. **A request waits also when the server refuses the login, and its failure has the reason.** It could fail at the first
    refusal. But a program that comes back from a new password, a restart or a full server would then lose the requests that
    can still run. The pool also does not know which refusal is for good. A cause of its own in place of `deadline` would
    say less: the request did pass its deadline. A copy of the reason in each request, made at the deadline, needs 4 KB for
    each. So the pool has one copy, which it makes when the program takes the event.

69. **A client or a driver can join a rotor reactor of the program, with the option `reactor`.** The owner ruled on
    2026-12-26 that the libraries share one loop in the same way, as colibri's decision 205 has it, and that the option
    has the names of colibri's decision 207, which say how the client gets its events. What it beat:
    - The name `.shared`, and a type `SharedClient`. It sounds like threads that share a client.
    - A struct `AttachedPlace` in the field `place`. The loop, the group and the task are options as the others are.
    - Each program gives each event to its owner. That is the plain loop, which stays. But each program then writes the same
      code, and one library's work can hold up the others.
    - A driver of its own for the reactor. It would be the plain one again, but for where an event comes from.
    - The event at once in the record's call. It needs no queue. But TLS would then decrypt outside each group, and rotor
      could not share the time.
    - The whole work in a poller, in each tick. It needs no task. But TLS would then decrypt in each tick outside a group.
    - A callback for each event. A task is what rotor has for work that is ready, and decision 1 holds.

## 16. The owner's rulings

All are from 2026-12-22.

1. **The name.** `trompa`, the elephant's trunk. The elephant is PostgreSQL's animal. The names it beat
   are `danta`, the tapir, and `chiguiro`, the capybara.
2. **TLS from stdx directly** (§15 decision 2). The other way was to add the server's certificate to
   colibri's TLS client first, and to depend on colibri.
3. **A script call for migrations.** `submit_script` sends several statements through the simple query
   protocol, with no parameters and no rows. Without it, a program must split its migration files.
   Step 8 adds it.
4. **Passwords outside ASCII.** They need NFKC, which stdx does not have. The first version refuses them
   with a clear error.
5. **`committed` with a warning** (§7). When a cancel ends the wait for a standby, the commit is local
   alone. The outcome is `committed` with `Done.warning`, because PostgreSQL reports success. The other
   way was `unknown`, which is stricter, but says less than is known.
6. **Versions.** The latest three versions of PostgreSQL and the three most used ones, which are 15 to
   19 together (§2).
7. **TigerStyle and proofs.** The code follows TigerStyle (§3). sapo proves the parser and each step of
   the state machine, and a TLA+ model covers the order of events (§13).
