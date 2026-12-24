//! Each statement of the checks, for the list of the pool.
const trompa = @import("trompa");
const named_type_checks = @import("named_type_checks.zig");
const type_checks = @import("type_checks.zig");

pub const all = type_checks.statements ++ named_type_checks.statements ++ [_]type{ InsertItem, InsertLater, Sleep, Numbers, LongRow, Backend, IsOverSocket, Session, HasItem, CheckSetting, Copy, SleepAtCommit, IsWaiting, Sessions, CountLoaded, SumLoaded, IsEachType, EndListener, ShownCertificate, trompa.Notify };

/// `item` has a primary key that is checked at once.
pub const InsertItem = trompa.Statement("INSERT INTO item (id) VALUES ($1)", struct { id: i64 }, struct {});
/// `later` has a unique constraint that is checked at the commit.
pub const InsertLater = trompa.Statement("INSERT INTO later (id) VALUES ($1)", struct { id: i64 }, struct {});
/// The commit of a row in `slow` takes a minute.
pub const SleepAtCommit = trompa.Statement("INSERT INTO slow (id) VALUES ($1)", struct { id: i64 }, struct {});
pub const Sleep = trompa.Statement("SELECT count(*) AS value FROM pg_sleep($1)", struct { seconds: f64 }, struct { value: i64 });
pub const Numbers = trompa.Statement("SELECT value::int8 AS value FROM generate_series(1, $1::int8) value", struct { count: i64 }, struct { value: i64 });
pub const LongRow = trompa.Statement("SELECT repeat('x', $1) AS value", struct { bytes: i32 }, struct { value: []const u8 });
pub const Backend = trompa.Statement("SELECT pg_backend_pid() AS value", struct {}, struct { value: i32 });
/// Whether the session has no address. One over TCP always has one.
pub const IsOverSocket = trompa.Statement("SELECT inet_server_addr() IS NULL AS value", struct {}, struct { value: bool });
/// Whether the server read the certificate of the client. Each one of the checks has this name.
pub const ShownCertificate = trompa.Statement("SELECT coalesce(client_dn = '/CN=db.test', false) AS value FROM pg_stat_ssl WHERE pid = pg_backend_pid()", struct {}, struct { value: bool });
/// A number that changes when a session of the server is another one.
pub const Sessions = trompa.Statement("SELECT sum(pid)::int8 AS value FROM pg_stat_activity WHERE backend_type = 'client backend'", struct {}, struct { value: i64 });
/// A number of a session: the port of its server, and whether it is a standby.
pub const Session = trompa.Statement("SELECT inet_server_port() * CASE WHEN pg_is_in_recovery() THEN -1 ELSE 1 END AS value", struct {}, struct { value: i32 });
/// The same number, of a standby that applies no more changes, and of one that applies them again.
pub const PauseReplay = trompa.Statement("SELECT -inet_server_port() AS value FROM pg_wal_replay_pause()", struct {}, struct { value: i32 });
pub const ResumeReplay = trompa.Statement("SELECT -inet_server_port() AS value FROM pg_wal_replay_resume()", struct {}, struct { value: i32 });
/// Whether a row is in one of the tables.
pub const HasItem = trompa.Statement("SELECT EXISTS (SELECT FROM item WHERE id = $1 UNION ALL SELECT FROM slow WHERE id = $1) AS value", struct { id: i64 }, struct { value: bool });
/// It fails when the setting has another value.
pub const CheckSetting = trompa.Statement("SELECT 1 / (current_setting($1) = $2)::int AS value", struct { name: []const u8, value: []const u8 }, struct { value: i32 });
/// Whether another session waits for what `event` names.
pub const IsWaiting = trompa.Statement("SELECT EXISTS (SELECT FROM pg_stat_activity WHERE wait_event = $1 AND pid <> pg_backend_pid()) AS value", struct { event: []const u8 }, struct { value: bool });
/// Ends the session whose last command was a LISTEN.
pub const EndListener = trompa.Statement("SELECT count(pg_terminate_backend(pid)) AS value FROM pg_stat_activity WHERE query LIKE 'LISTEN %'", struct {}, struct { value: i64 });
pub const Copy = trompa.Statement("COPY item TO STDOUT", struct {}, struct {});
pub const CountLoaded = trompa.Statement("SELECT count(*) AS value FROM loaded", struct {}, struct { value: i64 });
pub const SumLoaded = trompa.Statement("SELECT coalesce(sum(id), 0)::int8 AS value FROM loaded", struct {}, struct { value: i64 });
/// Whether the server has this text for the columns of a row that are not null.
pub const IsEachType = trompa.Statement("SELECT concat_ws('|', id, \"a bool\", n4, o, f4, f8, n, t, b, u, d, c, ts, tz, i, a, j, jb, m, ns, ts2) = $2 AS value FROM each_type WHERE id = $1", struct { id: i16, text: []const u8 }, struct { value: bool });

/// What a new database gets first.
pub const tables =
    \\CREATE TABLE item (id int8 PRIMARY KEY);
    \\CREATE TABLE later (id int8 CONSTRAINT later_once UNIQUE DEFERRABLE INITIALLY DEFERRED);
    \\CREATE TABLE slow (id int8);
    \\CREATE FUNCTION sleep_at_commit() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_sleep(60); RETURN NULL; END $$;
    \\CREATE CONSTRAINT TRIGGER slow_commit AFTER INSERT ON slow DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION sleep_at_commit();
    \\CREATE TABLE loaded (id int8 PRIMARY KEY, name text, at timestamptz);
    \\CREATE TYPE feeling AS ENUM ('sad', 'ok');
    \\CREATE TABLE each_type (id int2, "a bool" bool, n4 int4, o oid, f4 float4, f8 float8, n numeric, t text, b bytea, u uuid, d date, c time,
    \\  ts timestamp, tz timestamptz, i interval, a inet, j json, jb jsonb, m feeling, ns int8[], ts2 text[]);
    \\CREATE TABLE refusing (id int8);
    \\CREATE FUNCTION refuse() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'no rows today'; END $$;
    \\CREATE TRIGGER refusing_rows BEFORE INSERT ON refusing FOR EACH STATEMENT EXECUTE FUNCTION refuse();
;
