#!/bin/bash
# What breaks when trompa talks to PgBouncer: each setting of the pooler, one after the other.
set -u
B=/usr/lib/postgresql/18/bin
D=$(mktemp -d); chmod 755 "$D"
pgbouncer --version
$B/initdb -D "$D/data" -U app --auth=trust >/dev/null
$B/pg_ctl -D "$D/data" -o "-p 54320 -k $D" -l "$D/log" -w start >/dev/null
P="$B/psql -X -q -h $D -p 54320 -U app"
$P -d postgres -c "create database app" -c "alter user app password 'pencil'"
$P -d app -c "create table users(id uuid primary key, email text)" -c "insert into users select ('00000000-0000-0000-0000-00000000000' || n)::uuid, 'u' || n || '@example.com' from generate_series(0, 3) n" -c "create table counters(name text primary key, value int8)" -c "create table items(id int8 primary key, name text, stock int4)"
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=db.test -addext subjectAltName=DNS:db.test -keyout "$D/key" -out "$D/cert" 2>/dev/null
echo '"app" "pencil"' > "$D/users"
start() { # <settings...>
  cat > "$D/ini" <<I
[databases]
app = host=$D port=54320 dbname=app user=app
[pgbouncer]
listen_addr = 127.0.0.1
listen_port = 64320
unix_socket_dir = $D
auth_type = scram-sha-256
auth_file = $D/users
client_tls_sslmode = require
client_tls_cert_file = $D/cert
client_tls_key_file = $D/key
logfile = $D/bouncer.log
pidfile = $D/pid
verbose = 1
I
  for line in "$@"; do echo "$line" >> "$D/ini"; done
  : > "$D/bouncer.log"
  pgbouncer -d "$D/ini" 2>/dev/null; sleep 1
}
stop() { kill "$(cat "$D/pid")"; sleep 1; }
export PGHOST=db.test PGHOSTADDR=127.0.0.1 PGPORT=64320 PGUSER=app PGPASSWORD=pencil PGDATABASE=app PGSSLROOTCERT=$D/cert
try() { # <title> <settings...>
  echo "=== $1"; shift
  start "$@"
  for name in $PROGRAMS; do
    echo "--- $name"; timeout 20 "$BIN/$name" 2>&1 | cut -c1-230 | head -${LINES_MAX:-6}
  done
  grep -E "WARNING|ERROR|closing because|unsupported|error" "$D/bouncer.log" | cut -c1-230 | sort | uniq -c | sort -rn | head -5
  stop
}
PROGRAMS="logs_and_traces"
try "transaction mode, as it comes" "pool_mode = transaction"
PROGRAMS="logs_and_traces one_query answer_later compare_and_swap load_items job_queue"
try "transaction mode, statement_timeout ignored" "pool_mode = transaction" "ignore_startup_parameters = statement_timeout"
try "session mode, statement_timeout ignored" "pool_mode = session" "ignore_startup_parameters = statement_timeout"
try "transaction mode, tracked" "pool_mode = transaction" "track_extra_parameters = IntervalStyle, statement_timeout"
$B/pg_ctl -D "$D/data" -m immediate stop >/dev/null
