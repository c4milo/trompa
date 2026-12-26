//! The scenarios that the tests of a connection run: a script of the server, the requests of a program, and what each
//! request comes to when the connection does not end.
const std = @import("std");
const connection = @import("connection");
const core = @import("core");
const sim = @import("sim");
const value = @import("value");
const copy_fixtures = @import("copy_fixtures.zig");
const named_fixtures = @import("named_fixtures.zig");
const savepoint_fixtures = @import("savepoint_fixtures.zig");
const Answer = sim.Answer;
const Part = connection.Part;
const Request = connection.Request;

pub const Expected = struct {
    cause: ?core.Cause = null,
    outcome: core.Outcome,
    /// What `Ended.rows` says.
    rows: u64 = 0,
    /// The rows that the program got.
    rows_seen: u64 = 0,
    /// Why each statement of a bundle failed that had an end of its own.
    parts: []const ?core.Cause = &.{},
    /// How many of them ended with a warning.
    parts_warned: usize = 0,
    /// The statement of a bundle that `cause` is about.
    part: u8 = 0,
    /// How many of BEGIN and of the savepoints did not run.
    begins_left: u8 = 0,
    sqlstate: ?core.SqlState = null,
    warning: ?core.SqlState = null,
};

pub const Scenario = struct {
    name: []const u8,
    requests: []const Request,
    expected: []const Expected,
    /// Whether the test cancels each wait of the server, or lets the time pass.
    cancels: bool = false,
    is_session_lost: bool = false,
    /// The data of each COPY from the client.
    given: []const copy_fixtures.Given = &.{},
    /// What an output must hold for the longest statement, when that is more than for the other scenarios.
    output_bytes_least: usize = 0,

    /// Whether the program asks for a COPY as one.
    pub fn is_copy(self: *const Scenario) bool {
        for (self.requests) |*request| {
            if (request.copy() != null) return true;
        }
        return false;
    }
};

const minute_ns: u64 = 60_000_000_000;
const int4_id: u32 = 23;
const int8_id: u32 = 20;
const text_id: u32 = 25;

const Item = struct { id: i64, name: ?[]const u8 };

/// The statements that the program declares. `Declared` names their places.
pub const statements = own_statements ++ named_fixtures.statements;

const own_statements = [_]value.Description{
    value.Statement("INSERT a", struct { id: i64 }, struct {}).description,
    value.Statement("INSERT b", struct {}, struct {}).description,
    value.Statement("INSERT c", struct {}, struct {}).description,
    value.Statement("SELECT items", struct { least: i64 }, Item).description,
    value.Statement("INSERT later", struct {}, struct {}).description,
    value.Statement("INSERT twice", struct {}, struct {}).description,
    value.Statement("INSERT and stop", struct {}, struct {}).description,
    value.Statement("SELECT other columns", struct {}, struct { id: i64 }).description,
    value.Statement("INSERT other parameters", struct { id: i64 }, struct {}).description,
    value.Statement("SELECT sleep", struct {}, struct {}).description,
    value.Statement("SELECT long", struct {}, struct { text: []const u8 }).description,
    value.Statement("SELECT part", struct {}, struct { id: i64 }).description,
    value.Statement("INSERT d", struct {}, struct {}).description,
    value.Statement("SELECT changed", struct {}, struct {}).description,
    value.Statement("SELECT more than it says", struct {}, struct { id: i64 }).description,
    value.Statement("SELECT less than it says", struct {}, Item).description,
};
/// The place of each statement in `statements`.
pub const Declared = enum(u8) {
    insert_a,
    insert_b,
    insert_c,
    select_items,
    insert_later,
    insert_twice,
    insert_and_stop,
    other_columns,
    other_parameters,
    sleep,
    select_long,
    select_part,
    insert_d,
    select_changed,
    select_more,
    select_less,
    select_address,
    select_changed_address,
    select_retyped_address,
    select_shorter_address,
    select_longer_address,
    select_asking_address,
    select_missing_address,
    select_other_address,
};

const one = "\x00\x00\x00\x00\x00\x00\x00\x01";
const two = "\x00\x00\x00\x00\x00\x00\x00\x02";
const parameter_one: connection.Parameters = .{ .count = 1, .bytes = "\x00\x00\x00\x08" ++ one };
const id_column: sim.script.Column = .{ .name = "id", .type_id = int8_id };
const name_column: sim.script.Column = .{ .name = "name", .type_id = text_id };

fn unique_violation(stage: sim.script.Stage) sim.script.Failure {
    return .{ .stage = stage, .report = .{ .code = "23505", .message = "duplicate key", .constraint = "item_pkey" } };
}

const insert_long = "INSERT f INTO a_table_with_a_longer_name";

pub const answers = statement_answers ++ copy_fixtures.answers ++ named_fixtures.answers ++ savepoint_fixtures.answers;

/// What a session that listens learns of `notify`. The simulated server gives this number to its first session.
pub const notification: connection.Notification = .{ .process_id = (sim.server.Options{}).process_id, .channel = "changes", .payload = "item 1" };
pub const notify = "NOTIFY changes, 'item 1'";

const statement_answers = [_]Answer{
    .{ .sql = notify, .tag = "NOTIFY", .notifies = .{ .channel = notification.channel, .payload = notification.payload } },
    .{ .sql = "INSERT a", .parameter_type_ids = &.{int8_id}, .parameters = parameter_one.bytes, .tag = "INSERT 0 1", .writes = true },
    .{ .sql = "INSERT b", .tag = "INSERT 0 1", .writes = true },
    .{ .sql = "INSERT c", .tag = "INSERT 0 1", .writes = true, .standby_ns = minute_ns },
    .{ .sql = "INSERT d", .tag = "INSERT 0 1", .writes = true, .standby_ns = minute_ns },
    .{ .sql = insert_long, .tag = "INSERT 0 1", .writes = true },
    .{ .sql = "INSERT e", .tag = "INSERT 0 1", .writes = true },
    .{
        .sql = "SELECT items",
        .parameter_type_ids = &.{int8_id},
        .columns = &.{ id_column, name_column },
        .rows = &.{ &.{ one, "one" }, &.{ two, null } },
        .tag = "SELECT 2",
    },
    .{ .sql = "INSERT later", .tag = "INSERT 0 1", .writes = true, .failure = unique_violation(.commit) },
    .{ .sql = "INSERT twice", .failure = unique_violation(.execute) },
    .{
        .sql = "INSERT and stop",
        .tag = "INSERT 0 1",
        .writes = true,
        .failure = .{ .stage = .committed, .report = .{ .severity = .fatal, .code = "57P01", .message = "the server stops" } },
    },
    .{ .sql = "SELECT other columns", .columns = &.{.{ .name = "id", .type_id = int4_id }}, .rows = &.{&.{"\x00\x00\x00\x01"}}, .tag = "SELECT 1", .writes = true },
    .{ .sql = "INSERT other parameters", .parameter_type_ids = &.{int4_id}, .tag = "INSERT 0 1", .writes = true },
    .{ .sql = "SELECT sleep", .tag = "SELECT 0", .delay_ns = minute_ns },
    .{ .sql = "SELECT long", .columns = &.{.{ .name = "text", .type_id = text_id }}, .rows = &.{ &.{"short"}, &.{"long" ** 512}, &.{"short"} }, .tag = "SELECT 3" },
    .{
        .sql = "SELECT part",
        .columns = &.{id_column},
        .rows = &.{ &.{one}, &.{two} },
        .failure = .{ .stage = .after_rows, .report = .{ .code = "22012", .message = "division by zero" } },
    },
    .{ .sql = "SELECT changed", .failure = .{ .stage = .execute, .report = .{ .code = "0A000", .message = "cached plan must not change result type" } } },
    .{ .sql = "SELECT more than it says", .columns = &.{id_column}, .rows = &.{ &.{one}, &.{ one, two } }, .tag = "SELECT 2" },
    .{ .sql = "SELECT less than it says", .columns = &.{ id_column, name_column }, .rows = &.{ &.{ one, "one" }, &.{two} }, .tag = "SELECT 2" },
    .{ .sql = "PREPARE TRANSACTION 'a'", .tag = "PREPARE TRANSACTION" },
    .{ .sql = "COPY in", .copy = .from_client },
    .{ .sql = "COPY out", .copy = .to_client, .rows = &.{ &.{"1\n"}, &.{"long" ** 512} }, .tag = "COPY 2", .writes = true },
    .{ .sql = begin_serializable, .failure = .{ .stage = .execute, .report = .{ .code = "0A000", .message = "cannot use serializable mode in a hot standby" } } },
    .{ .sql = "SELECT position", .columns = &.{id_column}, .tag = "SELECT 1", .gives_position = true },
    .{ .sql = "INSERT warned", .tag = "INSERT 0 1", .writes = true, .warning = .{ .severity = .warning, .code = "01000", .message = "careful" } },
};

/// A standby refuses it.
pub const begin_serializable = "BEGIN ISOLATION LEVEL SERIALIZABLE";

pub fn declared(comptime statement: Declared) Part {
    const index = @intFromEnum(statement);
    const has_parameter = statements[index].parameters.len > 0;
    return .{ .statement = .{ .declared = index }, .parameters = if (has_parameter) parameter_one else .{} };
}

pub fn dynamic(comptime sql: []const u8) Part {
    return .{ .statement = .{ .dynamic = .{ .sql = sql, .type_ids = &.{} } } };
}

pub fn alone(comptime parts: []const Part) Request {
    return .{ .kind = .statements, .parts = parts };
}

pub fn begins(comptime parts: []const Part) Request {
    return .{ .kind = .statements, .is_in_transaction = true, .begin = "BEGIN", .parts = parts };
}

pub fn within(comptime parts: []const Part) Request {
    return .{ .kind = .statements, .is_in_transaction = true, .parts = parts };
}

/// The statements of a transaction that go out together, and have an end each.
pub fn bundle(comptime begin: ?[]const u8, comptime parts: []const Part) Request {
    return .{ .kind = .statements, .is_in_transaction = true, .is_bundle = true, .begin = begin, .parts = parts };
}

pub fn script(comptime sql: []const u8) Request {
    return .{ .kind = .script, .script = sql };
}

pub const commit: Request = .{ .kind = .commit, .is_in_transaction = true };
const rollback: Request = .{ .kind = .rollback, .is_in_transaction = true };
const probe: Request = .{ .kind = .probe };
pub const position: Request = .{ .kind = .statements, .reads_position = true, .parts = &.{dynamic("SELECT position")} };

pub const inserted: Expected = .{ .outcome = .committed, .rows = 1 };
const selected: Expected = .{ .outcome = .committed, .rows = 2, .rows_seen = 2 };
pub const inserted_in_transaction: Expected = .{ .outcome = .in_transaction, .rows = 1 };
pub const committed: Expected = .{ .outcome = .committed };
pub const not_committed: Expected = .{ .outcome = .not_committed };
pub const positioned: Expected = .{ .outcome = .committed, .rows = 1, .rows_seen = 1 };
const selected_in_transaction: Expected = .{ .outcome = .in_transaction, .rows = 2, .rows_seen = 2 };
const mismatched: Expected = .{ .cause = .type_mismatch, .outcome = .not_committed };
const violated: Expected = .{ .cause = .server, .outcome = .not_committed, .sqlstate = .unique_violation };
const violated_later: Expected = .{ .cause = .server, .outcome = .not_committed, .rows = 1, .sqlstate = .unique_violation };
/// The connection did not send it, or sent a rollback for it.
pub const aborted_unsent: Expected = .{ .cause = .transaction_aborted, .outcome = .not_committed };
pub const refused_begin: Expected = .{ .cause = .server, .outcome = .not_committed, .sqlstate = .feature_not_supported, .begins_left = 1 };
/// The server warns when it has no transaction.
pub const void_commit: Expected = .{ .cause = .transaction_aborted, .outcome = .not_committed, .warning = core.SqlState.from_text("25P01").? };
const aborted: Expected = .{ .cause = .transaction_aborted, .outcome = .not_committed, .sqlstate = .in_failed_sql_transaction };

pub const scenarios = statement_scenarios ++ copy_fixtures.scenarios ++ named_fixtures.scenarios ++ savepoint_fixtures.scenarios;

const statement_scenarios = [_]Scenario{
    .{
        .name = "a statement, at its first use and at its second",
        .requests = &.{ alone(&.{declared(.select_items)}), alone(&.{declared(.select_items)}), alone(&.{declared(.insert_a)}) },
        .expected = &.{ selected, selected, inserted },
    },
    .{
        .name = "a statement that fails, and the one after it",
        .requests = &.{ alone(&.{declared(.insert_twice)}), alone(&.{declared(.insert_b)}) },
        .expected = &.{ violated, inserted },
    },
    .{
        .name = "a statement whose check fails at the commit",
        .requests = &.{ alone(&.{declared(.insert_later)}), alone(&.{declared(.insert_b)}) },
        .expected = &.{ violated_later, inserted },
    },
    .{
        .name = "a statement that fails after its rows",
        .requests = &.{alone(&.{declared(.select_part)})},
        .expected = &.{.{ .cause = .server, .outcome = .not_committed, .rows_seen = 2, .sqlstate = .division_by_zero }},
    },
    .{
        .name = "statements whose types are not those of the program",
        .requests = &.{ alone(&.{declared(.other_columns)}), alone(&.{declared(.other_columns)}), alone(&.{declared(.other_parameters)}), alone(&.{declared(.insert_b)}) },
        .expected = &.{ mismatched, mismatched, mismatched, inserted },
    },
    .{
        .name = "a batch",
        .requests = &.{alone(&.{ declared(.insert_a), declared(.select_items), declared(.insert_b) })},
        .expected = &.{.{ .outcome = .committed, .rows = 4, .rows_seen = 2 }},
    },
    .{
        .name = "a batch that fails in the middle",
        .requests = &.{ alone(&.{ declared(.insert_a), declared(.insert_twice), declared(.insert_b) }), alone(&.{declared(.select_items)}) },
        .expected = &.{ .{ .cause = .server, .outcome = .not_committed, .rows = 1, .sqlstate = .unique_violation }, selected },
    },
    .{
        .name = "a transaction that commits",
        .requests = &.{ begins(&.{declared(.insert_a)}), within(&.{declared(.select_items)}), within(&.{declared(.insert_b)}), commit },
        .expected = &.{ inserted_in_transaction, selected_in_transaction, inserted_in_transaction, committed },
    },
    .{
        .name = "a transaction that runs a statement twice",
        .requests = &.{ begins(&.{declared(.select_items)}), within(&.{declared(.select_items)}), commit },
        .expected = &.{ selected_in_transaction, selected_in_transaction, committed },
    },
    .{
        .name = "a transaction that rolls back, and one after it",
        .requests = &.{ begins(&.{declared(.insert_a)}), rollback, begins(&.{declared(.insert_b)}), commit },
        .expected = &.{ inserted_in_transaction, not_committed, inserted_in_transaction, committed },
    },
    .{
        .name = "a transaction whose first statement fails",
        .requests = &.{ begins(&.{declared(.insert_twice)}), within(&.{declared(.insert_b)}), commit, alone(&.{declared(.insert_a)}) },
        .expected = &.{ violated, aborted, aborted_unsent, inserted },
    },
    .{
        .name = "a transaction with a statement that did not run does not commit",
        .requests = &.{ begins(&.{declared(.insert_b)}), within(&.{declared(.other_columns)}), within(&.{declared(.insert_d)}), commit, alone(&.{declared(.insert_a)}) },
        .expected = &.{ inserted_in_transaction, mismatched, aborted_unsent, aborted_unsent, inserted },
    },
    .{
        .name = "a bundle, whose statements end one by one",
        .requests = &.{ bundle("BEGIN", &.{ dynamic("INSERT warned"), declared(.select_items), declared(.select_long) }), bundle(null, &.{declared(.insert_a)}), commit },
        .expected = &.{ .{ .outcome = .in_transaction, .rows_seen = 3, .parts = &.{ null, null, .row_too_large }, .parts_warned = 1 }, .{ .outcome = .in_transaction, .parts = &.{null} }, committed },
    },
    .{
        .name = "a bundle whose second statement fails",
        .requests = &.{ bundle("BEGIN", &.{ declared(.insert_b), declared(.insert_twice), declared(.insert_d) }), commit, alone(&.{declared(.insert_a)}) },
        .expected = &.{ .{ .cause = .server, .outcome = .not_committed, .sqlstate = .unique_violation, .parts = &.{null}, .part = 1 }, aborted_unsent, inserted },
    },
    .{
        .name = "a bundle whose second statement has a wrong type",
        .requests = &.{ bundle("BEGIN", &.{ declared(.insert_b), declared(.other_columns), declared(.other_parameters) }), commit, alone(&.{declared(.insert_a)}) },
        .expected = &.{ .{ .cause = .type_mismatch, .outcome = .not_committed, .part = 1 }, aborted_unsent, inserted },
    },
    .{
        .name = "a statement behind a BEGIN that fails does not run",
        // The first transaction prepares each statement, so nothing waits for its types later.
        .requests = &.{ begins(&.{ declared(.insert_b), declared(.select_items) }), rollback, .{ .kind = .statements, .is_in_transaction = true, .begin = begin_serializable, .parts = &.{declared(.select_items)} }, within(&.{declared(.insert_b)}), commit, alone(&.{declared(.insert_a)}) },
        .expected = &.{ .{ .outcome = .in_transaction, .rows = 3, .rows_seen = 2 }, not_committed, refused_begin, aborted_unsent, void_commit, inserted },
    },
    .{
        .name = "a transaction whose BEGIN fails, before the server describes and before it runs",
        .requests = &.{ bundle(begin_serializable, &.{declared(.insert_b)}), commit, begins(&.{declared(.insert_b)}), rollback, bundle(begin_serializable, &.{ declared(.insert_b), declared(.insert_b) }), commit, alone(&.{declared(.insert_a)}) },
        .expected = &.{ refused_begin, void_commit, inserted_in_transaction, not_committed, refused_begin, void_commit, inserted },
    },
    .{
        .name = "a transaction whose check fails at the commit",
        .requests = &.{ begins(&.{ declared(.insert_later), declared(.insert_b) }), commit },
        .expected = &.{ .{ .outcome = .in_transaction, .rows = 2 }, violated },
    },
    .{
        .name = "a commit that waits for a standby, and is canceled there",
        .requests = &.{ alone(&.{declared(.insert_c)}), begins(&.{declared(.insert_d)}), commit },
        .expected = &.{ .{ .outcome = .committed, .rows = 1, .warning = .warning }, inserted_in_transaction, .{ .outcome = .committed, .warning = .warning } },
        .cancels = true,
    },
    .{
        .name = "a statement that is canceled",
        .requests = &.{ alone(&.{declared(.sleep)}), alone(&.{declared(.insert_b)}) },
        .expected = &.{ .{ .cause = .server, .outcome = .not_committed, .sqlstate = .query_canceled }, inserted },
        .cancels = true,
    },
    .{
        .name = "the server stops after the commit",
        .requests = &.{alone(&.{declared(.insert_and_stop)})},
        .expected = &.{.{ .cause = .server, .outcome = .unknown, .rows = 1, .sqlstate = .admin_shutdown }},
        .is_session_lost = true,
    },
    .{
        .name = "a row that is too long",
        .requests = &.{ alone(&.{declared(.select_long)}), alone(&.{declared(.insert_b)}) },
        .expected = &.{ .{ .cause = .row_too_large, .outcome = .committed, .rows = 3, .rows_seen = 1 }, inserted },
    },
    .{
        .name = "SQL that is known only at run time",
        .requests = &.{ alone(&.{dynamic("INSERT b")}), alone(&.{ dynamic("SELECT part"), dynamic("INSERT e") }), alone(&.{dynamic("INSERT warned")}) },
        .expected = &.{
            inserted,
            .{ .cause = .server, .outcome = .not_committed, .rows_seen = 2, .sqlstate = .division_by_zero },
            .{ .outcome = .committed, .rows = 1, .warning = .warning },
        },
    },
    .{
        .name = "a script, and one that fails",
        .requests = &.{ script("INSERT a; SELECT items; INSERT b;"), script("INSERT warned; INSERT twice; INSERT c"), alone(&.{declared(.select_items)}) },
        .expected = &.{ .{ .outcome = .committed, .rows = 4 }, .{ .cause = .server, .outcome = .not_committed, .rows = 1, .sqlstate = .unique_violation, .warning = .warning }, selected },
    },
    .{
        .name = "a script with a transaction of its own",
        .requests = &.{ script("BEGIN; INSERT a; COMMIT"), script("BEGIN; INSERT b; ROLLBACK"), script("BEGIN; INSERT warned; COMMIT; INSERT twice") },
        .expected = &.{
            .{ .outcome = .committed, .rows = 1 },
            .{ .outcome = .unknown, .rows = 1 },
            .{ .cause = .server, .outcome = .unknown, .rows = 1, .sqlstate = .unique_violation, .warning = .warning },
        },
    },
    .{
        .name = "a script that leaves its transaction open",
        .requests = &.{script("BEGIN; INSERT a")},
        .expected = &.{.{ .cause = .transaction_left_open, .outcome = .not_committed, .rows = 1 }},
        .is_session_lost = true,
    },
    .{
        .name = "a script that prepares its transaction",
        .requests = &.{script("INSERT e; PREPARE TRANSACTION 'a'")},
        .expected = &.{.{ .outcome = .unknown, .rows = 1 }},
    },
    .{
        .name = "a statement whose plan changed",
        .requests = &.{ alone(&.{declared(.select_changed)}), alone(&.{declared(.insert_b)}) },
        .expected = &.{ .{ .cause = .server, .outcome = .not_committed, .sqlstate = .feature_not_supported }, inserted },
    },
    .{
        .name = "a row that has more columns than the statement",
        .requests = &.{alone(&.{declared(.select_more)})},
        .expected = &.{.{ .cause = .protocol, .outcome = .unknown, .rows_seen = 1 }},
        .is_session_lost = true,
    },
    .{
        .name = "a row that has fewer columns than the statement",
        .requests = &.{alone(&.{declared(.select_less)})},
        .expected = &.{.{ .cause = .protocol, .outcome = .unknown, .rows_seen = 1 }},
        .is_session_lost = true,
    },
    .{
        .name = "a COPY in each direction, as a statement",
        .requests = &.{ alone(&.{dynamic("COPY in")}), alone(&.{ dynamic("COPY out"), declared(.insert_b) }), alone(&.{declared(.select_items)}) },
        .expected = &.{ .{ .cause = .server, .outcome = .not_committed, .sqlstate = .query_canceled }, .{ .cause = .copy, .outcome = .committed, .rows = 3 }, selected },
    },
    .{
        .name = "a COPY in each direction, in a script",
        .requests = &.{ script("INSERT a; COPY in"), script("COPY out; INSERT b"), alone(&.{declared(.select_items)}) },
        .expected = &.{ .{ .cause = .server, .outcome = .not_committed, .rows = 1, .sqlstate = .query_canceled }, .{ .cause = .copy, .outcome = .committed, .rows = 3 }, selected },
    },
    .{
        .name = "a request that reads the position, before a statement and behind it",
        .requests = &.{ position, alone(&.{declared(.select_items)}), alone(&.{declared(.insert_a)}), position, position, alone(&.{declared(.insert_twice)}), position },
        .expected = &.{ positioned, selected, inserted, positioned, positioned, violated, positioned },
    },
    .{
        .name = "a request that reads the position behind a transaction that commits",
        .requests = &.{ begins(&.{declared(.insert_a)}), within(&.{declared(.insert_b)}), commit, position, position, script("INSERT e") },
        .expected = &.{ inserted_in_transaction, inserted_in_transaction, committed, positioned, positioned, inserted },
    },
    .{
        .name = "a request that reads the position behind a transaction that cannot commit",
        .requests = &.{ begins(&.{declared(.insert_a)}), within(&.{declared(.other_columns)}), commit, position, alone(&.{declared(.insert_b)}) },
        .expected = &.{ inserted_in_transaction, mismatched, aborted_unsent, positioned, inserted },
    },
    .{
        .name = "a probe",
        .requests = &.{ probe, alone(&.{declared(.insert_b)}), probe },
        .expected = &.{ not_committed, inserted, not_committed },
    },
};

/// The server ends the session when a message that is not about the COPY follows it. So what this comes to
/// depends on what went out before the server answered.
pub const copy_before_statement: Scenario = .{
    .name = "a COPY from the client, and a statement behind it",
    .requests = &.{ alone(&.{ dynamic("COPY in"), dynamic(insert_long) }), alone(&.{declared(.insert_a)}) },
    .expected = &.{.{ .cause = .server, .outcome = .not_committed, .sqlstate = .protocol_violation }},
    .is_session_lost = true,
};
