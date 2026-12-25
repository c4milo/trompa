//! What the tests of the driver run, and what the simulated server answers.
const cocuyo_rotor = @import("cocuyo_rotor");
const sim = @import("sim");
const trompa = @import("trompa");
const trompa_rotor = @import("trompa_rotor");

const int8_id: u32 = 20;
const text_id: u32 = 25;
pub const second_ns: u64 = 1_000_000_000;

pub const Select = trompa.Statement("SELECT items", struct {}, struct { id: i64 });
pub const SelectSlow = trompa.Statement("SELECT slow", struct {}, struct { id: i64 });
pub const Insert = trompa.Statement("INSERT item", struct { text: []const u8 }, struct {});
pub const LoadItems = trompa.Load("items", struct { id: i64 });
pub const copy_items = "COPY items TO STDOUT";
pub const channel = "jobs";
/// It breaks a constraint.
pub const InsertTwice = trompa.Statement("INSERT twice", struct {}, struct {});
pub const InsertStandby = trompa.Statement("INSERT standby", struct {}, struct {});

const id_columns: []const sim.script.Column = &.{.{ .name = "id", .type_id = int8_id }};
const rows: []const []const ?[]const u8 = &.{
    &.{"\x00\x00\x00\x00\x00\x00\x00\x01"},
    &.{"\x00\x00\x00\x00\x00\x00\x00\x02"},
};

/// The place of each answer that writes.
pub const insert_place: usize = 2;
pub const standby_place: usize = 3;
pub const load_place: usize = 4;
pub const script: []const sim.Answer = &.{
    .{ .sql = "SELECT items", .columns = id_columns, .rows = rows, .tag = "SELECT 2" },
    .{ .sql = "SELECT slow", .columns = id_columns, .rows = rows, .tag = "SELECT 2", .delay_ns = 60 * second_ns },
    .{ .sql = "INSERT item", .parameter_type_ids = &.{text_id}, .tag = "INSERT 0 1", .writes = true },
    .{ .sql = "INSERT standby", .tag = "INSERT 0 1", .writes = true, .standby_ns = 60 * second_ns },
    .{ .sql = LoadItems.sql, .copy = .from_client, .columns = id_columns, .writes = true },
    .{ .sql = LoadItems.check.sql, .columns = id_columns },
    .{
        .sql = "SELECT (CASE WHEN pg_is_in_recovery() THEN pg_last_wal_replay_lsn() ELSE pg_current_wal_insert_lsn() END - '0/0'::pg_lsn)::int8",
        .columns = &.{.{ .name = "int8", .type_id = int8_id }},
        .gives_position = true,
        .tag = "SELECT 1",
    },
    .{ .sql = copy_items, .copy = .to_client, .columns = id_columns, .rows = &.{ &.{"1\n"}, &.{"2\n"} }, .tag = "COPY 2" },
    .{ .sql = "INSERT twice", .failure = .{ .stage = .execute, .report = .{ .code = "23505", .message = "duplicate key" } } },
};

pub const Pool = trompa.Pool(.{
    .statements = &.{ Select, SelectSlow, Insert, InsertStandby },
    .connections = 3,
    .requests = 8,
    .request_bytes = 40_000,
    .message_bytes = 1024,
    .output_bytes = 60_000,
    .handshakes = 2,
});

pub const Resolver = cocuyo_rotor.Resolver(.{ .lookups = 2 * Pool.sockets_max });
pub const Driver = trompa_rotor.Driver(Pool, .{ .Resolver = Resolver });
