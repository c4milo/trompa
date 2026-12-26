//! sapo's proofs of `connection`: the state machine of a request (docs/design.md §6 and §7). Each proof
//! takes any state that is valid and any message. So what it shows holds after a stream of any length, and
//! for a server that sends anything at all.
const std = @import("std");
const sapo = @import("sapo");
const core = @import("core");
const wire = @import("wire");
const connection = @import("connection");
const progress_copy = connection.progress_copy;
const progress_module = connection.progress;
const progress_plain = connection.progress_plain;
const Progress = progress_module.Progress;
const Received = progress_module.Received;
const Sent = progress_module.Sent;
const Place = connection.replication_place.Place;
const Server = connection.replication_place.Server;

fn any_valid() Progress {
    const progress = sapo.any(Progress);
    sapo.assume(progress.is_valid());
    return progress;
}

/// Whether the messages so far show that the transaction of the request committed.
fn has_proof_of_commit(progress: *const Progress, last: Received) bool {
    if (progress.kind == .commit) return progress.unusual.has_commit;
    const is_idle = last == .ready and last.ready == .idle;
    return is_idle and !progress.is_in_transaction and progress.stage == .running and !progress.unusual.has_error and !progress.unusual.has_rollback;
}

/// Whether the messages so far show that nothing of the request is in the database.
fn has_proof_of_no_commit(progress: *const Progress, last: Received) bool {
    if (progress.kind == .rollback or progress.kind == .rollback_to or progress.kind == .probe) return true;
    if (progress.unusual.has_commit) return false;
    if (progress.unusual.has_error or progress.stage == .describing) return true;
    if (progress.kind == .commit and progress.unusual.has_rollback) return true;
    // The transaction is still open, and the end of the session rolls it back.
    return last == .ready and last.ready != .idle and !progress.is_in_transaction;
}

/// The parts of a request that has this many.
fn parts_of(part_count: u8) progress_module.Parts {
    return .{ .mask = @intCast((@as(u32, 1) << @intCast(part_count)) - 1) };
}

pub fn proof_a_new_request_is_valid() void {
    const options = sapo.any(Progress.Options);
    sapo.assume(options.part_count <= progress_module.Parts.bit_length);
    sapo.assume((options.kind == .statements) == (options.part_count > 0));
    sapo.assume(options.unprepared.intersectWith(options.dynamic).count() == 0);
    const both = options.unprepared.unionWith(options.dynamic);
    sapo.assume(both.count() == 0 or both.findLastSet().? < options.part_count);
    sapo.assume(options.begins == 0 or (options.kind == .statements and options.is_in_transaction));
    sapo.assume(options.begins <= connection.limits.begins_max);
    sapo.assume(!options.is_bundle or (options.kind == .statements and options.is_in_transaction));
    sapo.assume(options.kind == .statements or options.is_in_transaction == options.kind.ends_transaction());
    const is_alone = options.part_count == 1 and !options.is_bundle and both.count() == 0;
    sapo.assume(options.copy == .none or (options.kind == .statements and is_alone));
    const with_names = if (options.copy == .load) parts_of(options.part_count) else options.unprepared;
    sapo.assume(options.named.subsetOf(with_names));
    const progress: Progress = .init(&options);
    sapo.assert(progress.is_valid(), "a new request is valid");
}

pub fn proof_each_plain_state_is_valid() void {
    const progress = sapo.any(Progress);
    sapo.assume(progress.is_plain());
    sapo.assert(progress.is_valid_state(), "a request with nothing special is valid");
}

pub fn proof_each_message_keeps_a_request_valid() void {
    var progress = any_valid();
    _ = progress.receive(sapo.any(Received)) catch return;
    sapo.assert(progress.is_valid(), "a message keeps the request valid");
}

pub fn proof_an_end_claims_only_what_the_server_showed() void {
    var progress = any_valid();
    const message = sapo.any(Received);
    const step = progress.receive(message) catch return;
    if (step != .ended) return;
    const end = step.ended;
    sapo.assert(message == .ready, "a request ends only when the server is ready for the next one");
    switch (end.outcome) {
        .committed => sapo.assert(has_proof_of_commit(&progress, message), "committed needs a proof of the commit"),
        .not_committed => sapo.assert(has_proof_of_no_commit(&progress, message), "not_committed needs a proof that nothing is left"),
        .in_transaction => sapo.assert(message.ready == .in_transaction and end.is_session_usable, "a transaction that goes on is open"),
        .unknown => {},
    }
    sapo.assert(end.is_session_usable or end.cause != null, "a request that leaves the session broken fails");
    sapo.assert(!progress.unusual.has_error or end.cause != null, "a request with an error fails");
}

pub fn proof_a_lost_connection_claims_only_what_the_server_showed() void {
    const progress = any_valid();
    const sent = sapo.any(Sent);
    // The commit goes out behind the statements of its transaction.
    sapo.assume(!sent.is_commit_whole or sent.is_whole);
    const end = progress.end_at_loss(.connection, sent);
    const could_commit = if (progress.is_in_transaction and progress.kind == .statements) sent.is_commit_whole else sent.is_whole;
    switch (end.outcome) {
        .committed => sapo.assert(progress.kind == .commit and progress.unusual.has_commit, "only the answer to COMMIT is a proof"),
        .not_committed => sapo.assert(!could_commit or has_proof_of_no_commit(&progress, .row), "not_committed needs a proof, or a commit that never went out"),
        .in_transaction => sapo.assert(false, "no transaction outlives its connection"),
        .unknown => sapo.assert(could_commit or progress.unusual.has_commit, "unknown is said only when the server could have committed"),
    }
    sapo.assert(end.cause != null and !end.is_session_usable, "the request fails");
}

/// After the way back to a savepoint, the transaction goes on only when the server went back and has it open. So a
/// statement behind it cannot commit alone.
pub fn proof_a_transaction_goes_on_only_after_the_way_back() void {
    var progress = any_valid();
    const message = sapo.any(Received);
    const step = progress.receive(message) catch return;
    if (step != .ended or progress.kind != .rollback_to) return;
    sapo.assert(step.ended.outcome == .not_committed, "what ran behind the savepoint is gone");
    if (step.ended.cause != null) return;
    sapo.assert(message.ready == .in_transaction and step.ended.is_transaction_open, "the server has the transaction open");
    sapo.assert(progress.unusual.has_rollback and !progress.unusual.has_error, "the server went back");
}

/// The end names a BEGIN or a savepoint that did not run only when an error came before the first statement.
pub fn proof_an_end_names_what_did_not_begin() void {
    var progress = any_valid();
    const step = progress.receive(sapo.any(Received)) catch return;
    if (step != .ended or step.ended.begins_left == 0) return;
    sapo.assert(progress.unusual.has_error and progress.is_in_transaction, "one of them failed");
    sapo.assert(step.ended.begins_left <= connection.limits.begins_max, "each of them is one of the request");
}

fn is_same_state(one: *const Progress, other: *const Progress) bool {
    if (one.expects != other.expects or one.part != other.part or one.rows != other.rows or one.has_result != other.has_result) return false;
    if (one.unusual != other.unusual or one.cause != other.cause or one.stage != other.stage or one.kind != other.kind) return false;
    return one.part_count == other.part_count and one.mismatched_part == other.mismatched_part and one.is_in_transaction == other.is_in_transaction;
}

/// What the short way of a plain request says to a message. Null when it leaves the message to `receive`.
fn take_short_way(progress: *Progress, message: Received) ?progress_module.Step {
    switch (message) {
        .bind_complete => return if (progress_plain.on_bind_complete(progress)) .go_on else null,
        .row => return if (progress_plain.takes_row(progress)) .row else null,
        .complete => |complete| {
            sapo.assume(complete.command == .other);
            return if (progress_plain.on_complete(progress, complete.rows)) .go_on else null;
        },
        .ready => |status| {
            const outcome = progress_plain.outcome_at_ready(progress, status) orelse return null;
            return .{ .ended = progress_plain.end_of(progress, outcome, status) };
        },
        else => return null,
    }
}

/// The short way of a plain request does what `receive` does, and it changes nothing when it says no.
pub fn proof_the_short_way_of_a_plain_request_is_the_long_one() void {
    var short = sapo.any(Progress);
    sapo.assume(short.is_plain());
    const before = short;
    var long = short;
    const message = sapo.any(Received);
    const step = take_short_way(&short, message) orelse return sapo.assert(is_same_state(&short, &before), "a no changes nothing");
    const same = long.receive(message) catch return sapo.assert(false, "the short way takes only what the long one takes");
    sapo.assert(is_same_state(&short, &long), "both ways lead to one state");
    sapo.assert(std.meta.activeTag(step) == std.meta.activeTag(same), "both ways give one step");
    if (step != .ended) return;
    sapo.assert(step.ended.outcome == same.ended.outcome and step.ended.cause == same.ended.cause, "both claim the same");
    sapo.assert(step.ended.rows == same.ended.rows and step.ended.part == same.ended.part, "both count the same");
    sapo.assert(step.ended.is_session_usable == same.ended.is_session_usable and step.ended.begins_left == same.ended.begins_left, "both leave the same session");
    sapo.assert(step.ended.is_transaction_open == same.ended.is_transaction_open, "both leave the same transaction");
}

/// The connection keeps a statement for its later uses only once the server showed each type of it to be right.
pub fn proof_a_statement_is_prepared_only_with_its_types() void {
    var progress = any_valid();
    const before = progress;
    const message = sapo.any(Received);
    const step = progress.receive(message) catch return;
    if (step != .prepared) return;
    sapo.assert(before.stage == .describing and before.expects == .columns, "the columns are the last answer about a statement");
    sapo.assert(before.are_names_right and before.are_parameters_right, "its names and its parameters are right");
    sapo.assert(message == .columns and message.columns, "and so are its columns");
    sapo.assert(progress.are_names_right, "the next statement starts anew");
}

/// A statement of a transaction says that it ran only after the server's result, and with no error before it.
pub fn proof_a_part_ends_only_with_a_result_in_a_transaction() void {
    var progress = any_valid();
    const message = sapo.any(Received);
    const step = progress.receive(message) catch return;
    if (step != .part_ended) return;
    sapo.assert(message == .complete or message == .empty_query, "a part ends with a result");
    sapo.assert(progress.is_in_transaction and !progress.unusual.has_error, "its transaction goes on");
    sapo.assert(step.part_ended.part < progress.part_count, "the part is one of the request");
}

/// An error takes away the server's reason to go on, so only "ReadyForQuery" can follow it.
pub fn proof_nothing_but_the_end_follows_an_error() void {
    var progress = any_valid();
    sapo.assume(progress.unusual.has_error);
    const message = sapo.any(Received);
    const step = progress.receive(message) catch return;
    sapo.assert(message == .ready or message == .failure, "no other message is taken");
    sapo.assert(step == .ended or message == .failure, "the request ends");
}

/// The program gives data only to a COPY that it asked for, whose types are right, and that it did not stop. It does so
/// once.
pub fn proof_data_goes_only_to_a_copy_of_the_program() void {
    var progress = any_valid();
    const has_copied = progress.unusual.has_copied;
    const message = sapo.any(Received);
    const step = progress.receive(message) catch return;
    if (step != .take_data) return;
    sapo.assert(message == .copy_in and progress.copy != .none, "the server asked for the data of a COPY");
    sapo.assert(progress.cause == null and !progress.unusual.has_error, "nothing is wrong before the first row");
    sapo.assert(!progress.unusual.is_data_unwanted and !has_copied, "the program still has its data to give");
    sapo.assert(!progress_copy.is_sync_safe(&progress), "a Sync here could be lost");
}

pub fn proof_the_program_keeps_a_copy_valid() void {
    var progress = any_valid();
    if (progress.expects == .client_data and sapo.any(bool)) progress_copy.finish(&progress) else _ = progress_copy.refuse(&progress);
    sapo.assert(progress.is_valid(), "the end of the data and a stop keep the request valid");
}

/// A COPY that the program stopped before the end of its data takes none of it, whatever the server says next.
pub fn proof_a_stopped_copy_takes_no_data() void {
    var progress = any_valid();
    sapo.assume(progress.copy != .none and !progress.unusual.has_copied);
    const is_refusal_due = progress_copy.refuse(&progress);
    sapo.assert(is_refusal_due or progress.unusual.is_data_unwanted, "the refusal goes out now, or once the server asks");
    const step = progress.receive(sapo.any(Received)) catch return;
    sapo.assert(step != .take_data, "no data goes out");
    sapo.assert(!progress.unusual.has_copied or progress.unusual.is_copying, "the server has no end of the data");
}

// How far a replication is. The proof takes any place that is valid and any one call, so it holds after any calls.

/// The code compares positions and does nothing else with them. Sixteen of them give each order of the seven that a proof
/// takes.
fn any_position() core.Position {
    return @enumFromInt(sapo.any(u4));
}

/// The program has confirmed no more than what came.
fn is_valid_place(place: *const Place) bool {
    return place.given.includes(place.confirmed);
}

fn change_place(place: *Place) void {
    switch (sapo.any(enum { confirm, give, see, start })) {
        .confirm => {
            const position = any_position();
            const came = place.given.includes(position);
            sapo.assert(place.confirm(position) == came, "a program confirms what came, and nothing else");
        },
        .give => place.give(any_position()),
        .see => place.see(any_position()),
        .start => {
            const server: Server = .{ .slot = any_position(), .end = any_position(), .shared = any_position() };
            if (!place.can_start(&server)) return;
            const from = place.start(&server);
            sapo.assert(server.end.includes(from), "no session starts behind the log of its server");
        },
    }
}

pub fn proof_a_server_receives_only_what_the_program_stored() void {
    var place: Place = .{ .is_first = sapo.any(bool), .confirmed = any_position(), .given = any_position(), .seen = any_position(), .reported = any_position() };
    sapo.assume(is_valid_place(&place));
    const stored = place.confirmed;
    change_place(&place);
    sapo.assert(is_valid_place(&place), "the place stays valid");
    sapo.assert(place.confirmed.includes(stored), "a program never takes back what it stored");
    const reported = place.say();
    sapo.assert(reported.includes(place.confirmed), "the server learns of each commit that the program stored");
    sapo.assert(place.confirmed.includes(place.given) or reported == place.confirmed, "a commit that is not stored holds the slot");
    sapo.assert(place.reported.includes(reported), "the client knows what it reported");
}
