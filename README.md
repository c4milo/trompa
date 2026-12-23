# trompa

trompa is a PostgreSQL client library for Zig 0.16. It is for a program that runs an event loop: a
query never blocks the loop, and its result arrives as an event.

**Status: 0.1.0, the first release.** It passes its checks against real servers of PostgreSQL 15 to 19. The API
can change before 1.0.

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

[docs/design.md](docs/design.md) is the design: the API, the state machine, the limits, the build plan and
the alternatives that lost.

## Use

[examples/](examples) holds three whole programs. Start with [one_query.zig](examples/one_query.zig), and
with [common.zig](examples/common.zig), which makes the loop, the clocks and the configuration:

- [one_query.zig](examples/one_query.zig) runs one query and prints its rows.
- [answer_later.zig](examples/answer_later.zig) has many callers on one loop, as an HTTP server has.
- [compare_and_swap.zig](examples/compare_and_swap.zig) runs a transaction that happens once, also when a
  connection is lost.

Add trompa to `build.zig.zon`:

```bash
zig fetch --save git+https://github.com/c4milo/trompa#v0.1.0
```

A program gives trompa's driver the rotor of its own build, so that it links one rotor:

```zig
const options = .{ .target = target, .release = release };
const rotor = b.dependency("rotor", options).module("rotor");
const trompa = b.dependency("trompa", options);
const driver = trompa.module("trompa_rotor");
driver.addImport("rotor", rotor);
const stdx = b.dependency("stdx", .{ .target = target, .release = release, .crypto = true }).module("stdx");
```

The program then imports `rotor`, `stdx`, `trompa.module("trompa")` and `driver`. For one stdx, its
`build.zig.zon` names the same commit of stdx as [trompa's](build.zig.zon), and its build passes the options
above. [cocuyo](https://github.com/c4milo/cocuyo) finds the address of a server that is given by its name. A
program whose servers are addresses does not need it.

## Build

trompa needs Zig 0.16.0.

- `zig build test` runs the lint, each test, the examples and the format check.
- `zig build examples` builds the example programs into `zig-out/bin`.
- `zig build server-check`, then `python3 tools/check_servers.py <directory of initdb>...`, checks trompa
  against real servers.
- `zig build bench` times a query, a row and a connection, and `zig build instructions` holds each to its count
  of instructions.
- `zig build verify` proves properties of the code for every input, up to a bound, with
  [sapo](https://github.com/c4milo/sapo).
- `zig build tla` checks a TLA+ model of commits, cancels and lost connections.

[CLAUDE.md](CLAUDE.md) holds the rules of the code.

## Licence

Apache 2.0. See [LICENSE](LICENSE).
