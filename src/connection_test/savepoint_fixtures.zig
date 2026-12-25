//! The scenarios of a transaction with transactions inside it, which are savepoints (docs/design.md §6, rule 17).
const connection = @import("connection");
const core = @import("core");
const sim = @import("sim");
const copy_fixtures = @import("copy_fixtures.zig");
const fixtures = @import("fixtures.zig");
const Expected = fixtures.Expected;
const Part = connection.Part;
const Request = connection.Request;

const first = "SAVEPOINT trompa_1";
const second = "SAVEPOINT trompa_2";
const both = [_][]const u8{ first, second };
/// The server refuses it, as when it has no memory for one more.
const refused = "SAVEPOINT refused";
const release_first = fixtures.dynamic("RELEASE SAVEPOINT trompa_1");
const release_second = fixtures.dynamic("RELEASE SAVEPOINT trompa_2");

pub const answers = [_]sim.script.Answer{
    .{ .sql = refused, .failure = .{ .stage = .execute, .report = .{ .code = "53200", .message = "out of memory" } } },
};

/// The statements of a transaction, behind what starts the transactions around them.
fn inside(comptime begin: ?[]const u8, comptime savepoints: []const []const u8, comptime parts: []const Part) Request {
    var request = fixtures.bundle(begin, parts);
    request.savepoints = savepoints;
    return request;
}

fn back_to(comptime name: []const u8) Request {
    return .{ .kind = .rollback_to, .is_in_transaction = true, .script = "ROLLBACK TO SAVEPOINT " ++ name ++ ";RELEASE SAVEPOINT " ++ name };
}

const back_to_first = back_to("trompa_1");
const back_to_second = back_to("trompa_2");
const insert_a = fixtures.declared(.insert_a);
const insert_b = fixtures.declared(.insert_b);
const insert_twice = fixtures.declared(.insert_twice);
const other_columns = fixtures.declared(.other_columns);

const ran_one: Expected = .{ .outcome = .in_transaction, .parts = &.{null} };
const ran_two: Expected = .{ .outcome = .in_transaction, .parts = &.{ null, null } };

/// The first statement ran, and the second one broke a constraint.
const violated_behind_one: Expected = .{ .cause = .server, .outcome = .not_committed, .sqlstate = .unique_violation, .parts = &.{null}, .part = 1 };

pub const scenarios = [_]fixtures.Scenario{
    .{
        .name = "a transaction inside another one that is kept, and one that is not",
        .requests = &.{ inside("BEGIN", &.{first}, &.{ insert_a, release_first }), inside(null, &.{first}, &.{insert_b}), back_to_first, fixtures.commit },
        .expected = &.{ ran_two, ran_one, fixtures.not_committed, fixtures.committed },
    },
    .{
        .name = "a statement fails inside, and the transaction goes on",
        .requests = &.{ inside("BEGIN", &.{first}, &.{ insert_b, insert_twice, release_first }), back_to_first, fixtures.bundle(null, &.{insert_a}), fixtures.commit },
        .expected = &.{ violated_behind_one, fixtures.not_committed, ran_one, fixtures.committed },
    },
    .{
        .name = "a statement inside has a wrong type, and the transaction goes on",
        .requests = &.{ inside("BEGIN", &.{first}, &.{ insert_b, other_columns }), back_to_first, fixtures.bundle(null, &.{insert_a}), fixtures.commit },
        .expected = &.{ .{ .cause = .type_mismatch, .outcome = .not_committed, .part = 1 }, fixtures.not_committed, ran_one, fixtures.committed },
    },
    .{
        .name = "a transaction inside one that is inside another",
        .requests = &.{ inside("BEGIN", &both, &.{ insert_b, insert_twice }), back_to_second, fixtures.bundle(null, &.{ insert_a, release_first }), fixtures.commit },
        .expected = &.{ violated_behind_one, fixtures.not_committed, ran_two, fixtures.committed },
    },
    .{
        .name = "the end of a transaction undoes the one inside that was kept",
        .requests = &.{ inside("BEGIN", &both, &.{ insert_b, release_second }), back_to_first, fixtures.bundle(null, &.{insert_a}), fixtures.commit },
        .expected = &.{ ran_two, fixtures.not_committed, ran_one, fixtures.committed },
    },
    .{
        .name = "a savepoint that fails, and the way back to the one before it",
        .requests = &.{ inside("BEGIN", &.{ first, refused }, &.{insert_b}), back_to_first, fixtures.bundle(null, &.{insert_a}), fixtures.commit },
        .expected = &.{ .{ .cause = .server, .outcome = .not_committed, .sqlstate = .out_of_memory, .begins_left = 1 }, fixtures.not_committed, ran_one, fixtures.committed },
    },
    .{
        .name = "a BEGIN that fails before its savepoints",
        .requests = &.{ inside(fixtures.begin_serializable, &both, &.{insert_b}), fixtures.commit, fixtures.alone(&.{insert_a}) },
        .expected = &.{ .{ .cause = .server, .outcome = .not_committed, .sqlstate = .feature_not_supported, .begins_left = 1 + both.len }, fixtures.void_commit, fixtures.inserted },
    },
    .{
        .name = "the way back to a savepoint that is not there",
        .requests = &.{ fixtures.bundle("BEGIN", &.{insert_b}), back_to_first, fixtures.commit, fixtures.alone(&.{insert_a}) },
        .expected = &.{ ran_one, .{ .cause = .server, .outcome = .not_committed, .sqlstate = core.SqlState.from_text("3B001").? }, fixtures.aborted_unsent, fixtures.inserted },
    },
    .{
        .name = "a load that fails inside a transaction",
        .requests = &.{ fixtures.bundle("BEGIN", &.{insert_b}), .{ .kind = .statements, .is_in_transaction = true, .savepoints = &.{first}, .parts = &.{copy_fixtures.load(copy_fixtures.LoadOthers)} }, back_to_first, fixtures.bundle(null, &.{insert_a}), fixtures.commit },
        .expected = &.{ ran_one, .{ .cause = .type_mismatch, .outcome = .not_committed }, fixtures.not_committed, ran_one, fixtures.committed },
    },
};
