//! The scenarios whose statements name types that a database made (docs/design.md §11, "Types that a database made"). The
//! server says the ids of the names before it prepares such a statement.
const sim = @import("sim");
const value = @import("value");
const copy_fixtures = @import("copy_fixtures.zig");
const fixtures = @import("fixtures.zig");
const limits = @import("limits.zig");
const Answer = sim.Answer;
const Column = sim.script.Column;
const Expected = fixtures.Expected;
const Scenario = fixtures.Scenario;
const alone = fixtures.alone;
const declared = fixtures.declared;

const Mood = enum {
    sad,
    ok,
    pub const postgres_type = "mood";
};

/// A type for each statement, because each has a query of its own for the names.
fn Address(comptime name: []const u8) type {
    return struct {
        street: []const u8,
        feeling: ?Mood,
        pub const postgres_type = name;
    };
}

fn Select(comptime name: []const u8) type {
    return value.Statement("SELECT " ++ name ++ " WHERE feeling = $1", struct { feeling: Mood }, struct { feelings: ?value.Array(Mood), address: Address(name) });
}

const SelectAddress = Select("address");
/// In the database, its attributes have their names in the other order.
const SelectChanged = Select("changed_address");
/// In the database, one of its attributes has another type.
const SelectRetyped = Select("retyped_address");
/// In the database, it has one attribute less, and one more.
const SelectShorter = Select("shorter_address");
const SelectLonger = Select("longer_address");
/// The server says that the query with the names has a parameter.
const SelectAsking = Select("asking_address");
const SelectMissing = Select("missing_address");
/// The column of the statement has another type than the one of the name.
const SelectOther = Select("other_address");
pub const LoadMoods = value.Load("moods", struct { id: i64, name: ?Mood });
const LoadOther = value.Load("other_moods", struct { id: i64, name: ?Mood });

/// In the order of the last places of `fixtures.Declared`.
pub const statements = [_]value.Description{ SelectAddress.description, SelectChanged.description, SelectRetyped.description, SelectShorter.description, SelectLonger.description, SelectAsking.description, SelectMissing.description, SelectOther.description };

const int8_id: u32 = 20;
const text_id: u32 = 25;
const mood_id: u32 = 24_756;
const mood_array_id: u32 = mood_id - 1;
const address_id: u32 = 24_766;
const other_id: u32 = 24_800;

const street: Column = .{ .name = "street", .type_id = text_id };
const feeling: Column = .{ .name = "feeling", .type_id = mood_id };
const first_names = [_]Column{ .{ .name = "mood", .type_id = mood_id }, .{ .name = "mood", .type_id = mood_array_id }, .{ .name = "address", .type_id = address_id } };
const names = first_names ++ [_]Column{ street, feeling };
const changed_names = first_names ++ [_]Column{ .{ .name = "feeling", .type_id = text_id }, .{ .name = "street", .type_id = mood_id } };
const retyped_names = first_names ++ [_]Column{ street, .{ .name = "feeling", .type_id = text_id } };
const shorter_names = first_names ++ [_]Column{street};
const longer_names = names ++ [_]Column{.{ .name = "number", .type_id = int8_id }};
const columns = [_]Column{ .{ .name = "feelings", .type_id = mood_array_id }, .{ .name = "address", .type_id = address_id } };
const other_columns = [_]Column{ columns[0], .{ .name = "address", .type_id = other_id } };
const address = "\x00\x00\x00\x02\x00\x00\x00\x19\x00\x00\x00\x01a\x00\x00\x60\xb4\x00\x00\x00\x02ok";
const load_columns = [_]Column{ .{ .name = "id", .type_id = int8_id }, .{ .name = "name", .type_id = mood_id } };
const other_load_columns = [_]Column{ load_columns[0], .{ .name = "name", .type_id = other_id } };

fn select(comptime S: type, comptime own_columns: []const Column) Answer {
    return .{ .sql = S.description.sql, .parameter_type_ids = &.{mood_id}, .columns = own_columns, .rows = &.{&.{ null, address }}, .tag = "SELECT 1" };
}

pub const answers = [_]Answer{
    .{ .sql = SelectAddress.description.names_sql, .columns = &names },
    select(SelectAddress, &columns),
    .{ .sql = SelectChanged.description.names_sql, .columns = &changed_names },
    select(SelectChanged, &columns),
    .{ .sql = SelectRetyped.description.names_sql, .columns = &retyped_names },
    select(SelectRetyped, &columns),
    .{ .sql = SelectShorter.description.names_sql, .columns = &shorter_names },
    select(SelectShorter, &columns),
    .{ .sql = SelectLonger.description.names_sql, .columns = &longer_names },
    select(SelectLonger, &columns),
    .{ .sql = SelectAsking.description.names_sql, .parameter_type_ids = &.{mood_id}, .columns = &names },
    select(SelectAsking, &columns),
    .{ .sql = SelectMissing.description.names_sql, .failure = .{ .stage = .parse, .report = .{ .code = "42704", .message = "type \"missing_address\" does not exist" } } },
    select(SelectMissing, &columns),
    .{ .sql = SelectOther.description.names_sql, .columns = &names },
    select(SelectOther, &other_columns),
    .{ .sql = LoadMoods.check.names_sql, .columns = first_names[0..1] },
    .{ .sql = LoadMoods.check.sql, .columns = &load_columns },
    .{ .sql = LoadMoods.sql, .copy = .from_client, .columns = &load_columns, .writes = true },
    .{ .sql = LoadOther.check.sql, .columns = &other_load_columns },
    .{ .sql = LoadOther.sql, .copy = .from_client, .columns = &other_load_columns, .writes = true },
};

const selected: Expected = .{ .outcome = .committed, .rows = 1, .rows_seen = 1 };
const mismatched: Expected = .{ .cause = .type_mismatch, .outcome = .not_committed };
const missing: Expected = .{ .cause = .server, .outcome = .not_committed, .sqlstate = .undefined_object };
const inserted = fixtures.inserted;
/// One of each statement in the batch, and two of the one that selects items.
const batch_rows: u64 = 5;
const insert_b = alone(&.{declared(.insert_b)});
const rows = [_]copy_fixtures.Row{ .{ .id = 1, .name = "ok" }, .{ .id = 1, .name = null } };

pub const scenarios = [_]Scenario{
    .{
        .name = "a statement with types that the database made, at its first use and at its second",
        .requests = &.{ alone(&.{declared(.select_address)}), alone(&.{declared(.select_address)}), insert_b },
        .output_bytes_least = limits.named_statement_bytes_max,
        .expected = &.{ selected, selected, inserted },
    },
    .{
        .name = "statements whose types in the database are not those of the program",
        .requests = &.{ alone(&.{declared(.select_changed_address)}), alone(&.{declared(.select_changed_address)}), alone(&.{declared(.select_retyped_address)}), alone(&.{declared(.select_other_address)}), insert_b },
        .output_bytes_least = limits.named_statement_bytes_max,
        .expected = &.{ mismatched, mismatched, mismatched, mismatched, inserted },
    },
    .{
        .name = "statements for whose names the server says less or more than there is",
        .requests = &.{ alone(&.{declared(.select_shorter_address)}), alone(&.{declared(.select_longer_address)}), alone(&.{declared(.select_asking_address)}), insert_b },
        .output_bytes_least = limits.named_statement_bytes_max,
        .expected = &.{ mismatched, mismatched, mismatched, inserted },
    },
    .{
        .name = "a statement with a type that the database does not have asks again at its next use",
        .requests = &.{ alone(&.{declared(.select_missing_address)}), alone(&.{declared(.select_missing_address)}), insert_b },
        .output_bytes_least = limits.named_statement_bytes_max,
        .expected = &.{ missing, missing, inserted },
    },
    .{
        .name = "a batch with and without such types",
        .requests = &.{ alone(&.{ declared(.insert_a), declared(.select_address), declared(.select_items), declared(.select_address) }), insert_b },
        .output_bytes_least = limits.named_statement_bytes_max,
        .expected = &.{ .{ .outcome = .committed, .rows = batch_rows, .rows_seen = batch_rows - 1 }, inserted },
    },
    .{
        .name = "a batch where only the statement in the middle has other types",
        .requests = &.{ alone(&.{ declared(.select_address), declared(.select_changed_address), declared(.insert_a) }), alone(&.{declared(.select_address)}), insert_b },
        .output_bytes_least = limits.named_statement_bytes_max,
        .expected = &.{ mismatched, selected, inserted },
    },
    .{
        .name = "a load of such a type, and one whose column has another type",
        .requests = &.{ alone(&.{copy_fixtures.load(LoadMoods)}), alone(&.{copy_fixtures.load(LoadOther)}), insert_b },
        .given = &.{.{ .request = 0, .rows = &rows }},
        .output_bytes_least = limits.named_statement_bytes_max,
        .expected = &.{ .{ .outcome = .committed, .rows = rows.len }, mismatched, inserted },
    },
};
