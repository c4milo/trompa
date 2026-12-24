"""The PostgreSQL server of the comparison: its certificate, its table, and the cores that it runs on."""

import os
import socket
import subprocess
import time

NAME = "localhost"
# The name is also that of the IPv6 address, and the way through the kernel is not the same for both. Some libraries try that
# one first. The server listens on one address, so each library takes the same way.
ADDRESS = "127.0.0.1"
USER = "bench"
PASSWORD = "bench"
LOG_LINES = 20

# Each key of the comparison has 100 rows from it on, and 16 keys after it.
TABLE = """
CREATE TABLE bench_users (
  id int4 PRIMARY KEY,
  email text NOT NULL,
  name text NOT NULL,
  is_active bool NOT NULL,
  created_at timestamptz NOT NULL
);
INSERT INTO bench_users
SELECT id, 'user' || lpad(id::text, 6, '0') || '@example.com', 'Name ' || lpad(id::text, 6, '0'), id % 2 = 0,
       timestamptz '2026-01-01 00:00:00+00' + id * interval '1 second'
FROM generate_series(1, 10200) AS id;

-- The rows that the programs load with COPY. They are in no log and no index, so the server does little for each one.
CREATE UNLOGGED TABLE bench_copied (id int4 NOT NULL, email text NOT NULL, name text NOT NULL, is_active bool NOT NULL, created_at timestamptz NOT NULL);
"""

# What a load must leave: the count of the rows, and whether each one of a sample is as its key says.
CHECK_COPIED = """
SELECT (SELECT count(*) FROM bench_copied),
       (SELECT coalesce(bool_and(email = 'user' || lpad(id::text, 6, '0') || '@example.com' AND name = 'Name ' || lpad(id::text, 6, '0')
                                 AND is_active = (id % 2 = 0) AND created_at = timestamptz '2026-01-01 00:00:00+00' + id * interval '1 second'), true)
        FROM bench_copied TABLESAMPLE SYSTEM (1));
"""

# Every library gets the same cipher, and nothing but the queries runs on the server's cores.
SETTINGS = {
    "listen_addresses": ADDRESS,
    "ssl": "on",
    "ssl_tls13_ciphers": "TLS_AES_128_GCM_SHA256",
    "shared_buffers": "256MB",
    "autovacuum": "off",
    "fsync": "off",
    "jit": "off",
    "max_connections": "50",
    "timezone": "UTC",
}


def run(*command):
    done = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if done.returncode != 0:
        raise SystemExit(f"{' '.join(command)}\n{done.stdout}")
    return done.stdout


class Server:
    """A server in a directory of its own. `programs` is the directory of initdb and pg_ctl."""

    def __init__(self, programs, directory):
        self.programs = programs
        self.directory = directory
        self.data = os.path.join(directory, "data")
        self.root_certificate = os.path.join(directory, "root.pem")
        self.log = os.path.join(directory, "log")
        self.port = free_port()

    def program(self, name):
        return os.path.join(self.programs, name)

    def create(self, cores):
        password = os.path.join(self.directory, "password")
        with open(password, "w") as file:
            file.write(PASSWORD)
        run(self.program("initdb"), "-D", self.data, "-U", USER, "--pwfile", password, "--auth-host=scram-sha-256", "--auth-local=trust",
            "--locale=C", "-E", "UTF8", "--no-sync")
        self.make_certificate()
        with open(os.path.join(self.data, "postgresql.conf"), "a") as file:
            file.writelines(f"{name} = '{value}'\n" for name, value in SETTINGS.items())
            file.write(f"port = {self.port}\nunix_socket_directories = '{self.directory}'\n")
        self.start(cores)
        self.query(f"CREATE DATABASE {USER}", "postgres")
        self.query(TABLE)
        self.query("VACUUM (FREEZE, ANALYZE) bench_users")

    def make_certificate(self):
        """An authority, and a certificate for the server's name that it signs."""
        key, request, extensions = (os.path.join(self.directory, name) for name in ("root.key", "server.csr", "server.ext"))
        curve = ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes"]
        run("openssl", "req", "-x509", *curve, "-days", "30", "-subj", "/CN=bench authority", "-keyout", key, "-out", self.root_certificate,
            "-addext", "keyUsage=critical,keyCertSign")
        server_key = os.path.join(self.data, "server.key")
        run("openssl", "req", "-new", *curve, "-subj", f"/CN={NAME}", "-keyout", server_key, "-out", request)
        os.chmod(server_key, 0o600)
        with open(extensions, "w") as file:
            file.write(f"subjectAltName=DNS:{NAME}\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n")
        run("openssl", "x509", "-req", "-days", "30", "-in", request, "-CA", self.root_certificate, "-CAkey", key, "-CAcreateserial",
            "-extfile", extensions, "-out", os.path.join(self.data, "server.crt"))

    def start(self, cores):
        run("taskset", "-c", cores, self.program("pg_ctl"), "-D", self.data, "-w", "-l", self.log, "start")

    def log_end(self):
        """What the server said last, for a program that failed."""
        with open(self.log, errors="replace") as file:
            return "".join(file.readlines()[-LOG_LINES:])

    def stop(self):
        subprocess.run([self.program("pg_ctl"), "-D", self.data, "-w", "-m", "immediate", "stop"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def query(self, sql, database=USER):
        return run(self.program("psql"), "-X", "-q", "-A", "-t", "-v", "ON_ERROR_STOP=1", "-h", self.directory, "-p", str(self.port), "-U", USER, "-d", database, "-c", sql)

    def empty_copied(self):
        self.query("TRUNCATE bench_copied")

    def check_copied(self, rows, rows_least):
        """Each load has `rows` rows, and it left all of them or none."""
        count, is_right = self.query(CHECK_COPIED).strip().split("|")
        if int(count) < rows_least or int(count) % rows != 0 or is_right != "t":
            raise SystemExit(f"the loads left {count} rows, and it is {is_right} that they are right")

    def wait_until_idle(self):
        """The sessions of the last program end after it does, and the next program must not pay for that."""
        for _ in range(100):
            if self.query("SELECT count(*) FROM pg_stat_activity WHERE backend_type = 'client backend'").strip() == "1":
                return
            time.sleep(0.02)

    def environment(self, is_secure):
        """What each program reads. All of them check the server's certificate and its name."""
        kept = {name: value for name, value in os.environ.items() if not name.startswith("PG")}
        return kept | {
            "PGHOST": NAME,
            "PGHOSTADDR": ADDRESS,
            "PGPORT": str(self.port),
            "PGUSER": USER,
            "PGPASSWORD": PASSWORD,
            "PGDATABASE": USER,
            "PGSSLMODE": "verify-full" if is_secure else "disable",
            "PGSSLROOTCERT": self.root_certificate,
        }


def free_port():
    with socket.socket() as probe:
        probe.bind((ADDRESS, 0))
        return probe.getsockname()[1]
