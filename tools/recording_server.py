"""What the recorders share: a PostgreSQL server of their own, and a client that sends raw messages.

The server lives in a new temporary directory, and it ends with the recorder. PostgreSQL refuses to run
as root, so run a recorder as another user. It needs openssl, for the server's certificate.
"""

import base64
import contextlib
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

    def scram(self, sasl, password=PASSWORD, entropy=None, header=b"n,,", end_point=b""):
        """Logs in with SCRAM (RFC 7677). It gives what the client sends and the messages of the server, in turn."""
        mechanism = "SCRAM-SHA-256-PLUS" if end_point else "SCRAM-SHA-256"
        assert string(mechanism) in sasl
        nonce = base64.b64encode(entropy or os.urandom(18))
        first = b"n=,r=" + nonce
        opening = header + first
        self.socket.sendall(message("p", string(mechanism) + struct.pack(">i", len(opening)) + opening))
        challenge_message = self.receive()
        challenge = challenge_message[9:]
        fields = dict(part.split(b"=", 1) for part in challenge.split(b","))
        salted = hashlib.pbkdf2_hmac("sha256", password.encode(), base64.b64decode(fields[b"s"]), int(fields[b"i"]))
        key = hmac.digest(salted, b"Client Key", "sha256")
        last = b"c=" + base64.b64encode(header + end_point) + b",r=" + fields[b"r"]
        signature = hmac.digest(hashlib.sha256(key).digest(), b",".join([first, challenge, last]), "sha256")
        last += b",p=" + base64.b64encode(bytes(a ^ b for a, b in zip(key, signature)))
        self.socket.sendall(message("p", last))
        return opening, challenge_message, last, self.receive()


def ready(port, user="postgres", **parameters):
    connection = Connection(port)
    connection.start(PROTOCOL_3_0, user=user, database="postgres", **parameters)
    connection.until("Z")
    return connection


def first(messages, tag):
    return next(m for m in messages if m[:1] == tag.encode())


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


@contextlib.contextmanager
def server(programs, *settings):
    """Starts a server with the programs of the directory `programs` and these settings, and gives its port."""
    with tempfile.TemporaryDirectory() as directory:
        data = os.path.join(directory, "data")
        run = lambda *command: subprocess.run(command, check=True, stdout=subprocess.DEVNULL, stderr=sys.stderr)
        run(os.path.join(programs, "initdb"), "-D", data, "-U", "postgres", "--no-sync", "--locale=C", "-E", "UTF8")
        key, certificate = os.path.join(data, "server.key"), os.path.join(data, "server.crt")
        run("openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes", "-days", "1",
            "-subj", "/CN=db.test", "-keyout", key, "-out", certificate)
        os.chmod(key, 0o600)
        with open(os.path.join(data, "pg_hba.conf"), "w") as rules:
            rules.write("host all scram,scram_long 127.0.0.1/32 scram-sha-256\nhost all all 127.0.0.1/32 trust\nhost replication all 127.0.0.1/32 trust\n")
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        options = f"-p {port} -c listen_addresses=127.0.0.1 -c unix_socket_directories= -c ssl=on -c fsync=off" + "".join(f" -c {setting}" for setting in settings)
        control = os.path.join(programs, "pg_ctl")
        run(control, "-D", data, "-w", "-l", os.path.join(directory, "log"), "-o", options, "start")
        try:
            yield port
        finally:
            run(control, "-D", data, "-m", "immediate", "stop")


def server_version(connection):
    """The version, such as 16.16."""
    return first(connection.query("SHOW server_version"), "D")[11:].decode().split(" ")[0]
