# trompa rules

trompa is a PostgreSQL client library in Zig 0.16. Its name is the Spanish word for an elephant's
trunk, and the elephant is PostgreSQL's animal. Home: github.com/c4milo/trompa.

trompa is a general library. It names no consumer, and it takes no decision that makes sense for one
consumer alone.

## Read before you change behaviour

- `REVIEW.md`, before you review a pull request or ask for a review: who reviews what, and what stops
  a merge.
- `docs/design.md`: the module graph, the public API, the state machine, what each outcome claims, the
  limits and the build plan. Commits and comments cite its sections by number, as "§6". §15 records each
  decision with the alternatives that it beat. If you are about to do something that §15 rejected, say
  so and stop.
- `docs/mutations.md`: each check, the change that breaks it, and the test or the proof that fails.
- `docs/specs/`: the protocol's documentation, unmodified. Read it, and no summary of it.

## Non-negotiables

1. **The core owns no I/O.** No socket, file, thread or timer. The pool asks for each operation with a
   value, and the caller moves the bytes. `io/` holds the client on rotor, the one place that opens a
   socket, reads a clock or reads a file. `tools/lint/io.zig` checks `src/`.
2. **No allocation.** The caller gives trompa its memory. No file in `src/` or `io/` names an
   allocator, tests included. `tools/lint/heap.zig` checks it.
3. **The caller passes the time and the entropy.** The same bytes, times and entropy give the same
   output. `tools/lint/determinism.zig` checks it.
4. **Every loop, queue and buffer has a bound, and every number has a name.** A limit is in its
   module's `limits.zig` with the reason for its value. A size of the protocol or a default is in its
   module's `constants.zig`. Each constant has a type. `tools/lint/unbounded_loop.zig`,
   `tools/lint/magic_numbers.zig` and `tools/lint/typed_constants.zig` check it.
5. **Assertions stay on in production**, about two in each function. They cover what must hold and what
   must not. An assertion is for an error of trompa's own code. What a server or a caller sends is
   checked and gives an error.
6. **The server is untrusted.** Check each length against the end of the message before you read. A
   count in a message is never a reason to read. A bad message is an error, and never a crash.
7. **An outcome is a claim.** trompa says `committed` or `not_committed` only on the evidence of §7. When
   there is none, it says `unknown`. It never sends a request again by itself. The one exception
   is a read for which a replica said that it is too late (§9).
8. **Cite the source of each rule of the protocol** in the code: the section of PostgreSQL's
   documentation, or the RFC with its section. When the source is PostgreSQL's code, name the file and
   the function.
9. **Prove each test with a mutation.** When you add a check, break it, and see a test or a proof fail.
   Keep the table in `docs/mutations.md`. When nothing fails, a test is missing: write it.
10. **Copy no code from another PostgreSQL client.**

## Tests and proofs

- A test takes samples, and it is in the file that it tests.
- A proof covers each input up to a bound. sapo's proofs are in `spec/sapo/`, one file for each module.
- A TLA+ model covers the order of events between processes. The models are in `spec/tla/`.
- A reader that a proof covers is a function with one loop at most, and the proof gives that loop an
  invariant (§13).
- The simulator comes before the code that it tests (§14).

## Conventions

- A function has a cognitive complexity of 15 or less, and so has a `test` block. Split it, and never
  raise the threshold.
- A hand-written file has 500 lines or fewer, its tests included. Split it, and name each piece after
  the first: `pool.zig`, then `pool_submit.zig`. Four or more files with one prefix move into a
  directory of that name.
- A name spells its words out and says what the thing is. `_bytes` and `_len` count bytes. `_max`,
  `_min`, `_limit` and `_least` name a limit. A word of the protocol keeps the documentation's spelling.
- Use the standard term. Before you name a thing, look up its term in PostgreSQL, an RFC or the operating system:
  `idle_timeout_ns`, and not `silence_ns`. Make up a word only when no term exists. The lint rule `standard-terms`
  refuses the words that it knows, and a review asks about each new name.
- Prose is ASD-STE100 Simplified Technical English: short sentences with one idea each, active voice,
  simple tenses, one word for one meaning, and no metaphors. A descriptive sentence has 25 words or
  fewer.
- Each Markdown file renders on GitHub as written. `tools/lint/markdown.zig` checks it.

### Commits

- Conventional Commits: `type(scope)!: description`. The type is one of `feat`, `fix`, `docs`, `test`,
  `refactor`, `perf`, `build`, `ci` and `chore`. A scope is a module of §3 or `io`, `bench` or
  `examples`.
- The description is imperative, starts with a lowercase letter and ends without a period. The subject
  has 72 columns or fewer.
- One blank line comes before the body. A body line has 100 columns or fewer, and the body has 3
  paragraphs and 100 words or fewer. The body says why.
- A commit message names no AI tool, and neither does a pull request, a comment or an issue. No
  `Co-Authored-By` trailer. The rule overrides a tool that asks for one.
- `zig build hooks`, once after a clone, makes git check the messages, the format and the lint before each
  push. `zig build lint-commits` checks the messages, and `zig build pre-push` checks the rest.
- Stage each file by its path.

## Layout

- `build.zig` holds the options and the steps, and `build/` holds the rest.
- `src/<module>/` is one module of §3. `build/modules.zig` declares it with its imports, so the build
  enforces the direction of each import. A file imports another module by its name and never by a path.
- `io/trompa_rotor.zig` is the root of what runs on rotor: `io/client.zig` is what a program uses, and `io/driver.zig`
  runs a pool's operations. `io/driver_reactor.zig` is what both need on a reactor that other libraries use too.
  `io/loopback/` is the simulated server on real sockets, and `io/driver_test/` is the tests of both. Only the tests
  import those two.
- A field that is for trompa alone is in the field `internal` of its struct, so a program sees only what it can use.
- `examples/` holds whole programs. Each one uses the library as any program does. `examples/consumer/` is a project
  of its own that follows the README's steps to install trompa.
- Each `zig` block of `README.md` is an excerpt of a file of `examples/`, and `tools/readme_examples.zig` checks it.
  To change the block, change the program first.
- `bench/` holds the cases of the benchmark, and the counts of their instructions in `bench/*.zon`.
- `bench/competitors/` compares trompa with other libraries, against a real server. `docs/performance.md` says how.
  Those programs are never linked with trompa, and no code of the library comes from another client.
- `tools/` holds the linters, the recorders, and the checks of the examples and of real servers. The library
  never links them. `spec/` holds the proofs.
- Each module has its own `limits.zig` and `constants.zig` when it has limits or constants.

## Ask before

- You change a named limit or the public API of §4.
- You add a dependency. The owner ruled in these: stdx, rotor and cocuyo for the library and its client,
  and pepegrillo and sapo as tools that are never linked.
- You weaken an assertion, a check or a proof.
- You add something that §1 leaves out.

## Commands

- `zig build test`: the lint, each module's tests, the tools' tests, the hook check and the format
  check. Each change passes it before a commit. `zig build test-<module>` runs one module's tests.
  CI runs it on Linux alone, so run it on a Mac before each release.
- `zig build lint`: the complexity score and the rules of `tools/lint/`, over the tree and over a canary
  tree that breaks each rule once.
- `zig build test-io`: the tests of the client and the driver on real sockets, once for each backend of rotor, and the
  example programs against a simulated server. A test skips when the machine cannot run its backend or has no IPv6.
- `zig build examples`: the example programs, into `zig-out/bin`. They read `PGHOST` and the other variables of
  PostgreSQL's own programs, so they also run against a real server.
- `zig build server-check`, then `python3 tools/check_servers.py <PostgreSQL's bin directory>...`: the checks
  against real servers, one directory for each version. Run it as a user that is not root, after a change to
  `connection`, `pool`, `tls` or `value`. CI runs it with PostgreSQL 15 to 19.
- `zig build verify`: sapo's proofs. Run it after a change to a module that `spec/sapo/` covers.
  `zig build verify -- <text>` proves the proofs whose names hold the text.
- `zig build tla`: the TLA+ models of `spec/tla/`, checked by TLC. It needs Java. Run it after a change to a
  model, and change the model first when you change a rule of §6 to §8. `zig build tla -- <configuration>...`
  runs those alone.
- `zig build bench [-- <text>]`: the time of each case of `bench/`, or of those whose names hold the text.
- `zig build instructions`: each case, held to its count of instructions. It needs Linux and valgrind 3.22, which
  counted the files. `zig build instructions-rewrite` writes them anew, and the commit then says why they moved.
- `python3 bench/competitors/compare.py --build <PostgreSQL's bin directory> <file>`: the comparison, on Linux with
  four cores. `python3 bench/competitors/chart.py <directory> <file>...` draws it. The workflow `bench` runs both,
  on three machines.
- `zig build fuzz -- [<count> [<first seed>]]`: gives the decoder of `wire` broken messages. Run it for
  an hour after a change to `wire`. `zig build test` runs the first 20,000 seeds.
- `zig build fuzz-connection -- [<count> [<first seed>]]`: joins a connection with the simulated server,
  cuts both streams at random, and checks each outcome against the server's own changes. Run a million
  seeds after a change to `connection`. `zig build test` runs the first 2,000.
- `zig build fuzz-pool -- [<count> [<first seed>]]`: runs random programs on a pool, over a simulated network
  whose servers crash and go silent, and checks each outcome against the servers' own changes. Run 10,000
  seeds after a change to `pool`. `zig build test` runs the first 1,000.
- `python3 tools/record_messages.py <PostgreSQL's bin directory> > src/wire/fixtures.zig`: records one of
  each message from a real server. Run it as a user that is not root.
- `python3 tools/record_conversations.py <PostgreSQL's bin directory> <directory>`: records the
  conversations that `sim` must answer as a real server does. The files go in `src/sim/`.
- `python3 tools/record_changes.py <PostgreSQL's bin directory> > src/wire/recorded_changes.zig`: records the changes
  that a server decodes from its log.
- `python3 tools/record_logins.py <PostgreSQL's bin directory> > src/scram/recorded_logins.zig`: records
  logins with SCRAM, which trompa must repeat byte for byte. Run `zig fmt` after each recorder.
- `python3 tools/make_certificates.py src/sim/certificates`: makes the good and the bad certificates of the
  TLS tests, with new keys. It needs the Python package `cryptography`.
- `-Drelease` builds ReleaseSafe. The build offers no other release mode, because assertions stay on.
