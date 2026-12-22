#!/usr/bin/env python3
"""Records one of each message that a real PostgreSQL server sends, and writes src/wire/fixtures.zig.

    python3 tools/record_messages.py <directory of initdb and pg_ctl> > src/wire/fixtures.zig

It makes a server of its own in a new temporary directory, runs one short conversation for each group
of messages, and stops the server. PostgreSQL refuses to run as root, so run it as another user. It
needs openssl, for the certificate of the one conversation over TLS. The process id, the keys and the
nonces differ in each run.
"""

import base64
import hashlib
import hmac
import os
import socket
import ssl
import struct
import subprocess
import sys
import tempfile

PASSWORD = "trompa"
PROTOCOL_3_0 = 196608
PROTOCOL_3_2 = 196610
SSL_REQUEST = 80877103


def message(tag, body):
    return tag.encode() + struct.pack(">i", len(body) + 4) + body


def string(text):
    return text.encode() + b"\0"


class Connection:
    """One connection. `receive` gives the next message whole, with its tag and its length."""

    def __init__(self, port, tls=False):
        self.socket = socket.create_connection(("127.0.0.1", port), timeout=10)
        if tls:
            self.socket.sendall(struct.pack(">ii", 8, SSL_REQUEST))
            assert self.exactly(1) == b"S"
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
            context.check_hostname = False
            context.verify_mode = ssl.CERT_NONE
            self.socket = context.wrap_socket(self.socket)

    def exactly(self, count):
        data = b""
        while len(data) < count:
            part = self.socket.recv(count - len(data))
            if not part:
                raise EOFError
            data += part
        return data

    def receive(self):
        head = self.exactly(5)
        return head + self.exactly(struct.unpack(">i", head[1:])[0] - 4)

    def until(self, tag):
        messages = []
        while True:
            messages.append(self.receive())
            if messages[-1][:1] == tag.encode():
                return messages

    def start(self, version, **parameters):
        body = struct.pack(">i", version)
        for name, value in parameters.items():
            body += string(name.replace("pq_", "_pq_.", 1)) + string(value)
        body += b"\0"
        self.socket.sendall(struct.pack(">i", len(body) + 4) + body)

    def query(self, sql, end="Z"):
        self.socket.sendall(message("Q", string(sql)))
        return self.until(end)

    def scram(self, sasl):
        """Logs in with SCRAM-SHA-256 (RFC 7677), and gives the server's messages up to the last."""
        assert b"SCRAM-SHA-256\0" in sasl
        nonce = base64.b64encode(os.urandom(18)).decode()
        first = "n=,r=" + nonce
        opening = ("n,," + first).encode()
        self.socket.sendall(message("p", string("SCRAM-SHA-256") + struct.pack(">i", len(opening)) + opening))
        challenge = self.receive()
        fields = dict(part.split("=", 1) for part in challenge[9:].decode().split(","))
        salted = hashlib.pbkdf2_hmac("sha256", PASSWORD.encode(), base64.b64decode(fields["s"]), int(fields["i"]))
        key = hmac.digest(salted, b"Client Key", "sha256")
        last = "c=biws,r=" + fields["r"]
        signed = ",".join([first, challenge[9:].decode(), last]).encode()
        signature = hmac.digest(hashlib.sha256(key).digest(), signed, "sha256")
        proof = base64.b64encode(bytes(a ^ b for a, b in zip(key, signature))).decode()
        self.socket.sendall(message("p", (last + ",p=" + proof).encode()))
        return [challenge] + self.until("Z")


def ready(port, user="postgres", **parameters):
    connection = Connection(port)
    connection.start(PROTOCOL_3_0, user=user, database="postgres", **parameters)
    connection.until("Z")
    return connection


def first(messages, tag):
    return next(m for m in messages if m[:1] == tag.encode())


def record_start(port, found):
    connection = Connection(port)
    connection.start(PROTOCOL_3_2, user="scram", database="postgres", pq_trompa_probe="1")
    found["negotiate_protocol_version"] = connection.receive()
    sasl = connection.receive()
    found["authentication_sasl"] = sasl
    messages = connection.scram(sasl)
    found["authentication_sasl_continue"], found["authentication_sasl_final"] = messages[:2]
    found["authentication_ok"] = messages[2]
    found["parameter_status"] = first(messages, "S")
    found["backend_key_data"] = first(messages, "K")
    found["ready_for_query_idle"] = messages[-1]
    over_tls = Connection(port, tls=True)
    over_tls.start(PROTOCOL_3_0, user="scram", database="postgres")
    found["authentication_sasl_over_tls"] = over_tls.receive()


def record_extended(port, found):
    connection = ready(port)
    connection.query("CREATE TABLE item (id int8 PRIMARY KEY, name text NOT NULL)")
    parse = message("P", string("one") + string("SELECT id, name, NULL::uuid AS other FROM item WHERE id >= $1") + b"\0\0")
    connection.socket.sendall(parse + message("D", b"S" + string("one")) + message("S", b""))
    messages = connection.until("Z")
    for name, tag in {"parse_complete": "1", "parameter_description": "t", "row_description": "T"}.items():
        found[name] = first(messages, tag)
    inserted = connection.query("INSERT INTO item VALUES (1, 'first'), (2, '')")
    found["command_complete_insert"] = first(inserted, "C")
    bind = string("") + string("one") + struct.pack(">hhhiqhh", 1, 1, 1, 8, 1, 1, 1)
    execute = message("E", string("") + struct.pack(">i", 1))
    close = message("C", b"S" + string("one"))
    connection.socket.sendall(message("B", bind) + execute + message("E", string("") + struct.pack(">i", 0)) + close + message("S", b""))
    messages = connection.until("Z")
    for name, tag in {"bind_complete": "2", "data_row": "D", "portal_suspended": "s", "command_complete_select": "C", "close_complete": "3"}.items():
        found[name] = first(messages, tag)
    connection.socket.sendall(message("P", string("") + string("BEGIN") + b"\0\0") + message("D", b"S" + string("")) + message("S", b""))
    found["no_data"] = first(connection.until("Z"), "n")
    found["empty_query_response"] = first(connection.query(""), "I")
    begun = connection.query("BEGIN")
    found["command_complete_begin"] = first(begun, "C")
    found["ready_for_query_in_transaction"] = begun[-1]
    failed = connection.query("INSERT INTO item VALUES (1, 'again')")
    found["error_response_unique_violation"] = first(failed, "E")
    found["ready_for_query_failed"] = failed[-1]


def record_others(port, found):
    connection = ready(port)
    raised = "DO $$ BEGIN RAISE WARNING 'a warning' USING DETAIL = 'a detail', HINT = 'a hint'; END $$"
    found["notice_response"] = first(connection.query(raised), "N")
    found["notification_response"] = first(connection.query("LISTEN changes; NOTIFY changes, 'item 1'"), "A")
    copied = connection.query("COPY item TO STDOUT")
    for name, tag in {"copy_out_response": "H", "copy_data": "d", "copy_done": "c"}.items():
        found[name] = first(copied, tag)
    found["copy_in_response"] = first(connection.query("COPY item FROM STDIN (FORMAT binary)", end="G"), "G")
    connection.socket.sendall(message("f", string("stop")))
    connection.until("Z")
    ended = connection.query("SELECT pg_terminate_backend(pg_backend_pid())", end="E")
    found["error_response_fatal"] = ended[-1]
    replica = ready(port, replication="true")
    found["copy_both_response"] = first(replica.query("START_REPLICATION PHYSICAL 0/1000000", end="W"), "W")


def zig_string(data):
    """The bytes as the lines of a Zig string of at most 100 columns."""
    lines, line = [], ""
    for byte in data:
        text = chr(byte) if 32 <= byte < 127 and chr(byte) not in '"\\' else f"\\x{byte:02x}"
        if len(line) + len(text) > 88:
            lines.append(line)
            line = ""
        line += text
    return " ++\n    ".join(f'"{part}"' for part in lines + [line])


HEADER = """//! One of each message that PostgreSQL {version} sent, recorded by `tools/record_messages.py`. Each holds
//! its tag and its length. Do not edit this file: run the script again.
"""


def main():
    programs = sys.argv[1]
    found = {}
    with tempfile.TemporaryDirectory() as directory:
        data = os.path.join(directory, "data")
        run = lambda *command: subprocess.run(command, check=True, stdout=subprocess.DEVNULL, stderr=sys.stderr)
        run(os.path.join(programs, "initdb"), "-D", data, "-U", "postgres", "--no-sync", "--locale=C", "-E", "UTF8")
        key, certificate = os.path.join(data, "server.key"), os.path.join(data, "server.crt")
        run("openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes", "-days", "1",
            "-subj", "/CN=db.test", "-keyout", key, "-out", certificate)
        os.chmod(key, 0o600)
        with open(os.path.join(data, "pg_hba.conf"), "w") as rules:
            rules.write("host all scram 127.0.0.1/32 scram-sha-256\nhost all all 127.0.0.1/32 trust\nhost replication all 127.0.0.1/32 trust\n")
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        options = f"-p {port} -c listen_addresses=127.0.0.1 -c unix_socket_directories= -c ssl=on -c fsync=off"
        control = os.path.join(programs, "pg_ctl")
        run(control, "-D", data, "-w", "-l", os.path.join(directory, "log"), "-o", options, "start")
        try:
            setup = ready(port)
            version = setup.query("SHOW server_version")
            version = first(version, "D")[11:].decode().split(" ")[0]
            setup.query(f"CREATE ROLE scram LOGIN PASSWORD '{PASSWORD}'")
            record_start(port, found)
            record_extended(port, found)
            record_others(port, found)
        finally:
            run(control, "-D", data, "-m", "immediate", "stop")
    print(HEADER.format(version=version), end="")
    for name, data in found.items():
        print(f"\npub const {name} =\n    {zig_string(data)};")


main()
