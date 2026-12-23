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
const Progress = progress_module.Progress;
const Received = progress_module.Received;
const Sent = progress_module.Sent;

fn any_valid() Progress {
    const progress = sapo.any(Progress);
    sapo.assume(progress.is_valid());
    return progress;
}

/// Whether the messages so far show that the transaction of the request committed.
fn has_proof_of_commit(progress: *const Progress, last: Received) bool {
    if (progress.kind == .commit) return progress.has_commit;
    const is_idle = last == .ready and last.ready == .idle;
    return is_idle and !progress.is_in_transaction and progress.stage == .running and !progress.has_error and !progress.has_rollback;
}

/// Whether the messages so far show that nothing of the request is in the database.
fn has_proof_of_no_commit(progress: *const Progress, last: Received) bool {
    if (progress.kind == .rollback or progress.kind == .probe) return true;
    if (progress.has_commit) return false;
    if (progress.has_error or progress.stage == .describing) return true;
    if (progress.kind == .commit and progress.has_rollback) return true;
    // The transaction is still open, and the end of the session rolls it back.
    return last == .ready and last.ready != .idle and !progress.is_in_transaction;
}

pub fn proof_a_new_request_is_valid() void {
    const options = sapo.any(Progress.Options);
    sapo.assume(options.part_count <= progress_module.Parts.bit_length);
    sapo.assume((options.kind == .statements) == (options.part_count > 0));
    sapo.assume(options.unprepared.intersectWith(options.dynamic).count() == 0);
    const both = options.unprepared.unionWith(options.dynamic);
    sapo.assume(both.count() == 0 or both.findLastSet().? < options.part_count);
    sapo.assume(!options.begins or (options.kind == .statements and options.is_in_transaction));
    sapo.assume(!options.is_bundle or (options.kind == .statements and options.is_in_transaction));
    sapo.assume(options.kind == .statements or options.is_in_transaction == (options.kind == .commit or options.kind == .rollback));
    const is_alone = options.part_count == 1 and !options.is_bundle and both.count() == 0;
    sapo.assume(options.copy == .none or (options.kind == .statements and is_alone));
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
    sapo.assert(!progress.has_error or end.cause != null, "a request with an error fails");
}

pub fn proof_a_lost_connection_claims_only_what_the_server_showed() void {
    const progress = any_valid();
    const sent = sapo.any(Sent);
    // The commit goes out behind the statements of its transaction.
    sapo.assume(!sent.is_commit_whole or sent.is_whole);
    const end = progress.end_at_loss(.connection, sent);
    const could_commit = if (progress.is_in_transaction and progress.kind == .statements) sent.is_commit_whole else sent.is_whole;
    switch (end.outcome) {
        .committed => sapo.assert(progress.kind == .commit and progress.has_commit, "only the answer to COMMIT is a proof"),
        .not_committed => sapo.assert(!could_commit or has_proof_of_no_commit(&progress, .row), "not_committed needs a proof, or a commit that never went out"),
        .in_transaction => sapo.assert(false, "no transaction outlives its connection"),
        .unknown => sapo.assert(could_commit or progress.has_commit, "unknown is said only when the server could have committed"),
    }
    sapo.assert(end.cause != null and !end.is_session_usable, "the request fails");
}

/// A statement of a transaction says that it ran only after the server's result, and with no error before it.
pub fn proof_a_part_ends_only_with_a_result_in_a_transaction() void {
    var progress = any_valid();
    const message = sapo.any(Received);
    const step = progress.receive(message) catch return;
    if (step != .part_ended) return;
    sapo.assert(message == .complete or message == .empty_query, "a part ends with a result");
    sapo.assert(progress.is_in_transaction and !progress.has_error, "its transaction goes on");
    sapo.assert(step.part_ended.part < progress.part_count, "the part is one of the request");
}

/// An error takes away the server's reason to go on, so only "ReadyForQuery" can follow it.
pub fn proof_nothing_but_the_end_follows_an_error() void {
    var progress = any_valid();
    sapo.assume(progress.has_error);
    const message = sapo.any(Received);
    const step = progress.receive(message) catch return;
    sapo.assert(message == .ready or message == .failure, "no other message is taken");
    sapo.assert(step == .ended or message == .failure, "the request ends");
}

/// The program gives data only to a COPY that it asked for, whose types are right, and that it did not stop. It does so
/// once.
pub fn proof_data_goes_only_to_a_copy_of_the_program() void {
    var progress = any_valid();
    const has_copied = progress.has_copied;
    const message = sapo.any(Received);
    const step = progress.receive(message) catch return;
    if (step != .take_data) return;
    sapo.assert(message == .copy_in and progress.copy != .none, "the server asked for the data of a COPY");
    sapo.assert(progress.cause == null and !progress.has_error, "nothing is wrong before the first row");
    sapo.assert(!progress.is_data_unwanted and !has_copied, "the program still has its data to give");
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
    sapo.assume(progress.copy != .none and !progress.has_copied);
    const is_refusal_due = progress_copy.refuse(&progress);
    sapo.assert(is_refusal_due or progress.is_data_unwanted, "the refusal goes out now, or once the server asks");
    const step = progress.receive(sapo.any(Received)) catch return;
    sapo.assert(step != .take_data, "no data goes out");
    sapo.assert(!progress.has_copied or progress.is_copying, "the server has no end of the data");
}
