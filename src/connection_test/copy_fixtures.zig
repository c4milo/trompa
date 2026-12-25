//! The scenarios with a COPY that the program asks for as one: what it gives, and what each request comes to.
const std = @import("std");
const assert = std.debug.assert;
const connection = @import("connection");
const sim = @import("sim");
const value = @import("value");
const fixtures = @import("fixtures.zig");
const named_fixtures = @import("named_fixtures.zig");
const Answer = sim.Answer;
const Column = sim.script.Column;
const Expected = fixtures.Expected;
const Part = connection.Part;
const Request = connection.Request;
const Scenario = fixtures.Scenario;

/// What the program gives to one COPY from the client.
pub const Given = struct {
    /// The place of the COPY among the requests of its scenario.
    request: usize,
    rows: []const Row = &.{},
    /// In place of the rows, for a COPY of the program's text.
    bytes: []const u8 = "",
    end: enum {
        finish,
        /// The program stops the COPY in place of the end of its data.
        stop,
        /// The program stops the COPY before the server asks for the data.
        stop_early,
    } = .finish,
};

pub const Row = struct { id: i64, name: ?[]const u8 };
const LoadItems = value.Load("items", Row);
const LoadParts = value.Load("parts", Row);
const LoadGuarded = value.Load("guarded", Row);
pub const LoadOthers = value.Load("others", Row);

/// Puts a row of the load that the request is.
pub fn put(writer: *connection.CopyWriter, request: *const Request, row: *const Row) connection.CopyWriterError!bool {
    const check = request.copy().?.check.?;
    inline for (.{ LoadItems, LoadParts, LoadGuarded, LoadOthers }) |Load| {
        if (check == &Load.check) return writer.put(Load, .{ .id = row.id, .name = row.name });
    }
    const Moods = named_fixtures.LoadMoods;
    assert(check == &Moods.check);
    const Mood = @typeInfo(@FieldType(Moods.Row, "name")).optional.child;
    return writer.put(Moods, .{ .id = row.id, .name = if (row.name) |name| std.meta.stringToEnum(Mood, name).? else null });
}

const int4_id: u32 = 23;
const int8_id: u32 = 20;
const text_id: u32 = 25;
const columns = [_]Column{ .{ .name = "id", .type_id = int8_id }, .{ .name = "name", .type_id = text_id } };
const other_columns = [_]Column{ .{ .name = "id", .type_id = int4_id }, .{ .name = "name", .type_id = text_id } };
const long_row: usize = 512;

const copy_lines = "COPY lines FROM STDIN";
const copy_csv = "COPY lines FROM STDIN (FORMAT csv)";
const copy_lines_out = "COPY lines TO STDOUT";
const copy_long_out = "COPY long TO STDOUT";
const copy_part_out = "COPY part TO STDOUT";
const copy_file = "COPY lines FROM '/tmp/lines'";
/// The lines of the file.
const file_lines: u64 = 2;
const copy_wrong = "COPY wrong FROM STDIN";

const lines_out: []const []const ?[]const u8 = &.{ &.{"1\ta\n"}, &.{"2\tb\n"} };
const long_lines_out: []const []const ?[]const u8 = &.{ &.{"1\ta\n"}, &.{"2" ** long_row}, &.{"3\tc\n"} };

fn violation(text: []const u8, is_at_once: bool) sim.script.DataFailure {
    return .{ .text = text, .is_at_once = is_at_once, .report = .{ .code = "23505", .message = "duplicate key", .constraint = "items_pkey" } };
}

pub const answers = [_]Answer{
    .{ .sql = LoadItems.check.sql, .columns = &columns },
    .{ .sql = LoadItems.sql, .copy = .from_client, .columns = &columns, .writes = true, .data_failures = &.{violation("now", true)} },
    .{ .sql = LoadParts.check.sql, .columns = &columns },
    .{ .sql = LoadParts.sql, .copy = .from_client, .columns = &columns, .writes = true, .data_failures = &.{violation("late", false)} },
    .{ .sql = LoadGuarded.check.sql, .columns = &columns },
    .{ .sql = LoadGuarded.sql, .copy = .from_client, .columns = &columns, .writes = true, .failure = .{ .stage = .before_data, .report = .{ .code = "P0001", .message = "no" } } },
    .{ .sql = LoadOthers.check.sql, .columns = &other_columns },
    .{ .sql = LoadOthers.sql, .copy = .from_client, .columns = &other_columns, .writes = true },
    .{ .sql = copy_lines, .copy = .from_client, .columns = &columns, .writes = true },
    .{ .sql = copy_csv, .copy = .from_client, .columns = &columns, .writes = true, .data_failures = &.{violation("now", true)} },
    .{ .sql = copy_lines_out, .copy = .to_client, .columns = &columns, .rows = lines_out, .tag = "COPY 2" },
    .{ .sql = copy_long_out, .copy = .to_client, .columns = &columns, .rows = long_lines_out, .tag = "COPY 3" },
    .{ .sql = copy_part_out, .copy = .to_client, .columns = &columns, .rows = &.{&.{"1\ta\n"}}, .failure = .{ .stage = .after_rows, .report = .{ .code = "22012", .message = "division by zero" } } },
    .{ .sql = copy_file, .tag = "COPY 2", .writes = true },
    .{ .sql = copy_wrong, .failure = .{ .stage = .parse, .report = .{ .code = "42P01", .message = "relation \"wrong\" does not exist" } } },
};

pub fn load(comptime Load: type) Part {
    return .{ .statement = .{ .copy = .{ .sql = Load.sql, .check = &Load.check } } };
}

fn stream(comptime sql: []const u8) Part {
    return .{ .statement = .{ .copy = .{ .sql = sql } } };
}

const insert_b = fixtures.alone(&.{fixtures.declared(.insert_b)});
const insert_a = fixtures.alone(&.{fixtures.declared(.insert_a)});
const inserted = fixtures.inserted;
const first: Row = .{ .id = 1, .name = "one" };
const second: Row = .{ .id = first.id + 1, .name = null };
const three_rows = [_]Row{ first, second, .{ .id = second.id + 1, .name = "three" } };
/// More than one message of the data can hold.
const many_rows_count: usize = 16;
const rows_per_null: usize = 4;
const many_rows = rows: {
    var rows: [many_rows_count]Row = undefined;
    for (&rows, 1..) |*row, id| row.* = .{ .id = id, .name = if (id % rows_per_null == 0) null else "a name" };
    break :rows rows;
};
const loaded: Expected = .{ .outcome = .committed, .rows = three_rows.len };
const loaded_in_transaction: Expected = .{ .outcome = .in_transaction, .rows = three_rows.len };
const violated: Expected = .{ .cause = .server, .outcome = .not_committed, .sqlstate = .unique_violation };
/// The server says so when the client refuses to send the data.
const stopped: Expected = .{ .cause = .server, .outcome = .not_committed, .sqlstate = .query_canceled };

pub const scenarios = [_]Scenario{
    .{
        .name = "a load, and one after it",
        .requests = &.{ fixtures.alone(&.{load(LoadItems)}), fixtures.alone(&.{load(LoadParts)}), insert_b },
        .given = &.{ .{ .request = 0, .rows = &three_rows }, .{ .request = 1, .rows = &three_rows } },
        .expected = &.{ loaded, loaded, inserted },
    },
    .{
        .name = "a load of many rows",
        .requests = &.{ fixtures.alone(&.{load(LoadItems)}), insert_b },
        .given = &.{.{ .request = 0, .rows = &many_rows }},
        .expected = &.{ .{ .outcome = .committed, .rows = many_rows.len }, inserted },
    },
    .{
        .name = "a load whose types are not those of the program",
        .requests = &.{ fixtures.alone(&.{load(LoadOthers)}), insert_b },
        .expected = &.{ .{ .cause = .type_mismatch, .outcome = .not_committed }, inserted },
    },
    .{
        .name = "a load that a trigger refuses before its first row",
        .requests = &.{ fixtures.alone(&.{load(LoadGuarded)}), insert_b },
        .given = &.{.{ .request = 0, .rows = &three_rows }},
        .expected = &.{ .{ .cause = .server, .outcome = .not_committed, .sqlstate = .raise_exception }, inserted },
    },
    .{
        .name = "a load with a row that fails at once, and with one that fails at the end",
        .requests = &.{ fixtures.alone(&.{load(LoadItems)}), fixtures.alone(&.{load(LoadParts)}), insert_b },
        .given = &.{ .{ .request = 0, .rows = &.{ .{ .id = 1, .name = "now" }, second } }, .{ .request = 1, .rows = &.{.{ .id = 1, .name = "late" }} } },
        .expected = &.{ violated, violated, inserted },
    },
    .{
        .name = "a load that the program stops, in the middle and before the server asks",
        .requests = &.{ fixtures.alone(&.{load(LoadItems)}), fixtures.alone(&.{load(LoadParts)}), insert_b },
        .given = &.{ .{ .request = 0, .rows = &three_rows, .end = .stop }, .{ .request = 1, .end = .stop_early } },
        .expected = &.{ stopped, stopped, inserted },
    },
    .{
        .name = "a transaction with a load",
        .requests = &.{ fixtures.begins(&.{load(LoadItems)}), fixtures.within(&.{fixtures.declared(.insert_b)}), fixtures.commit },
        .given = &.{.{ .request = 0, .rows = &three_rows }},
        .expected = &.{ loaded_in_transaction, fixtures.inserted_in_transaction, fixtures.committed },
    },
    .{
        .name = "a transaction with a load that fails",
        .requests = &.{ fixtures.begins(&.{fixtures.declared(.insert_b)}), fixtures.within(&.{load(LoadOthers)}), fixtures.commit, insert_a },
        .expected = &.{ fixtures.inserted_in_transaction, .{ .cause = .type_mismatch, .outcome = .not_committed }, fixtures.aborted_unsent, inserted },
    },
    .{
        .name = "a COPY of text from the program, whole and with a line that fails",
        .requests = &.{ fixtures.alone(&.{stream(copy_lines)}), fixtures.alone(&.{stream(copy_csv)}), insert_b },
        .given = &.{ .{ .request = 0, .bytes = "1\ta\n2\tb\n3\tc\n" }, .{ .request = 1, .bytes = "1,now\n2,b\n" } },
        .expected = &.{ loaded, violated, inserted },
    },
    .{
        .name = "a COPY of text to the program, whole and with an error in the middle",
        .requests = &.{ fixtures.alone(&.{stream(copy_lines_out)}), fixtures.alone(&.{stream(copy_part_out)}), insert_b },
        .expected = &.{ .{ .outcome = .committed, .rows = lines_out.len, .rows_seen = lines_out.len }, .{ .cause = .server, .outcome = .not_committed, .rows_seen = 1, .sqlstate = .division_by_zero }, inserted },
    },
    .{
        .name = "a COPY to the program with a line that is too long",
        .requests = &.{ fixtures.alone(&.{stream(copy_long_out)}), insert_b },
        .expected = &.{ .{ .cause = .row_too_large, .outcome = .committed, .rows = long_lines_out.len, .rows_seen = 1 }, inserted },
    },
    .{
        .name = "a COPY of a file of the server, and one of a table that is not there",
        .requests = &.{ fixtures.alone(&.{stream(copy_file)}), fixtures.alone(&.{stream(copy_wrong)}), insert_b },
        .expected = &.{ .{ .outcome = .committed, .rows = file_lines }, .{ .cause = .server, .outcome = .not_committed, .sqlstate = .undefined_table }, inserted },
    },
    .{
        .name = "a transaction whose BEGIN fails before its load",
        .requests = &.{ .{ .kind = .statements, .is_in_transaction = true, .begin = fixtures.begin_serializable, .parts = &.{load(LoadItems)} }, fixtures.commit, insert_a },
        .given = &.{.{ .request = 0, .rows = &three_rows }},
        .expected = &.{ fixtures.refused_begin, fixtures.void_commit, inserted },
    },
};
