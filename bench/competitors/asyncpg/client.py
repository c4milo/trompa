"""asyncpg's side of the comparison with other libraries. The header of ../trompa/client.zig says what each program
does. This one has a task for each connection, on uvloop. asyncpg has no way to send several queries in one round trip
and read their rows, so it has no batch."""

import asyncio
import collections
import datetime
import json
import os
import resource
import socket
import ssl
import sys
import time

import asyncpg
import uvloop

ONE = "SELECT id, email, name, is_active, created_at FROM bench_users WHERE id = $1"
MANY = "SELECT id, email, name, is_active, created_at FROM bench_users WHERE id >= $1 ORDER BY id LIMIT 100"

MANY_ROWS = 100
COPY_ROWS = 1000
COPY_COLUMNS = ["id", "email", "name", "is_active", "created_at"]
KEYS = 10_000
KEY_STEP = 7919
TEXT_BYTES = 33
# 2026-01-01 at midnight, in Unix seconds.
FIRST_SECOND = 1_767_225_600
MESSAGE_BYTES = 8


def make_users():
    """The rows that the loads take, made before the work starts. The place of a row is its key."""
    first = datetime.datetime.fromtimestamp(FIRST_SECOND, datetime.timezone.utc)
    return [(key, f"user{key:06}@example.com", f"Name {key:06}", key % 2 == 0, first + datetime.timedelta(seconds=key)) for key in range(KEYS + COPY_ROWS + 1)]


class Work:
    """What each request does, and how many ended."""

    def __init__(self, name):
        self.sql, self.rows = {"one": (ONE, 1), "many": (MANY, MANY_ROWS), "copy": (None, COPY_ROWS)}[name]
        self.users = make_users() if name == "copy" else None
        self.completed = 0
        self.asked = 0

    async def open(self):
        """What a request runs on: a statement, or a connection for the loads."""
        connection = await connect()
        return await connection.prepare(self.sql) if self.sql else connection

    async def load(self, connection, key):
        """Loads the rows from the key on, in the binary format."""
        status = await connection.copy_records_to_table("bench_copied", records=self.users[key : key + COPY_ROWS], columns=COPY_COLUMNS)
        if status != f"COPY {COPY_ROWS}":
            raise SystemExit("wrong rows")
        self.completed += 1

    async def run(self, statement, key):
        if self.users:
            await self.load(statement, key)
            return
        rows = await statement.fetch(key)
        total = 0
        for number, email, name, is_active, created_at in rows:
            total += number + len(email) + len(name) + is_active + int(created_at.timestamp()) - FIRST_SECOND
        if len(rows) != self.rows or total != expected_sum(key, self.rows):
            raise SystemExit("wrong rows")
        self.completed += 1

    def next_key(self):
        self.asked += 1
        return self.asked * KEY_STEP % KEYS + 1


def expected_sum(key, rows):
    if rows == 1:
        return 2 * key + TEXT_BYTES + (key + 1) % 2
    # Half of an even count of numbers in a row is even.
    return rows * (2 * key + rows - 1) + rows * TEXT_BYTES + rows // 2


async def connect():
    environment = os.environ
    context = None
    if environment["PGSSLMODE"] != "disable":
        context = ssl.create_default_context(cafile=environment["PGSSLROOTCERT"])
    # The context checks that the certificate names this host.
    return await asyncpg.connect(host=environment["PGHOST"], ssl=context or False)


def mark(work):
    usage = resource.getrusage(resource.RUSAGE_SELF)
    return work.completed, time.monotonic_ns(), usage.ru_utime + usage.ru_stime


async def run_closed(work, statements, seconds):
    """Runs for a second first, and then it measures."""

    async def keep_busy(statement):
        while True:
            await work.run(statement, work.next_key())

    tasks = [asyncio.create_task(keep_busy(statement)) for statement in statements]
    await asyncio.sleep(1)
    start = mark(work)
    await asyncio.sleep(seconds)
    end = mark(work)
    print(json.dumps({"statements": end[0] - start[0], "wall_ns": end[1] - start[1], "cpu_us": round((end[2] - start[2]) * 1e6)}))
    for task in tasks:
        task.cancel()


class Load(asyncio.Protocol):
    """The end of the load generator's socket. The connection that was busy last takes the next request, because its server
    process is still in the caches. When none is idle, the requests wait in order."""

    def __init__(self, work, statements):
        self.work = work
        self.idle = list(statements)
        self.waiting = collections.deque()
        self.tasks = set()
        self.ended = asyncio.get_running_loop().create_future()

    def connection_made(self, transport):
        self.transport = transport
        transport.write(bytes(MESSAGE_BYTES))

    def connection_lost(self, _error):
        self.ended.set_result(None)

    def data_received(self, data):
        for start in range(0, len(data), MESSAGE_BYTES):
            self.waiting.append(data[start : start + MESSAGE_BYTES])
        while self.idle and self.waiting:
            task = asyncio.create_task(self.answer(self.idle.pop()))
            self.tasks.add(task)
            task.add_done_callback(self.tasks.discard)

    async def answer(self, statement):
        while self.waiting:
            request = self.waiting.popleft()
            await self.work.run(statement, int.from_bytes(request[4:], "little"))
            self.transport.write(request)
        self.idle.append(statement)


async def main():
    _, mode, name, connections, last = sys.argv
    work = Work(name)
    statements = [await work.open() for _ in range(int(connections))]
    if mode == "closed":
        await run_closed(work, statements, int(last))
        return
    load = Load(work, statements)
    await asyncio.get_running_loop().create_unix_connection(lambda: load, sock=socket.socket(fileno=int(last)))
    await load.ended


uvloop.run(main())
