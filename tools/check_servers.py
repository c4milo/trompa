#!/usr/bin/env python3
"""Checks trompa against real PostgreSQL servers, over TLS.

    zig build server-check
    python3 tools/check_servers.py <directory of initdb and pg_ctl>...

It takes one directory for each version. For each one, it starts a server with a certificate of
src/sim/certificates, and a role that logs in with SCRAM. zig-out/bin/server_check then does the checks, and
this script kills and starts servers when it asks for that. When PgBouncer is installed, the checks also run
through it. Run it as a user that is not root, because PostgreSQL refuses root.
"""

import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROGRAM = os.path.join(ROOT, "zig-out", "bin", "server_check")
VALIDATOR = os.path.join(ROOT, "tools", "server_check", "token_validator.c")
CERTIFICATES = os.path.join(ROOT, "src", "sim", "certificates")
ROOT_CERTIFICATE = os.path.join(CERTIFICATES, "root.pem")
HOST_NAME = "db.test"
PASSWORD = "pencil"
# The first versions with protocol 3.2 and with TLS from the first byte.
PROTOCOL_3_2_VERSION = 18
DIRECT_TLS_VERSION = 17
# The first version that takes a token of OAuth.
OAUTH_VERSION = 18
PART_SECONDS_MAX = 180
POOLER_PROGRAM = shutil.which("pgbouncer", path=os.environ.get("PATH", "") + ":/usr/sbin")
# What `server_check refused_settings` can start a session with.
REFUSED = ("unknown_setting", "bad_value", "failing_sql", "open_transaction")
# How much of the log of a server that does not start is shown.
LOG_LINES = 10

RULES = """
local all by_peer peer map=anyone
local all by_password scram-sha-256
local all all trust
hostssl all clear_text 127.0.0.1/32 password
hostssl all by_certificate 127.0.0.1/32 cert map=by_name
hostssl all db.test 127.0.0.1/32 scram-sha-256 clientcert=verify-full
hostssl all all 127.0.0.1/32 scram-sha-256
hostssl replication all 127.0.0.1/32 scram-sha-256
hostnossl app app 127.0.0.1/32 scram-sha-256
"""
OAUTH_RULE = """
hostssl all bearer 127.0.0.1/32 oauth issuer="https://issuer.example" scope="read_items" delegate_ident_mapping=1
"""
# What a slot for the changes of tables needs. The limit has the same value in tools/server_check/replication_checks.zig.
LOGICAL = """
wal_level = logical
max_slot_wal_keep_size = '48MB'
"""
# 32 MB of log, which belongs to no table.
BUSY = "SELECT count(pg_logical_emit_message(false, 'busy', repeat('x', 1048576))) FROM generate_series(1, 32)"
# `peer` compares the user with that of the machine, and the first map takes each one. The second one is for the common
# name of the certificates.
USER_NAMES = """
anyone /^.*$ by_peer
by_name db.test by_certificate
"""
# PgBouncer in front of a server. It has two sessions, as many as the pool of the checks has connections.
POOLER = """
[databases]
app = host={server.sockets} port={server.port} dbname={self.database} user=app
[pgbouncer]
listen_addr = 127.0.0.1
listen_port = {self.port}
unix_socket_dir =
auth_type = scram-sha-256
auth_file = {self.path}.users
client_tls_sslmode = require
client_tls_cert_file = {server.data}/server.crt
client_tls_key_file = {server.data}/server.key
default_pool_size = 2
max_prepared_statements = 100
server_login_retry = 0.1
logfile = {self.path}.log
pool_mode = {mode}
"""
# The extensions whose types trompa knows. A server can lack them.
EXTENSIONS = ("hstore", "vector")
# What makes PgBouncer take the settings that some checks use.
TRACKED = "track_extra_parameters = IntervalStyle, statement_timeout, idle_in_transaction_session_timeout"
# What makes PgBouncer refuse a client that shows no certificate.
CERTIFIED = f"client_tls_sslmode = verify-full\nclient_tls_ca_file = {ROOT_CERTIFICATE}"
# The users of `server_check login`, `server_check socket` and `server_check certificates`.
USERS = f"""
CREATE ROLE by_peer LOGIN;
CREATE ROLE by_password LOGIN PASSWORD '{PASSWORD}';
CREATE ROLE asked_password LOGIN PASSWORD '{PASSWORD}';
CREATE ROLE clear_text LOGIN PASSWORD '{PASSWORD}';
CREATE ROLE bearer LOGIN;
CREATE ROLE by_certificate LOGIN;
CREATE ROLE "db.test" LOGIN PASSWORD '{PASSWORD}';
"""


class Server:
    """One server in a directory of its own."""

    def __init__(self, programs, version, directory, name, port=None):
        self.programs = programs
        self.has_oauth = version >= OAUTH_VERSION
        self.data = os.path.join(directory, name)
        self.log = os.path.join(directory, name + ".log")
        self.sockets = directory
        self.port = port or free_port()

    def run(self, program, *arguments):
        command = [os.path.join(self.programs, program), *arguments]
        done = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=environment(PGPASSWORD=PASSWORD))
        if done.returncode != 0:
            raise SystemExit(f"{' '.join(command)}\n{done.stdout}")
        return done.stdout

    def create(self):
        """The superuser is `app`, so that the checks can end sessions and change the configuration."""
        password = self.data + ".password"
        with open(password, "w") as file:
            file.write(PASSWORD)
        self.run("initdb", "-D", self.data, "-U", "app", "--pwfile", password, "-A", "scram-sha-256", "--locale=C", "-E", "UTF8", "--no-sync")
        with open(os.path.join(self.data, "pg_hba.conf"), "w") as file:
            file.write((OAUTH_RULE if self.has_oauth else "") + RULES)
        with open(os.path.join(self.data, "pg_ident.conf"), "w") as file:
            file.write(USER_NAMES)
        if self.has_oauth:
            with open(os.path.join(self.data, "postgresql.conf"), "a") as file:
                file.write(f"oauth_validator_libraries = '{self.build_validator()}'\n")
        with open(os.path.join(self.data, "postgresql.conf"), "a") as file:
            file.write(LOGICAL)
            file.write(f"ssl_ca_file = '{ROOT_CERTIFICATE}'\n")
        self.set_certificate()
        self.start()
        self.execute("CREATE DATABASE app", USERS)

    def build_validator(self):
        """It needs the headers of the server, which some packages have apart."""
        library = os.path.join(self.sockets, "token_validator")
        headers = self.run("pg_config", "--includedir-server").strip()
        how = ["-bundle", "-undefined", "dynamic_lookup"] if sys.platform == "darwin" else ["-shared", "-fPIC"]
        subprocess.run(["cc", *how, "-Wall", "-Wextra", "-Werror", "-isystem", headers, "-o", library + ".so", VALIDATOR], check=True)
        return library + ".so"

    def copy_from(self, primary):
        address = f"host=127.0.0.1 port={primary.port} user=app password={PASSWORD} sslmode=require"
        self.run("pg_basebackup", "-D", self.data, "-R", "-c", "fast", "-d", address)
        self.start()

    def follow(self, primary):
        """A standby takes the log of another server from now on."""
        address = f"host=127.0.0.1 port={primary.port} user=app password={PASSWORD} sslmode=require"
        self.execute(f"ALTER SYSTEM SET primary_conninfo = '{address}'", "SELECT pg_reload_conf()")

    def execute(self, *statements):
        for sql in statements:
            self.run("psql", "-h", self.sockets, "-p", str(self.port), "-U", "app", "-d", "postgres", "-c", sql)

    def set_certificate(self):
        for source, target, mode in (("good.pem", "server.crt", 0o644), ("good.key.pem", "server.key", 0o600)):
            path = os.path.join(self.data, target)
            shutil.copyfile(os.path.join(CERTIFICATES, source), path)
            os.chmod(path, mode)

    def start(self):
        options = f"-p {self.port} -k {self.sockets} -c listen_addresses=127.0.0.1 -c ssl=on -c timezone=UTC -c fsync=off"
        try:
            self.run("pg_ctl", "-D", self.data, "-w", "-l", self.log, "-o", options, "start")
        except SystemExit as failure:
            with open(self.log) as log:
                raise SystemExit(f"{failure}\n{''.join(log.readlines()[-LOG_LINES:])}") from None

    def kill(self):
        """Ends each process of the server with no warning, as a machine that loses its power does."""
        with open(os.path.join(self.data, "postmaster.pid")) as file:
            postmaster = int(file.readline())
        processes = [postmaster, *children(postmaster)]
        for process in processes:
            os.kill(process, signal.SIGKILL)
        while any(is_running(process) for process in processes):
            time.sleep(0.01)
        # A process that nobody collected keeps its number, and the next start would take it for a server.
        for lock in (os.path.join(self.data, "postmaster.pid"), os.path.join(self.sockets, f".s.PGSQL.{self.port}.lock")):
            os.remove(lock)

    def restart_after_kill(self):
        self.kill()
        # The checks made commits wait for a standby that is not there.
        with open(os.path.join(self.data, "postgresql.auto.conf"), "w"):
            pass
        self.start()

    def stop(self):
        """Ends the server when it runs. A failure of a check comes first, so this one says nothing."""
        subprocess.run([os.path.join(self.programs, "pg_ctl"), "-D", self.data, "-w", "-m", "immediate", "stop"],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


class Pooler:
    """PgBouncer in front of a server, with a database of its own. A client has a session of the server for one
    transaction, or for as long as it is there."""

    def __init__(self, server, mode, *settings):
        self.database = f"pooled_{free_port()}"
        self.port = free_port()
        self.path = os.path.join(server.sockets, self.database)
        server.execute(f"CREATE DATABASE {self.database}")
        with open(self.path + ".users", "w") as file:
            file.write(f'"app" "{PASSWORD}"\n')
        with open(self.path + ".ini", "w") as file:
            file.write(POOLER.format(self=self, server=server, mode=mode) + "\n".join(settings) + "\n")

    def __enter__(self):
        self.process = subprocess.Popen([POOLER_PROGRAM, "-q", self.path + ".ini"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        while self.process.poll() is None:
            with socket.socket() as probe:
                if probe.connect_ex(("127.0.0.1", self.port)) == 0:
                    return self
            time.sleep(0.01)
        self.show_log()
        raise SystemExit("PgBouncer did not start")

    def __exit__(self, *_):
        self.process.terminate()
        self.process.wait()

    def show_log(self):
        with open(self.path + ".log") as log:
            print("".join(log.readlines()[-LOG_LINES:]), flush=True)

    def check(self, *arguments, orders=None):
        is_good = check(self, *arguments, orders=orders, PGCHANNELBINDING="prefer")
        if not is_good:
            self.show_log()
        return is_good


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def children(parent):
    listed = subprocess.run(["ps", "-A", "-o", "pid=,ppid="], stdout=subprocess.PIPE, text=True, check=True).stdout
    pairs = (line.split() for line in listed.splitlines())
    return [int(process) for process, of in pairs if int(of) == parent]


def is_running(process):
    """A process that ended but was not collected runs no more."""
    listed = subprocess.run(["ps", "-o", "stat=", "-p", str(process)], stdout=subprocess.PIPE, text=True).stdout.strip()
    return bool(listed) and not listed.startswith("Z")


def environment(**more):
    kept = {name: value for name, value in os.environ.items() if not name.startswith("PG")}
    return kept | more


def check(server, *arguments, orders=None, **more):
    """Runs one part of the checks. Each line of its output is an order, whose name `orders` holds."""
    return run_part(arguments, orders, environment(
        PGHOST=HOST_NAME, PGHOSTADDR="127.0.0.1", PGPORT=str(server.port), PGUSER="app", PGDATABASE="app", PGPASSWORD=PASSWORD,
        PGSSLROOTCERT=ROOT_CERTIFICATE, **more))


def check_socket(server, user, **password):
    """The same over the Unix socket, which needs no certificate."""
    return run_part(("socket", user), None, environment(PGHOST=server.sockets, PGPORT=str(server.port), PGUSER=user, PGDATABASE="app", **password))


def run_part(arguments, orders, variables):
    begin = time.monotonic()
    with subprocess.Popen([PROGRAM, *arguments], stdout=subprocess.PIPE, text=True, env=variables) as program:
        for line in program.stdout:
            orders[line.strip()]()
        status = program.wait(PART_SECONDS_MAX)
    print(f"  {'ok    ' if status == 0 else 'FAILED'} {' '.join(arguments)}  ({time.monotonic() - begin:.1f} s)", flush=True)
    return status == 0


def check_starts(server, version):
    """The ways to start a session. A version that lacks one must say so, and not break."""
    has_direct = version >= DIRECT_TLS_VERSION
    has_3_2 = version >= PROTOCOL_3_2_VERSION
    return [
        check(server, "start", "request", "3.0", "ready"),
        check(server, "start", "cleartext", "3.0", "ready"),
        check(server, "start", "direct", "3.0", "ready" if has_direct else "ended"),
        check(server, "start", "request", "3.2", "ready" if has_3_2 else "version"),
    ]


def check_extensions(server):
    """The types of those extensions that this server has."""
    found = server.run("psql", "-h", server.sockets, "-p", str(server.port), "-U", "app", "-d", "app", "-Atc", "SELECT name FROM pg_available_extensions").split()
    for name in EXTENSIONS:
        if name not in found:
            print(f"  no {name} here, so nothing checks its types", flush=True)
    return [check(server, "extensions", name) for name in EXTENSIONS if name in found]


def check_poolers(server):
    if POOLER_PROGRAM is None:
        print("  no PgBouncer here, so nothing runs through it", flush=True)
        return []
    results = []
    with Pooler(server, "transaction") as pooler:
        results += [pooler.check("tables"), pooler.check("pooler", orders={"restart": server.restart_after_kill})]
    with Pooler(server, "transaction", TRACKED) as pooler:
        results += [pooler.check(part) for part in ("tables", "types", "named_types", "copies", "schema", "polled", "idle")]
    with Pooler(server, "session", TRACKED) as pooler:
        results += [pooler.check(part) for part in ("tables", "requests", "nested", "channels")]
    with Pooler(server, "session", CERTIFIED) as pooler:
        results.append(pooler.check("certificates", "pooler"))
    return results


def check_replication(server):
    """Another program has the slot for a while, another database is busy, and the server dies."""
    program = [os.path.join(server.programs, "pg_recvlogical"), "-h", server.sockets, "-p", str(server.port), "-U", "app", "-d", "app",
               "-S", "search", "--start", "-f", os.devnull, "-o", "proto_version=1", "-o", "publication_names=goods"]
    held = []

    def release():
        other = held.pop()
        other.terminate()
        other.wait()

    return check(server, "replication", orders={
        "hold": lambda: held.append(subprocess.Popen(program, stderr=subprocess.DEVNULL, env=environment())),
        "release": release,
        "busy": lambda: server.execute(BUSY, "CHECKPOINT"),
        "restart": server.restart_after_kill,
    })


def check_replicas(primary, first, second):
    """The replicas die and come back, and then the first one takes the place of the primary."""
    def start_both():
        first.start()
        second.start()

    def switch():
        # The primary sends all of its log before it ends, so the replicas have the same.
        primary.run("pg_ctl", "-D", primary.data, "-w", "-m", "fast", "stop")
        first.run("pg_ctl", "-D", first.data, "-w", "promote")
        second.follow(first)

    for replica in (first, second):
        replica.copy_from(primary)
    orders = {"kill first": first.kill, "kill second": second.kill, "start both": start_both, "switch": switch}
    return check(primary, "replicas", str(first.port), str(second.port), orders=orders)


def check_version(programs):
    text = subprocess.run([os.path.join(programs, "postgres"), "--version"], stdout=subprocess.PIPE, text=True, check=True).stdout
    print(text.strip(), flush=True)
    version = int(re.search(r"\) (\d+)", text)[1])
    with tempfile.TemporaryDirectory() as directory:
        primary = Server(programs, version, directory, "primary")
        standby = Server(programs, version, directory, "standby")
        replicas = [Server(programs, version, directory, name) for name in ("replica_1", "replica_2")]
        try:
            primary.create()
            results = check_starts(primary, version)
            results += [check(primary, part) for part in ("tables", "types", "named_types", "requests", "nested", "copies", "channels", "logs", "schema", "polled", "idle")]
            results += check_extensions(primary)
            logins = ("asked_password", "clear_text") + (("bearer",) if version >= OAUTH_VERSION else ())
            results += [check(primary, "login", kind) for kind in logins]
            results.append(check(primary, "certificates", "server"))
            results += [check(primary, "settings"), *(check(primary, "refused_settings", what) for what in REFUSED)]
            results += [check_socket(primary, "app"), check_socket(primary, "by_peer"), check_socket(primary, "by_password", PGPASSWORD=PASSWORD)]
            results.append(check(primary, "losses", orders={"restart": primary.restart_after_kill}))
            results += check_poolers(primary)
            results.append(check_replication(primary))
            results.append(check(primary, "first_copy"))
            standby.copy_from(primary)

            def promote():
                primary.kill()
                standby.run("pg_ctl", "-D", standby.data, "-w", "promote")

            results.append(check(primary, "failover", str(standby.port), orders={"promote": promote}))
            results.append(check_replicas(standby, *replicas))
        finally:
            for server in (primary, standby, *replicas):
                server.stop()
    return all(results)


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    # Each version runs, also after one failed.
    sys.exit(0 if all([check_version(programs) for programs in sys.argv[1:]]) else 1)
