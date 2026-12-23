# trompa

trompa is a PostgreSQL client library for Zig 0.16. It is for a program that runs an event loop: a
query never blocks the loop, and its result arrives as an event.

**Status: under construction.** The design is complete, and the code follows its build plan. The
codec, the types, one connection with TLS and SCRAM, and the pool are done. The layer that opens the sockets
comes next. There is no client to use yet, and no release.

What the design holds:

- The core owns no socket, clock, thread or allocator. The caller passes the memory, the time and the
  entropy, and moves the bytes. A thin layer on [rotor](https://github.com/c4milo/rotor) does this for
  a program with a rotor loop.
- PostgreSQL 15 to 19, with protocol 3.0 and 3.2.
- TLS 1.3 with checks of the certificate and the host name, on by default. SCRAM-SHA-256, with and
  without channel binding.
- Prepared statements with binary parameters and results, transactions, batches, cancel and deadlines.
- A pool of a fixed size, with health checks and reconnects.
- After a lost connection, the program learns whether its commit is unknown. trompa never sends a
  request again by itself.

[docs/design.md](docs/design.md) is the design: the API with three example programs, the state machine,
the limits, the build plan and the alternatives that lost.

## Build

trompa needs Zig 0.16.0.

- `zig build test` runs the lint, each test and the format check.
- `zig build verify` proves properties of the code for every input, up to a bound, with
  [sapo](https://github.com/c4milo/sapo).

[CLAUDE.md](CLAUDE.md) holds the rules of the code.

## Licence

Apache 2.0. See [LICENSE](LICENSE).
