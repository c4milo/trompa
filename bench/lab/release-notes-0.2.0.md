COPY, LISTEN and NOTIFY, reads from replicas, Unix sockets, logins with a token, and what your log and your tracer need. A query also takes half of the instructions that it took in 0.1.0.

## New

- **Many rows into a table.** `submit_load` sends the rows of a Zig struct with COPY, in PostgreSQL's binary format. trompa compares the types of the columns before the first row goes out. The table gets every row or none of them. A `copy_writable` event says that the connection's send buffer has free space, and its `CopyWriter` puts rows there.
- **A COPY of your own.** `submit_copy` moves text or CSV, from your program to a table or from the server to your program. The data of the server comes in `copy_data` events.
- **Notifications.** With `.listener = true`, a pool has one connection more. `listen` takes a channel, and each NOTIFY arrives as an event. The connection comes back after a loss, and a `listening` event says so. `trompa.Notify` sends a NOTIFY, alone or in a transaction.
- **Reads from replicas.** With `.replica_connections`, a pool also has connections to your read-only replicas. A request with `.server = .replica` goes to one of them. trompa asks each server of the configuration what it is, so it finds the primary and the replicas again after a failover. While no replica works, the primary answers, unless you set `without_replica` to `.wait`.
- **Reads that see your own write.** `.wants_position = true` gives the position of a write in the server's log, and `.after = position` makes a read see it. A replica that is behind does not answer, and the primary does.
- **Logs and traces.** The last event of each request has a `span`, with its SQL, its server and its times. `take_log` says what happened to the connections. trompa calls none of your functions, and neither one holds a password or a parameter.
- **Logins with a token.** With `.auth = .{ .token = .{ .form = .oauth } }`, trompa logs in to PostgreSQL 18 and later with a token of your identity provider. `.password_in_clear_text` is for a server that takes the token in the place of a password. trompa asks for the token with a `credential_wanted` event, and your other requests wait. It asks again when the token's time is over or the server refuses it.
- **Passwords that change.** `.auth = .{ .scram = .{ .password = null } }` makes trompa ask for the password in the same way.
- **Five examples.** [load_items.zig](https://github.com/c4milo/trompa/blob/v0.2.0/examples/load_items.zig) fills a table and writes it as CSV. [job_queue.zig](https://github.com/c4milo/trompa/blob/v0.2.0/examples/job_queue.zig) is a queue of jobs whose workers wake up when a job comes. [logs_and_traces.zig](https://github.com/c4milo/trompa/blob/v0.2.0/examples/logs_and_traces.zig) prints a log and a trace. [token_login.zig](https://github.com/c4milo/trompa/blob/v0.2.0/examples/token_login.zig) logs in with a token. [read_from_replica.zig](https://github.com/c4milo/trompa/blob/v0.2.0/examples/read_from_replica.zig) writes on the primary and reads from a replica that has the write.
- **Unix sockets.** `.{ .host = .{ .socket_directory = "/var/run/postgresql" } }` reaches a server on the same machine, and so does the URL `postgres://app@/shop?host=/var/run/postgresql`. PostgreSQL has no TLS there, so trompa uses none. Name a directory that no other user can write to, because nothing else proves which program listens there. `ConnectionUrl.needs_anchors` says whether your program must load certificates.
- **Half of the work.** The instructions of trompa alone, for each request:

  | Request | 0.1.0 | 0.2.0 |
  | --- | --- | --- |
  | A query of one row | 16,740 | 7,409 |
  | A query of 100 rows | 78,734 | 24,676 |
  | A transaction | 48,349 | 22,413 |
  | A batch of 3 | 22,730 | 10,842 |

- **Fewer calls to the kernel.** A connection with short answers leaves one receive in the kernel. A send goes to the socket at once, and through the event loop only when the socket is full. The shared buffers take 128 KiB for each client.
- **How the latency spreads.** The benchmark now draws a histogram of the latency for each library, and each release says how its numbers changed.

## Fixed

- **The first build of a new project.** In 0.1.0, it ended with `panic: unable to find module 'rotor'` when Zig had not fetched rotor yet. With 0.1.0, `zig build --fetch=all` helps. 0.2.0 needs no such step.

## What you must change

`Event.kind` has five new fields: `copy_writable`, `copy_data`, `listening`, `notification` and `credential_wanted`. A `switch` over it needs them, or an `else`:

```zig
else => unreachable, // The other events are those of a COPY, of a channel and of a login that asks.
```

They come only to a request that is a COPY or a channel, and to a configuration with a token or without its password.

Two more enums have a new value, for a `switch` that names each one: `ConnectCause.not_replica`, and the error `PositionNeedsPrimary` of the calls that submit. `init` has two new errors, `ReplicaNeedsPrimary` and `MissingReplicaConnections`. `Endpoint.host` has the new field `socket_directory`.

A program with a rotor of its own needs rotor's commit `8079d23` or a newer one. A program that runs the pool on another event loop has one more operation, `connect_unix`.

`Failure.server` and `Done.warning` now hold the address of a `ServerError`, because a copy of it made each query 6% slower. Most programs compile as they are. An `if` that takes the address itself loses its `*`:

```zig
if (failure.server) |server| std.debug.print("{s}\n", .{server.message}); // It was |*server|.
```

What it holds is valid until the next `take`, as before.

`Done` and `Failure` have a new field, `span`, and `Done` has `position`. They change nothing for a program that reads the others.

The password of `Auth.scram` is now a `?[]const u8`. `set_password` has one error more, `LoginTakesNoPassword`, for a configuration that shows no password.

## How fast it is

The CPU time of one request, on one core against PostgreSQL 18.7, on three Arm machines. Each number compares trompa with the fastest other library of seven:

| Request | trompa needs |
| --- | --- |
| A batch of 16 queries | 20% to 26% less than libpq |
| A query of one row over TLS | 17% to 23% less than libpq or pg.zig |
| A COPY of 1,000 rows | from 5% less than libpq to 2% more |
| A query of one row | from 1% less than libpq to 9% more than pg.zig |
| A query of 100 rows | 4% to 14% more than pg.zig, and 22% to 31% less than libpq |

pg.zig, which has a thread for each connection, also answers one query sooner on two of the machines: in 53 to 61 µs, and trompa in 61 to 72 µs. The charts and tables of this release follow at the end of this page when its own run is done.

## How it is checked

- Each case of COPY, LISTEN, NOTIFY and a login with a password that changes runs against PostgreSQL 15.20, 16.16, 17.12, 18.7 and 19.0, and so does a login through a Unix socket. OAuth runs against 18.7 and 19.0, with a token of 8 KiB.
- A primary with two replicas runs on each of these versions. The replicas stop applying changes, die and come back, and one takes the place of the primary while requests run. No read misses the write that it must see.
- Two new TLA+ models. One is of the data of a COPY. The other is of a program that reads its table at each event of a channel: it misses no change, also when its connection is lost.
- Random programs with COPY, channels, tokens that end and replicas that are late, over a network that breaks: 10,000 seeds.

## What it leaves out

Logical replication and an ORM. A password with characters outside ASCII and a certificate of X.509 version 1 are still refused.

## Install

```bash
zig fetch --save git+https://github.com/c4milo/trompa#v0.2.0
```
