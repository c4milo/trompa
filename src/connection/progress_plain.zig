//! What the usual messages do to a plain request: statements that run, with no error, no BEGIN and no COPY
//! (`Progress.is_plain`). Most requests are plain from their first message to their last, so a connection takes this short way
//! first. Each function here says no to what is not usual, and changes nothing then. `Progress.receive` has the message in
//! that case. `spec/sapo/connection_proofs.zig` proves that the short way does what `receive` does.
const core = @import("core");
const wire = @import("wire");
const End = @import("progress.zig").End;
const Progress = @import("progress.zig").Progress;

/// The server has the values of the next statement.
pub fn on_bind_complete(self: *Progress) bool {
    if (self.expects != .bind) return false;
    self.expects = .result;
    return true;
}

/// Whether a row is for the program now.
pub fn takes_row(self: *const Progress) bool {
    return self.expects == .result and self.cause == null;
}

/// A statement ran, and it ended no transaction.
pub fn on_complete(self: *Progress, rows: u64) bool {
    if (self.expects != .result) return false;
    self.has_result = true;
    self.rows +|= rows;
    self.part += 1;
    self.expects = if (self.part == self.part_count) .ready else .bind;
    return true;
}

/// What the end of the request says of its transaction, when all went well. Null when it did not.
pub fn outcome_at_ready(self: *const Progress, status: wire.session.TransactionStatus) ?core.Outcome {
    if (self.expects != .ready or self.cause != null) return null;
    if (self.is_in_transaction) return if (status == .in_transaction) .in_transaction else null;
    return if (status == .idle) .committed else null;
}

/// The end of a request with that outcome.
pub fn end_of(self: *const Progress, outcome: core.Outcome, status: wire.session.TransactionStatus) End {
    return .{
        .cause = null,
        .outcome = outcome,
        .rows = self.rows,
        .part = self.mismatched_part orelse self.part,
        .is_session_usable = true,
        .is_transaction_open = status != .idle,
    };
}
