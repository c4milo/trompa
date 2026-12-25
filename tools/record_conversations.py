#!/usr/bin/env python3
"""Records conversations with a real PostgreSQL server.

    python3 tools/record_conversations.py <directory of initdb and pg_ctl> <directory to write in>

It writes recorded_requests.zig, recorded_savepoints.zig, recorded_copies.zig, recorded_listens.zig and
recorded_waits.zig, whose place is src/sim/.

Each conversation holds the messages of a client as trompa sends them, and the answers of the server. A
test gives the client's half to the simulated server and compares the answers. recording_server.py says
what this script needs.
"""

import os
import struct
import sys
import time

from recording_server import Connection, first, message, ready, server, server_version, string, zig_string

TABLES = """
DROP TABLE IF EXISTS item, later, refusing;
CREATE TABLE item (id int8 PRIMARY KEY, name text);
INSERT INTO item VALUES (1, 'one'), (2, NULL);
CREATE TABLE later (id int8 CONSTRAINT later_once UNIQUE DEFERRABLE INITIALLY DEFERRED);
INSERT INTO later VALUES (1);
CREATE TABLE refusing (id int8);
CREATE OR REPLACE FUNCTION refuse() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'refused'; END $$;
CREATE TRIGGER refuses BEFORE INSERT ON refusing EXECUTE FUNCTION refuse();
"""


def parse(sql, name=""):
    return message("P", string(name) + string(sql) + b"\0\0")


def describe(name=""):
    return message("D", b"S" + string(name))


def close(name=""):
    return message("C", b"S" + string(name))


def bind(name="", *values):
    """A Bind of int8 values, each parameter and each result in binary."""
    body = string("") + string(name) + struct.pack(">HHH", 1, 1, len(values))
    return message("B", body + b"".join(struct.pack(">iq", 8, value) for value in values) + struct.pack(">HH", 1, 1))


EXECUTE = message("E", string("") + struct.pack(">i", 0))
SYNC = message("S", b"")
FLUSH = message("H", b"")
DONE = message("c", b"")


def query(sql):
    return message("Q", string(sql))


def copy_data(data):
    return message("d", data)


def copy_fail(reason):
    return message("f", string(reason))


def once(sql):
    """A statement with no name and no parameters, up to its Execute."""
    return parse(sql) + bind() + EXECUTE


INSERT_TWICE = "INSERT INTO item VALUES (1, 'again')"
INSERT = "INSERT INTO item VALUES (3, 'three')"
INSERT_LATER = "INSERT INTO later VALUES (1)"
ITEMS = "SELECT id, name FROM item WHERE id >= $1 ORDER BY id"
SLEEP = "SELECT pg_sleep(60)"

# The name, then the client's half. A break in the list is a place where trompa waits for the server.
CONVERSATIONS = {
    "a statement is described at its first use": [
        parse(ITEMS, "s1") + describe("s1") + SYNC, bind("s1", 1) + EXECUTE + SYNC, bind("s1", 1) + EXECUTE + SYNC],
    "a statement that does not parse": [parse("SELECT nothing", "s1") + describe("s1") + SYNC, once(INSERT) + SYNC],
    "an error drops each message up to the Sync": [once(INSERT_TWICE) + once(INSERT) + SYNC, once(INSERT) + SYNC],
    "a deferred check fails at the Sync": [once(INSERT_LATER) + SYNC, once(INSERT) + SYNC],
    "a transaction commits": [once("BEGIN") + once(INSERT) + SYNC, once("COMMIT") + SYNC],
    "a transaction rolls back": [once("BEGIN") + once(INSERT) + SYNC, once("ROLLBACK") + SYNC],
    "a transaction in one write": [once("BEGIN") + SYNC + once(INSERT) + SYNC + once("COMMIT") + SYNC],
    "a transaction that failed refuses a statement, and its COMMIT rolls back": [
        once("BEGIN") + SYNC, once(INSERT_TWICE) + SYNC, once(INSERT) + SYNC, once("COMMIT") + SYNC],
    "a transaction that failed describes no columns": [
        parse(ITEMS, "s1") + parse(INSERT, "s2") + SYNC, once("BEGIN") + once(INSERT_TWICE) + SYNC,
        describe("s1") + SYNC, describe("s2") + SYNC, bind("s2") + SYNC, once("ROLLBACK") + SYNC],
    "a deferred check fails at the COMMIT": [once("BEGIN") + once(INSERT_LATER) + SYNC, once("COMMIT") + SYNC],
    "an error in a transaction, and the COMMIT behind it": [once("BEGIN") + once(INSERT_TWICE) + once("COMMIT") + SYNC, once("COMMIT") + SYNC],
    "a name is taken, closed and unknown": [
        parse(INSERT, "s1") + SYNC, parse(INSERT, "s1") + SYNC, close("s1") + SYNC, close("s1") + SYNC,
        bind("s1") + SYNC, describe("s1") + SYNC],
    "a statement with no name is replaced, and is gone after an error": [
        parse(INSERT) + parse(ITEMS) + SYNC, bind("", 1) + EXECUTE + SYNC, parse("SELECT nothing") + SYNC, bind("", 1) + SYNC],
    "a bind with the wrong count of parameters": [parse(ITEMS, "s1") + bind("s1") + EXECUTE + SYNC],
    "an error after two rows": [once("SELECT 1 / (3 - g) AS part FROM generate_series(1, 5) g") + SYNC],
    "a warning comes before the result": [once("DO $$ BEGIN RAISE WARNING 'careful' USING DETAIL = 'a detail'; END $$") + SYNC],
    "an empty statement": [once("") + SYNC, query("")],
    "a second BEGIN, and a COMMIT and a ROLLBACK outside a transaction": [
        once("BEGIN") + SYNC, once("BEGIN") + SYNC, once("COMMIT") + SYNC, once("COMMIT") + SYNC, once("ROLLBACK") + SYNC],
    "a COMMIT behind a statement in one request": [once(INSERT) + once("COMMIT") + SYNC, once(INSERT_TWICE) + SYNC],
    "a query with one command and with several": [query(INSERT + ";"), query(INSERT_LATER.replace("1", "2") + ";" + INSERT_LATER.replace("1", "3"))],
    "a query that fails in the middle": [query(INSERT + ";" + INSERT_TWICE + ";" + INSERT_LATER), query(INSERT)],
    "a query whose deferred check fails": [query(INSERT_LATER), query(INSERT + ";" + INSERT_LATER)],
    "a query with a transaction in it": [query("BEGIN;" + INSERT + ";COMMIT"), query("BEGIN;" + INSERT_TWICE + ";COMMIT"), query("ROLLBACK")],
    "a query with rows": [query("SELECT 1::int8 AS one")],
    "a COPY from the client is refused, and drops the Sync that came before": [once("COPY item FROM STDIN") + SYNC, copy_fail("no") + SYNC, once(INSERT) + SYNC],
    "a COPY from the client, and a statement that it cannot take": [once("COPY item FROM STDIN") + once(INSERT) + SYNC],
    "a COPY from the client is refused in a query": [query("COPY item FROM STDIN"), copy_fail("no"), query(INSERT + ";COPY item FROM STDIN;" + INSERT_LATER), copy_fail("no")],
    "a COPY to the client": [once("COPY item TO STDOUT") + SYNC, query("COPY item TO STDOUT;" + INSERT)],
    "the server ends the session": [once("SELECT pg_terminate_backend(pg_backend_pid())") + SYNC],
}
# A transaction inside another one, as trompa runs it.
OPEN = once("SAVEPOINT trompa_1")
CLOSE = once("RELEASE SAVEPOINT trompa_1")
GO_BACK = query("ROLLBACK TO SAVEPOINT trompa_1;RELEASE SAVEPOINT trompa_1")
COMMIT = query("COMMIT")
SAVEPOINTS = {
    "what ran behind a savepoint commits": [once("BEGIN") + OPEN + once(INSERT) + CLOSE + SYNC, COMMIT],
    "what ran behind a savepoint is gone after the way back": [once("BEGIN") + OPEN + once(INSERT) + SYNC, GO_BACK, COMMIT],
    "a statement fails behind a savepoint, and what ran before it commits": [
        once("BEGIN") + once(INSERT) + SYNC, OPEN + once(INSERT_TWICE) + once(INSERT_LATER) + CLOSE + SYNC, GO_BACK, COMMIT],
    "a transaction goes on after the way back": [once("BEGIN") + OPEN + once(INSERT_TWICE) + SYNC, GO_BACK, once(INSERT) + SYNC, COMMIT],
    "a savepoint inside another one": [
        once("BEGIN") + OPEN + once(INSERT) + SYNC, once("SAVEPOINT trompa_2") + once(INSERT_TWICE) + SYNC,
        query("ROLLBACK TO SAVEPOINT trompa_2;RELEASE SAVEPOINT trompa_2"), CLOSE + SYNC, COMMIT],
    "the way back ends the savepoints inside": [
        once("BEGIN") + OPEN + once("SAVEPOINT trompa_2") + once(INSERT) + SYNC, query("ROLLBACK TO SAVEPOINT trompa_1"),
        once("RELEASE SAVEPOINT trompa_2") + SYNC, GO_BACK, COMMIT],
    "the newest savepoint of a name counts": [
        once("BEGIN") + OPEN + once(INSERT) + OPEN + once(INSERT_TWICE) + SYNC, GO_BACK, CLOSE + SYNC, COMMIT],
    "a savepoint stays after the way back": [
        once("BEGIN") + OPEN + once(INSERT_TWICE) + SYNC, query("ROLLBACK TO SAVEPOINT trompa_1"), once(INSERT_TWICE) + SYNC, GO_BACK, COMMIT],
    "a deferred check that the way back takes away": [once("BEGIN") + once(INSERT) + OPEN + once(INSERT_LATER) + SYNC, GO_BACK, COMMIT],
    "a transaction that failed takes no savepoint, and releases none": [
        once("BEGIN") + OPEN + once(INSERT_TWICE) + SYNC, OPEN + SYNC, CLOSE + SYNC, once("ROLLBACK") + SYNC],
    "a savepoint that is not there": [once("BEGIN") + CLOSE + SYNC, GO_BACK, COMMIT],
    "a savepoint outside a transaction": [OPEN + SYNC, CLOSE + SYNC, GO_BACK, once(INSERT) + SYNC],
    "a savepoint is gone when it is released": [once("BEGIN") + OPEN + CLOSE + SYNC, GO_BACK, COMMIT],
    "a savepoint is gone with its transaction": [once("BEGIN") + OPEN + SYNC, COMMIT, once("BEGIN") + CLOSE + SYNC, query("ROLLBACK")],
}
# Each part has the tag of the last message that it brings, because a Flush brings no ReadyForQuery.
COPY = "COPY item FROM STDIN"
LOAD = 'COPY item ("id", "name") FROM STDIN (FORMAT binary)'
HEADER_OF_BINARY = b"PGCOPY\n\xff\r\n\0" + bytes(8)
ROW_OF_BINARY = struct.pack(">hiqi", 2, 8, 3, 5) + b"three"
COPIES = {
    "a COPY takes the data of the client": [
        (once(COPY) + FLUSH, "G"), (copy_data(b"3\tth"), ""), (copy_data(b"ree\n4\tfour\n") + DONE + SYNC, "Z"), (once(INSERT_LATER) + SYNC, "Z")],
    "a COPY takes no data": [(once(COPY) + FLUSH, "G"), (DONE + SYNC, "Z")],
    "a COPY in the binary format, after a check of its types": [
        (parse('SELECT "id", "name" FROM item') + describe() + once(LOAD) + FLUSH, "G"),
        (copy_data(HEADER_OF_BINARY) + copy_data(ROW_OF_BINARY), ""), (copy_data(b"\xff\xff") + DONE + SYNC, "Z")],
    "a COPY in a transaction": [
        (once("BEGIN") + once(COPY) + FLUSH, "G"), (copy_data(b"3\tthree\n") + DONE + SYNC, "Z"), (query("COMMIT"), "Z")],
    "a COPY whose client refuses to send the data": [(once(COPY) + FLUSH, "G"), (copy_fail("no") + SYNC, "Z"), (once(INSERT) + SYNC, "Z")],
    "a COPY whose client gives up in the middle": [
        (once(COPY) + FLUSH, "G"), (copy_data(b"3\tthree\n"), ""), (copy_fail("no") + SYNC, "Z")],
    "a COPY that fails before it takes data": [(once("COPY nothing FROM STDIN") + FLUSH, "E"), (SYNC, "Z"), (once(INSERT) + SYNC, "Z")],
    "a COPY that fails at its first row": [
        (once(COPY) + FLUSH, "G"), (copy_data(b"one\tagain\n"), "E"), (copy_data(b"3\tthree\n") + SYNC, "Z"), (once(INSERT) + SYNC, "Z")],
    "a COPY that fails at the end of its data": [
        (once(COPY) + FLUSH, "G"), (copy_data(b"1\tagain\n") + DONE + SYNC, "Z"), (once(INSERT) + SYNC, "Z")],
    "a COPY whose trigger fails before the server reads the data": [
        (once("COPY refusing FROM STDIN") + FLUSH, "E"), (copy_data(b"3\n"), ""), (SYNC, "Z"), (once(INSERT) + SYNC, "Z")],
    "a COPY whose trigger fails, and a Sync that came too early": [
        (once("COPY refusing FROM STDIN") + SYNC, "Z"), (copy_data(b"3\n") + DONE + SYNC, "Z"), (once(INSERT) + SYNC, "Z")],
    "a COPY to the client, and a Sync behind it": [(once("COPY item TO STDOUT") + FLUSH, "C"), (SYNC, "Z")],
}
# The cancel comes behind the first part. The server acts on it at the next data.
CANCELED_COPIES = {
    "a COPY that is canceled while it waits for data": [(once(COPY) + FLUSH, "G"), (copy_data(b"3\tthree\n"), "E"), (SYNC, "Z")],
    "a COPY that is canceled behind its last row": [(once(COPY) + FLUSH + copy_data(b"3\tthree\n"), "G"), (DONE + SYNC, "Z")],
    "a COPY that is canceled, and has no row": [(once(COPY) + FLUSH, "G"), (DONE + SYNC, "Z")],
}
NOTIFY = "NOTIFY changes, 'item 1'"
LISTENS = {
    "a session hears its own notification, behind the result": [(query('LISTEN "changes"'), "Z"), (query(NOTIFY), "Z"), (once(NOTIFY) + SYNC, "Z")],
    "a notification comes when its transaction commits": [
        (query('LISTEN "changes"'), "Z"), (once("BEGIN") + once(NOTIFY) + SYNC, "Z"), (once(INSERT) + SYNC, "Z"), (query("COMMIT"), "Z")],
    "a transaction that rolls back notifies nobody": [
        (query('LISTEN "changes"'), "Z"), (once("BEGIN") + once(NOTIFY) + SYNC, "Z"), (query("ROLLBACK"), "Z"), (query(INSERT), "Z")],
    "the same text comes once for one transaction": [(query('LISTEN "changes"'), "Z"), (query(NOTIFY + ";" + NOTIFY), "Z")],
    "a LISTEN in the transaction of the NOTIFY hears it": [(query('LISTEN "changes";' + NOTIFY), "Z")],
    "a LISTEN that rolls back hears nothing": [(query('BEGIN;LISTEN "changes";ROLLBACK'), "Z"), (query(NOTIFY), "Z")],
    "a session hears nothing after its UNLISTEN": [
        (query('LISTEN "changes"'), "Z"), (query('UNLISTEN "changes"'), "Z"), (query(NOTIFY), "Z"), (query('UNLISTEN "changes"'), "Z")],
    "the name of a channel in quotes keeps its capital letters": [(query('LISTEN "Changes"'), "Z"), (query(NOTIFY), "Z")],
}
# Another session notifies behind the first part.
NOTIFIED = {
    "a session that waits hears the notification of another": [(query('LISTEN "changes"'), "Z"), (b"", "A"), (query(INSERT), "Z")],
    "a transaction hears the notification of another session at its end": [
        (query('LISTEN "changes"') + query("BEGIN"), "ZZ"), (once(INSERT) + SYNC, "Z"), (query("COMMIT"), "Z")],
}
TIMEOUTS = {"a statement takes longer than its timeout": [once(SLEEP) + SYNC, once(INSERT) + SYNC]}
CANCELS = {
    "a statement is canceled": [once(SLEEP) + SYNC],
    "a statement of a transaction is canceled": [once("BEGIN") + once(SLEEP) + SYNC],
}
STANDBY_CANCELS = {
    "the wait for a standby is canceled at the Sync": [once(INSERT) + SYNC],
    "the wait for a standby is canceled at the COMMIT": [once("BEGIN") + once(INSERT) + once("COMMIT") + SYNC],
    "the wait for a standby is canceled in a query": [query(INSERT)],
}


def answers(connection, count, stops_at_copy):
    """The server's messages, up to `count` of ReadyForQuery, a COPY that the client refuses, or the end."""
    received = b""
    while count > 0:
        try:
            found = connection.receive()
        except EOFError:
            break
        received += found
        count = 0 if stops_at_copy and found[:1] == b"G" else count - (found[:1] == b"Z")
    return received


def answers_until(connection, tag):
    """The server's messages up to one with this tag, or up to one for each of several. No tag is for a part that has
    no answer."""
    received = b""
    left = tag.encode()
    while left:
        found = connection.receive()
        received += found
        if found[:1] == left[:1]:
            left = left[1:]
    return received


def ends(part):
    """The count of ReadyForQuery that a part of a conversation brings. The answer to a CopyFail has one."""
    if part[:1] == b"f":
        return 1
    count, index = 0, 0
    while index < len(part):
        count += part[index : index + 1] in (b"S", b"Q")
        index += 1 + struct.unpack(">i", part[index + 1 : index + 5])[0]
    return count


def cancel(port, connection, key):
    # The statement or the commit must run first, and no message says so.
    time.sleep(0.3)
    canceler = Connection(port)
    canceler.socket.sendall(struct.pack(">ii", 8 + len(key), 80877102) + key)
    canceler.socket.recv(1)


def converse(port, parts, is_canceled=False, **settings):
    setup = ready(port, options="-c synchronous_commit=local")
    setup.query(TABLES)
    connection = Connection(port)
    connection.start(196608, user="postgres", database="postgres", **settings)
    key = next(m for m in connection.until("Z") if m[:1] == b"K")[5:]
    received = b""
    for part, following in zip(parts, parts[1:] + [b""]):
        connection.socket.sendall(part)
        if is_canceled:
            cancel(port, connection, key)
        received += answers(connection, ends(part), following[:1] == b"f")
    # The server ends the session before the count, so that the count sees a rollback.
    connection.socket.close()
    wait_for_end(setup, key)
    return received, has_row(setup)


def has_row(setup):
    return first(setup.query("SELECT count(*) FROM item WHERE id = 3"), "D").endswith(b"1")


def converse_by_tags(port, parts, wait):
    setup = ready(port)
    setup.query(TABLES)
    connection = Connection(port)
    connection.start(196608, user="postgres", database="postgres")
    key = next(m for m in connection.until("Z") if m[:1] == b"K")[5:]
    received = b""
    for index, (part, tag) in enumerate(parts):
        connection.socket.sendall(part)
        received += answers_until(connection, tag)
        if index > 0 or wait == "none":
            continue
        if wait == "copy_canceled":
            cancel(port, connection, key)
        else:
            setup.query("NOTIFY changes, 'item 1'")
        time.sleep(0.3)
    connection.socket.close()
    wait_for_end(setup, key)
    return without_processes(received), has_row(setup)


def without_processes(received):
    """The messages with the process 1 in each NotificationResponse. A real one is new in each run."""
    changed, index = b"", 0
    while index < len(received):
        end = index + 1 + struct.unpack(">i", received[index + 1 : index + 5])[0]
        body = received[index + 5 : end]
        changed += received[index : index + 5] + (struct.pack(">i", 1) + body[4:] if received[index : index + 1] == b"A" else body)
        index = end
    return changed


def wait_for_end(setup, key):
    process_id = struct.unpack(">i", key[:4])[0]
    for _ in range(100):
        if first(setup.query(f"SELECT count(*) FROM pg_stat_activity WHERE pid = {process_id}"), "D").endswith(b"0"):
            return
        time.sleep(0.05)
    raise RuntimeError("the session did not end")


HEADER = """//! Conversations with PostgreSQL {version}, recorded by `tools/record_conversations.py`. Do not edit this
//! file: run the script again.
const Conversation = @import("conversation.zig").Conversation;

pub const conversations = [_]Conversation{{
"""


def zig_conversation(name, wait, parts, received, has_row):
    lines = ["    .{", f'        .name = "{name}",']
    if wait != "none":
        lines.append(f"        .wait = .{wait},")
    client = "".join(f"            {zig_string(part)},\n".replace("\n    ", "\n                ") for part in parts)
    lines += ["        .client = &.{", client.rstrip("\n"), "        },"]
    lines.append("        .server = " + zig_string(received).replace("\n    ", "\n            ") + ",")
    lines += [f"        .has_row = {str(has_row).lower()},", "    },"]
    return "\n".join(lines)


def write(path, version, found):
    with open(path, "w") as file:
        print(HEADER.format(version=version), end="", file=file)
        print("\n".join(found) + "\n};", file=file)


def main():
    programs, directory = sys.argv[1:]
    with server(programs) as port:
        setup = ready(port)

        def record(conversations, wait, **settings):
            is_canceled = wait.endswith("canceled")
            return [zig_conversation(name, wait, parts, *converse(port, parts, is_canceled, **settings)) for name, parts in conversations.items()]

        def record_by_tags(conversations, wait):
            return [zig_conversation(name, wait, [part for part, _ in parts], *converse_by_tags(port, parts, wait)) for name, parts in conversations.items()]

        requests = record(CONVERSATIONS, "none")
        savepoints = record(SAVEPOINTS, "none")
        copies = record_by_tags(COPIES, "none") + record_by_tags(CANCELED_COPIES, "copy_canceled")
        listens = record_by_tags(LISTENS, "none") + record_by_tags(NOTIFIED, "notified")
        waits = record(TIMEOUTS, "timeout", statement_timeout="100") + record(CANCELS, "canceled")
        # No standby has this name, so each commit waits until a cancel.
        setup.query("ALTER SYSTEM SET synchronous_standby_names = 'none'")
        setup.query("SELECT pg_reload_conf()")
        time.sleep(0.3)
        waits += record(STANDBY_CANCELS, "standby_canceled")
        write(os.path.join(directory, "recorded_requests.zig"), server_version(setup), requests)
        write(os.path.join(directory, "recorded_savepoints.zig"), server_version(setup), savepoints)
        write(os.path.join(directory, "recorded_copies.zig"), server_version(setup), copies)
        write(os.path.join(directory, "recorded_listens.zig"), server_version(setup), listens)
        write(os.path.join(directory, "recorded_waits.zig"), server_version(setup), waits)


main()
