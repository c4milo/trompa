# How trompa compares with other PostgreSQL libraries

`bench/competitors/` runs trompa and seven other libraries against one real server, and measures the same work with
each of them. This page says what is measured and how, so that you can judge the numbers or measure them again. The
[README](../README.md#performance) shows the charts, and
[the tables](https://github.com/c4milo/trompa/blob/charts/results.md) have each number.

Each number is of one machine, one version of each library, and the work below. Your program does other work, so
measure it too.

## The libraries

| Library | Language | How the program uses it |
| --- | --- | --- |
| trompa | Zig | `trompa_rotor.Client` on one rotor loop |
| [libpq](https://www.postgresql.org/docs/current/libpq.html) | C | Its calls that do not block, on `epoll` |
| [tokio-postgres](https://github.com/sfackler/rust-postgres) | Rust | One task for each connection, on tokio's runtime of one thread |
| [pg.zig](https://github.com/karlseguin/pg.zig) | Zig | One thread for each connection, because its calls block |
| [pgx](https://github.com/jackc/pgx) | Go | One goroutine for each connection |
| [Postgres.js](https://github.com/porsager/postgres) | JavaScript | Its own pool, on Node |
| [node-postgres](https://github.com/brianc/node-postgres) | JavaScript | One `pg.Client` for each connection, on Node. COPY is in its package `pg-copy-streams` |
| [asyncpg](https://github.com/MagicStack/asyncpg) | Python | One task for each connection, on uvloop |

`bench/competitors/libraries.py` builds each program. The file of each library's package manager pins its version, and
the results name it.

## The work

Each program has 16 connections, and prepares its statement once on each. It reads each value of each row into a value
of its language. A load goes the other way: from values of the language to the table. The table has 10,200 rows of five columns: an `int4`, two texts, a `bool` and a `timestamptz`.

| Name | One statement |
| --- | --- |
| `one` | Reads one row by its key |
| `batch` | The same, but 16 of them go to the server in one round trip. pg.zig and asyncpg have no call for that |
| `many` | Reads 100 rows by a range of keys |
| `copy` | Loads 1,000 rows with COPY, into a table with the same columns and no index. pg.zig has no COPY |
| `one_tls` | The same as `one`, over TLS 1.3 with the check of the certificate |

## How it is measured

- **One core for each side.** The program has core 0 alone. The server has the other cores of the same machine, so no
  network is between them. The server listens on one address, `127.0.0.1`. Some libraries would take the IPv6 address of
  `localhost`, which has a shorter way through the kernel on GitHub's machines.
- **In turns.** A round runs each library once, in a new random order. So a slow minute of the machine meets all of them,
  and so does the small effect of what ran before. The charts show the median of the rounds, and a thin line from the
  lowest one to the highest one.
- **On three machines.** GitHub's arm64 machines do not all have the same processor, and one can be half as fast as
  another. So each run of a library is compared with trompa on the same machine. The charts show all of these ratios.
- **CPU time and throughput.** Each connection sends its next statement when it has the answer of the last one. The CPU
  time is that of the program's process, in user space and in the kernel, from the first statement to the last one.
- **Latency.** A load generator on a core of its own asks the program for statements at a fixed rate, as the callers of
  a server do. The time of a statement runs from the instant at which it was due. So a program that falls behind pays
  for the wait. The rate goes up until one library has a 99th percentile of 10 ms or more. The chart shows the last
  rate that every library held.
- **A histogram of each library.** The chart of the latency shows all answers of all runs, in 20 bins for each power of ten.
  The height of a bin is on a scale of logarithms: a fifth of the height less is ten times fewer answers. On a plain scale,
  nearly all answers are in two or three bins, and the slow ones are too few to see.
- **The same choice of a connection.** PostgreSQL has a process for each connection. A process that worked a moment ago
  answers faster, because its data is still in the caches of the processor. So each program gives a request to a
  connection that was busy a short time ago, and not to each one in turns. trompa and Postgres.js have pools that choose
  like this themselves. In the other programs, the program chooses.

## What the numbers do not say

- **The server is on the same machine.** With a network between them, the time of each answer is longer, and the CPU
  time of the library is the smaller part of it.
- **`fsync` is off** at the server, and only `copy` writes. Its table is `UNLOGGED`, so the server writes no log for it.
  With a log, each load takes the server longer.
- **A library that used less than its core** waited for the server. Its throughput is then a lower bound, and the chart
  marks it with ≥ and a pale color. Two such numbers do not say which library is faster.
- **A percentile needs enough answers.** The tables leave out the 99.9th percentile when a run has fewer than ten answers
  beyond it.
- **Programs differ in more than the library.** Node, Go and Python also run their own runtimes and collect garbage.
  That is a part of what their users pay, so it counts.
- **A batch is not the same in each library.** In trompa, libpq, pgx and Postgres.js, the 16 statements are one
  transaction. tokio-postgres and node-postgres make a transaction of each one, which costs them more messages.
- **A load is not the same in each library.** Each program has its rows ready before the work starts. trompa,
  tokio-postgres, pgx and asyncpg turn them into PostgreSQL's binary format. libpq has no call for that, so its program
  has code of its own that writes the format. Postgres.js and node-postgres take text, which their programs make.
- **trompa checks more in a load.** Each load asks the server for the types of the columns, and checks that each text is
  UTF-8. pgx and asyncpg ask once and keep the answer. libpq checks neither.

## Measure it again

You need Linux with four cores, PostgreSQL 18 with libpq's headers, Zig 0.16, Go, Rust, Node and Python. pg.zig also
needs Zig 0.17, which the variable `PG_ZIG_ZIG` names. Run it as a user that is not root, on a machine that does
nothing else:

```bash
PG_ZIG_ZIG=/path/to/zig-0.17/zig python3 bench/competitors/compare.py --build /usr/lib/postgresql/18/bin results.json
python3 bench/competitors/chart.py charts results.json
```

It takes about 45 minutes. `--quick` takes about 5, and shows only that everything works. `--only` and `--panel` choose
a library and a kind of work, and `--no-latency` leaves out the latency. `--only trompa-epoll` runs trompa on epoll, to
show what io_uring is worth. `--before last` also runs the last release of trompa, and `--before v0.3.0` runs that one.

The table that it prints says how much of the CPU time is in user space. The rest is the kernel's work, such as the
network. The library changes the first part, and the count of its calls into the kernel changes the second one.

`chart.py` takes the results of more than one machine. When they have an older release of trompa too, the charts show
what changed since then.

## The charts of each release

The workflow [bench.yml](../.github/workflows/bench.yml) measures each release tag on three of GitHub's arm64 machines.
Then `bench/competitors/publish.py` draws the charts, and puts them in three places:

- The branch `charts`, which has one commit. The README shows the charts from there.
- The files of the release: the results of each machine, the tables and the charts.
- The notes of the release. They show the charts of that release also after the next one is out.

The release before runs too, in turns with trompa and the other libraries. It is built from its own source. So both
versions meet the same machine and the same slow minutes. The numbers of two runs do not compare, because two of GitHub's
machines can differ by 15%, also when they have the same processor.

A change since the release before is shown like this:

- A dashed line is at the value of the release before.
- An arrow says that the number moved by 5% or more, and by how much. It is there only when each machine shows it. Two
  equal versions still differ by a few percent, because the code of each build lies at other addresses.
- The first table of `results.md` has the change of each number on each machine, also when it is small.
- When trompa's program does a work in another way than before, the chart shows no change of that work. `METHOD` in
  `compare.py` has a number for each work, and whoever changes what the program does raises it.

Up to version 0.4.0, the charts compared the runs of two releases, on different machines. A change in the notes of those
releases can be one of the machines alone.

By hand, `only` measures a part, with the arguments of `compare.py`:

```bash
gh workflow run bench.yml -f only="--only trompa --before last --panel one --no-latency"
```

`readme` shows the charts of `main` in the README, and `run` draws the results of an earlier run again:

```bash
gh workflow run bench.yml -f run=<number of the run> -f readme=true
```

## trompa alone

These numbers are of trompa alone, with no network and no server. They are the fastest of three runs in ReleaseSafe
on a cloud x86-64 machine:

| Work | Time | Instructions |
| --- | --- | --- |
| A statement with one row of four columns | 0.29 µs | 5,445 |
| A statement with 100 rows | 1.1 µs | 22,606 |
| A transaction of two statements | 1.2 µs | 21,471 |
| A load of 500 rows of five columns | 6.7 µs | 153,939 |

`zig build bench` measures them on your machine. CI fails when a count of instructions moves by 2%.
[Section 12 of the design](design.md#12-named-limits-and-memory) has the whole table.

## One query

The kernel and the server need most of the time of one query, so the libraries are close to each other there. Two things
make a difference:

- **The amount of code.** At a low rate, the processor runs other programs between two queries. The code of the library is
  then no longer in its fastest cache, and each 64 bytes of code take time to come back.
- **The way to wait.** A program on an event loop waits for all its connections at once. A thread that waits for one
  connection alone gets its answer with fewer steps.

This is what each program of the comparison runs for one query with one row, its event loop included. The queries came one
at a time. Valgrind counted them on x86-64:

| Program | Instructions | Code |
| --- | --- | --- |
| trompa | 7,698 | 35 KiB |
| trompa 0.2.0 | 12,725 | 45 KiB |
| libpq | 7,848 | 18 KiB |
| pg.zig | 2,117 | 9 KiB |

trompa's code covers what the program of pg.zig leaves to a thread for each connection: the loop, the deadlines, the
cancels and the claim about each outcome. To keep it short, a plain query has a way of its own
([the design](design.md#the-short-way-of-a-plain-request) says how), and a turn of the pool runs no code for work that
is not there.

So pg.zig answers one query a little sooner when a program has little to do. When it has much to do, its threads cost more
CPU time than one loop does. The charts show both.
