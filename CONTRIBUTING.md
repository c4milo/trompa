# Contributing

Bug reports, questions and pull requests are welcome. This page is the short version of the rules.
[CLAUDE.md](CLAUDE.md) holds all of them, for people and for coding agents.

## Before you write code

- **A small fix** needs no issue. Open the pull request.
- **A new feature, a change of the public API, a new limit or a new dependency** needs an issue first. Then nobody
  writes code that the design rules out. [Section 15 of the
  design](docs/design.md#15-decisions-with-the-alternatives-they-beat) lists what was decided and why.
- **A security bug** goes through the private route of [SECURITY.md](SECURITY.md), and never through an issue or a
  pull request.

## Set up

You need Zig 0.16.0 and git. The first build fetches the other tools. After you clone, run this once, so that git
checks your commit messages, the format and the lint before each push:

```bash
zig build hooks
```

## Check a change

`zig build test` runs the lint, each test, the examples and the format check. Each change passes it before a commit.
Some changes need one more command:

| You changed | Also run | It needs |
| --- | --- | --- |
| One module, and you want a fast answer | `zig build test-<module>`, such as `zig build test-pool` | |
| `wire` | `zig build fuzz -- <count>` | |
| `connection` or `pool` | `zig build fuzz-connection -- 1000000` or `zig build fuzz-pool -- 10000` | |
| `connection`, `pool`, `tls` or `value` | `zig build server-check`, then `python3 tools/check_servers.py <bin directory>` | PostgreSQL, and a user that is not root |
| A module that `spec/sapo/` covers | `zig build verify` | |
| A model of `spec/tla/` | `zig build tla` | Java |
| Code on the path of a query | `zig build instructions` | Linux and valgrind 3.22 |

CI runs all of these on each pull request, with shorter fuzz runs.

## What a change needs

- **A test that fails without it.** Break your check on purpose, and see a test fail. Add the row to
  [docs/mutations.md](docs/mutations.md).
- **A source.** A rule of the protocol cites PostgreSQL's documentation or the RFC, with its section.
- **No allocation, no I/O and no clock in `src/`.** The caller passes memory, time and random bytes. The lint checks
  this.
- **A name for each limit.** Each loop, queue and buffer has a bound in its module's `limits.zig`.
- **Your own code.** Copy none from another PostgreSQL client.

## Commits

- The subject is `type(scope): description`, in 72 columns or fewer, such as `fix(pool): keep the last row`.
- The type is `feat`, `fix`, `docs`, `test`, `refactor`, `perf`, `build`, `ci` or `chore`. The scope is a module.
- The body says why, in 100 words or fewer.
- A message names no AI tool, and it has no `Co-Authored-By` line.
- `zig build lint-commits` checks this.

## Where things are

| Path | Holds |
| --- | --- |
| [src/](src) | The library, with one directory for each module |
| [io/](io) | The client on rotor, and its tests on real sockets |
| [examples/](examples) | Whole programs. The code in the README comes from them |
| [bench/](bench) | The benchmarks, the counts of their instructions, and the comparison with other libraries |
| [spec/](spec) | The sapo proofs and the TLA+ models |
| [tools/](tools) | The linters, the recorders, and the checks against real servers |
| [docs/](docs) | The design, the table of mutations, and the protocol's documentation |
