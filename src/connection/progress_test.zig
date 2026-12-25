//! The rows of docs/design.md §6 and §7, one by one: what each message does to a request, and what each end
//! says of its transaction.
const std = @import("std");
const testing = std.testing;
const core = @import("core");
const progress_module = @import("progress.zig");
const End = progress_module.End;
const Parts = progress_module.Parts;
const Progress = progress_module.Progress;
const Received = progress_module.Received;
const Sent = progress_module.Sent;
const Step = progress_module.Step;

const statement: Progress.Options = .{ .kind = .statements, .part_count = 1 };
const statement_in_transaction: Progress.Options = .{ .kind = .statements, .part_count = 1, .is_in_transaction = true };
const commit: Progress.Options = .{ .kind = .commit, .is_in_transaction = true };
const rollback_to: Progress.Options = .{ .kind = .rollback_to, .is_in_transaction = true };
const script: Progress.Options = .{ .kind = .script };
const copy: Progress.Options = .{ .kind = .statements, .part_count = 1, .copy = .stream };
const load: Progress.Options = .{ .kind = .statements, .part_count = 1, .copy = .load };

const with_names: Progress.Options = .{ .kind = .statements, .part_count = 1, .unprepared = bits(&.{0}), .named = bits(&.{0}) };

const done: Received = .{ .complete = .{ .command = .other, .rows = 1 } };
const done_commit: Received = .{ .complete = .{ .command = .commit, .rows = 0 } };
const done_rollback: Received = .{ .complete = .{ .command = .rollback, .rows = 0 } };
const failed: Received = .{ .failure = .other };
const failed_before: Received = .{ .failure = .aborted_transaction };
const idle: Received = .{ .ready = .idle };
const in_transaction: Received = .{ .ready = .in_transaction };
const in_failed: Received = .{ .ready = .failed };

const whole: Sent = .{ .is_whole = true };
const cut: Sent = .{ .is_whole = false };
const with_commit: Sent = .{ .is_whole = true, .is_commit_whole = true };

/// What the server says of the types that a statement names, and then of the statement itself.
const names_answers: usize = 3;
const described = [_]Received{ .close_complete, .parse_complete, .{ .parameters = true }, .{ .columns = true } };

/// A load whose table has the right columns.
const load_begins = [_]Received{ .parse_complete, .{ .parameters = true }, .{ .columns = true }, .parse_complete, .bind_complete };

/// Gives the messages to a request, and returns what the last one does.
fn receive_all(progress: *Progress, messages: []const Received) !Step {
    var last: Step = .go_on;
    for (messages) |message| {
        try testing.expect(last != .ended);
        last = try progress.receive(message);
    }
    return last;
}

test "each end that the server states has its outcome" {
    const Case = struct { options: Progress.Options, messages: []const Received, cause: ?core.Cause = null, outcome: core.Outcome, is_usable: bool = true };
    const cases = [_]Case{
        .{ .options = statement, .messages = &.{ .bind_complete, .row, done, idle }, .outcome = .committed },
        .{ .options = statement, .messages = &.{ failed, idle }, .cause = .server, .outcome = .not_committed },
        // The server says what the statement did, and the commit at the Sync fails.
        .{ .options = statement, .messages = &.{ .bind_complete, done, failed, idle }, .cause = .server, .outcome = .not_committed },
        .{ .options = statement, .messages = &.{ .bind_complete, .long_row, done, idle }, .cause = .row_too_large, .outcome = .committed },
        .{ .options = statement, .messages = &.{ .bind_complete, .copy_out, .copy_data, .copy_done, done, idle }, .cause = .copy, .outcome = .committed },
        .{ .options = copy, .messages = &.{ .parse_complete, .bind_complete, .copy_out, .copy_data, .copy_done, done, idle }, .outcome = .committed },
        .{ .options = copy, .messages = &.{ .parse_complete, .bind_complete, .copy_out, .long_copy_data, .copy_done, done, idle }, .cause = .row_too_large, .outcome = .committed },
        // A COPY of a file of the server has no data.
        .{ .options = copy, .messages = &.{ .parse_complete, .bind_complete, done, idle }, .outcome = .committed },
        .{ .options = statement, .messages = &.{ .bind_complete, done, in_transaction }, .cause = .transaction_left_open, .outcome = .not_committed, .is_usable = false },
        .{ .options = statement_in_transaction, .messages = &.{ .bind_complete, done, in_transaction }, .outcome = .in_transaction },
        .{ .options = statement_in_transaction, .messages = &.{ failed, in_failed }, .cause = .server, .outcome = .not_committed },
        .{ .options = statement_in_transaction, .messages = &.{ failed_before, in_failed }, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .options = statement_in_transaction, .messages = &.{ .bind_complete, done, idle }, .cause = .protocol, .outcome = .unknown, .is_usable = false },
        .{ .options = commit, .messages = &.{ done_commit, idle }, .outcome = .committed },
        .{ .options = commit, .messages = &.{ done_rollback, idle }, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .options = commit, .messages = &.{ failed, idle }, .cause = .server, .outcome = .not_committed },
        .{ .options = .{ .kind = .rollback, .is_in_transaction = true }, .messages = &.{ done_rollback, idle }, .outcome = .not_committed },
        .{ .options = rollback_to, .messages = &.{ done_rollback, done, in_transaction }, .outcome = .not_committed },
        .{ .options = rollback_to, .messages = &.{ failed, in_failed }, .cause = .server, .outcome = .not_committed },
        .{ .options = rollback_to, .messages = &.{ done_rollback, failed, in_failed }, .cause = .server, .outcome = .not_committed },
        // The transaction is gone, and only a state that no request leaves behind says so.
        .{ .options = rollback_to, .messages = &.{ done_rollback, done, idle }, .cause = .protocol, .outcome = .not_committed, .is_usable = false },
        .{ .options = .{ .kind = .probe }, .messages = &.{idle}, .outcome = .not_committed },
        .{ .options = script, .messages = &.{ .{ .columns = true }, .row, done, done, idle }, .outcome = .committed },
        .{ .options = script, .messages = &.{ done, done_commit, failed, idle }, .cause = .server, .outcome = .unknown },
        .{ .options = script, .messages = &.{ done, done_rollback, idle }, .outcome = .unknown },
        .{ .options = script, .messages = &.{ done, failed, in_failed }, .cause = .server, .outcome = .not_committed, .is_usable = false },
        .{ .options = script, .messages = &.{ done_commit, done, in_transaction }, .cause = .transaction_left_open, .outcome = .unknown, .is_usable = false },
    };
    for (&cases, 0..) |*case, index| {
        errdefer std.debug.print("the case is {d}\n", .{index});
        var progress: Progress = .init(&case.options);
        const end = (try receive_all(&progress, case.messages)).ended;
        try testing.expectEqual(case.outcome, end.outcome);
        try testing.expectEqual(case.cause, end.cause);
        try testing.expectEqual(case.is_usable, end.is_session_usable);
    }
}

test "each end of a connection leaves the outcome that the evidence allows" {
    const Case = struct { options: Progress.Options, messages: []const Received, sent: Sent, cause: core.Cause = .connection, outcome: core.Outcome };
    const cases = [_]Case{
        // Without its Sync, the server commits nothing.
        .{ .options = statement, .messages = &.{}, .sent = cut, .outcome = .not_committed },
        .{ .options = statement, .messages = &.{}, .sent = whole, .outcome = .unknown },
        // The result comes before the commit, so it is no evidence.
        .{ .options = statement, .messages = &.{ .bind_complete, done }, .sent = whole, .outcome = .unknown },
        .{ .options = statement, .messages = &.{failed}, .sent = whole, .cause = .server, .outcome = .not_committed },
        .{ .options = statement_in_transaction, .messages = &.{ .bind_complete, done }, .sent = whole, .outcome = .not_committed },
        .{ .options = statement_in_transaction, .messages = &.{ .bind_complete, done }, .sent = with_commit, .outcome = .unknown },
        .{ .options = statement_in_transaction, .messages = &.{failed}, .sent = with_commit, .cause = .server, .outcome = .not_committed },
        .{ .options = commit, .messages = &.{}, .sent = cut, .outcome = .not_committed },
        .{ .options = commit, .messages = &.{}, .sent = whole, .outcome = .unknown },
        // The server commits before it says that the COMMIT is done.
        .{ .options = commit, .messages = &.{done_commit}, .sent = whole, .outcome = .committed },
        .{ .options = commit, .messages = &.{done_rollback}, .sent = whole, .cause = .transaction_aborted, .outcome = .not_committed },
        .{ .options = commit, .messages = &.{failed}, .sent = whole, .cause = .server, .outcome = .not_committed },
        .{ .options = .{ .kind = .rollback, .is_in_transaction = true }, .messages = &.{}, .sent = whole, .outcome = .not_committed },
        .{ .options = rollback_to, .messages = &.{done_rollback}, .sent = whole, .outcome = .not_committed },
        .{ .options = script, .messages = &.{done}, .sent = whole, .outcome = .unknown },
        .{ .options = script, .messages = &.{ done, failed }, .sent = whole, .cause = .server, .outcome = .not_committed },
        .{ .options = script, .messages = &.{ done_commit, failed }, .sent = whole, .cause = .server, .outcome = .unknown },
    };
    for (&cases, 0..) |*case, index| {
        errdefer std.debug.print("the case is {d}\n", .{index});
        var progress: Progress = .init(&case.options);
        _ = try receive_all(&progress, case.messages);
        const end = progress.end_at_loss(.connection, case.sent);
        try testing.expectEqual(case.outcome, end.outcome);
        try testing.expectEqual(case.cause, end.cause);
        try testing.expect(!end.is_session_usable);
    }
}

fn bits(comptime parts: []const usize) Parts {
    var set: Parts = .initEmpty();
    for (parts) |part| set.set(part);
    return set;
}

test "a statement runs only once each one of its batch is described" {
    var progress: Progress = .init(&.{ .kind = .statements, .is_in_transaction = true, .begins = 1, .part_count = 3, .unprepared = bits(&.{ 0, 2 }), .dynamic = bits(&.{1}) });
    try testing.expectEqual(.go_on, try receive_all(&progress, &.{ .parse_complete, .bind_complete, done }));
    try testing.expectEqual(Step{ .prepared = 0 }, try receive_all(&progress, &described));
    try testing.expectEqual(Step{ .prepared = 2 }, try receive_all(&progress, &described));
    try testing.expectEqual(.run, try progress.receive(in_transaction));
    const ran = [_]Received{ .bind_complete, .row, done, .parse_complete, .{ .parameters = true }, .{ .columns = true }, .bind_complete, done, .bind_complete, .empty_query };
    try testing.expectEqual(.go_on, try receive_all(&progress, &ran));
    const end = (try progress.receive(in_transaction)).ended;
    try testing.expectEqual(core.Outcome.in_transaction, end.outcome);
    try testing.expectEqual(2, end.rows);
}

test "an end says which of BEGIN and of the savepoints did not run" {
    const options: Progress.Options = .{ .kind = .statements, .is_in_transaction = true, .begins = 3, .part_count = 1 };
    const ran = [_]Received{ .parse_complete, .bind_complete, done };
    for (0..options.begins + 1) |count| {
        var progress: Progress = .init(&options);
        for (0..count) |_| try testing.expectEqual(.go_on, try receive_all(&progress, &ran));
        const end = (try receive_all(&progress, &.{ failed, in_failed })).ended;
        try testing.expectEqual(options.begins - count, end.begins_left);
        try testing.expectEqual(core.Cause.server, end.cause);
    }
    var progress: Progress = .init(&options);
    for (0..options.begins) |_| _ = try receive_all(&progress, &ran);
    const end = (try receive_all(&progress, &.{ .bind_complete, done, in_transaction })).ended;
    try testing.expect(end.begins_left == 0 and end.outcome == .in_transaction);
}

fn described_with_names(are_right: bool) [names_answers + described.len]Received {
    return [_]Received{ .parse_complete, .{ .parameters = true }, .{ .columns = are_right } } ++ described;
}

test "the types that a statement names come before the statement, and a wrong one keeps it from running" {
    const options: Progress.Options = .{ .kind = .statements, .part_count = 2, .unprepared = bits(&.{ 0, 1 }), .named = bits(&.{0}) };
    var progress: Progress = .init(&options);
    try testing.expectEqual(Step{ .prepared = 0 }, try receive_all(&progress, &described_with_names(true)));
    try testing.expectEqual(Step{ .prepared = 1 }, try receive_all(&progress, &described));
    try testing.expectEqual(.run, try progress.receive(idle));
    progress = .init(&options);
    try testing.expectEqual(.go_on, try receive_all(&progress, &described_with_names(false)));
    // The next statement has no fault, so it is prepared.
    try testing.expectEqual(Step{ .prepared = 1 }, try receive_all(&progress, &described));
    const end = (try progress.receive(idle)).ended;
    try testing.expectEqual(core.Cause.type_mismatch, end.cause);
    try testing.expectEqual(0, end.part);
}

test "the types that a load names come before its columns, and a wrong one stops it" {
    const options: Progress.Options = .{ .kind = .statements, .part_count = 1, .copy = .load, .named = bits(&.{0}) };
    for ([_]bool{ true, false }) |are_right| {
        var progress: Progress = .init(&options);
        _ = try receive_all(&progress, described_with_names(are_right)[0..names_answers]);
        try testing.expectEqual(.go_on, try receive_all(&progress, load_begins[0..names_answers]));
        try testing.expectEqual(@as(?core.Cause, if (are_right) null else .type_mismatch), progress.cause);
    }
}

test "a statement with a wrong type is not prepared, and nothing runs" {
    for ([_][2]bool{ .{ false, true }, .{ true, false } }) |are_right| {
        var progress: Progress = .init(&.{ .kind = .statements, .part_count = 2, .unprepared = bits(&.{ 0, 1 }) });
        try testing.expectEqual(.go_on, try receive_all(&progress, &.{ .close_complete, .parse_complete, .{ .parameters = are_right[0] }, .{ .columns = are_right[1] } }));
        try testing.expectEqual(Step{ .prepared = 1 }, try receive_all(&progress, &.{ .close_complete, .parse_complete, .{ .parameters = true }, .{ .columns = true } }));
        const end = (try progress.receive(idle)).ended;
        try testing.expectEqual(core.Cause.type_mismatch, end.cause);
        try testing.expectEqual(core.Outcome.not_committed, end.outcome);
    }
}

test "a message that the state does not allow breaks the protocol" {
    const Case = struct { options: Progress.Options, messages: []const Received = &.{}, last: Received };
    const cases = [_]Case{
        .{ .options = statement, .last = idle },
        .{ .options = statement, .last = .parse_complete },
        .{ .options = statement, .last = .row },
        .{ .options = statement, .last = done },
        .{ .options = statement, .messages = &.{.bind_complete}, .last = .bind_complete },
        .{ .options = statement, .messages = &.{.bind_complete}, .last = .copy_data },
        .{ .options = statement, .messages = &.{.bind_complete}, .last = .copy_done },
        .{ .options = statement, .messages = &.{.bind_complete}, .last = .{ .columns = true } },
        .{ .options = statement, .messages = &.{ .bind_complete, .copy_out }, .last = done },
        .{ .options = statement, .messages = &.{ .bind_complete, .copy_out }, .last = .row },
        .{ .options = statement, .messages = &.{ .bind_complete, .copy_in }, .last = done },
        .{ .options = statement, .messages = &.{ .bind_complete, done }, .last = done },
        .{ .options = statement, .messages = &.{failed}, .last = done },
        .{ .options = .{ .kind = .statements, .part_count = 1, .unprepared = bits(&.{0}) }, .messages = &.{ .close_complete, .parse_complete, .{ .parameters = true }, .{ .columns = true } }, .last = in_transaction },
        .{ .options = .{ .kind = .statements, .part_count = 1, .unprepared = bits(&.{0}) }, .last = .parse_complete },
        .{ .options = with_names, .last = .close_complete },
        .{ .options = with_names, .messages = &.{.parse_complete}, .last = .{ .columns = true } },
        .{ .options = with_names, .messages = &.{ .parse_complete, .{ .parameters = true } }, .last = .close_complete },
        .{ .options = commit, .last = idle },
        .{ .options = commit, .last = done },
        .{ .options = commit, .last = .row },
        .{ .options = commit, .last = .copy_out },
        .{ .options = .{ .kind = .rollback, .is_in_transaction = true }, .last = done_commit },
        .{ .options = rollback_to, .last = done },
        .{ .options = rollback_to, .last = done_commit },
        .{ .options = rollback_to, .last = .row },
        .{ .options = rollback_to, .messages = &.{done_rollback}, .last = done_rollback },
        .{ .options = rollback_to, .messages = &.{done_rollback}, .last = in_transaction },
        .{ .options = rollback_to, .messages = &.{ done_rollback, done }, .last = done },
        .{ .options = script, .last = idle },
        .{ .options = script, .messages = &.{ done, .copy_out }, .last = idle },
        .{ .options = .{ .kind = .probe }, .last = done },
        .{ .options = copy, .messages = &.{ .parse_complete, .bind_complete }, .last = .row },
        .{ .options = copy, .messages = &.{ .parse_complete, .bind_complete, .copy_out, .copy_done }, .last = .copy_out },
        .{ .options = copy, .messages = &.{ .parse_complete, .bind_complete, .copy_out, .copy_done }, .last = .copy_in },
        .{ .options = load, .last = .bind_complete },
        .{ .options = load, .messages = &load_begins, .last = .copy_out },
        .{ .options = load, .messages = &load_begins, .last = done },
    };
    for (&cases, 0..) |*case, index| {
        errdefer std.debug.print("the case is {d}\n", .{index});
        var progress: Progress = .init(&case.options);
        _ = try receive_all(&progress, case.messages);
        try testing.expectError(error.Unexpected, progress.receive(case.last));
    }
}
