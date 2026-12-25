//! The commands that begin and end a transaction, or one inside it (docs/design.md §7).
const progress_module = @import("progress.zig");
const Command = progress_module.Command;
const Error = progress_module.Error;
const Progress = progress_module.Progress;

/// The server did a BEGIN or a SAVEPOINT that goes before the statements of the request.
pub fn on_begun(self: *Progress) void {
    self.begins_left -= 1;
    self.unusual.begins = self.begins_left > 0;
    self.expects = if (self.unusual.begins) .begin_parse else self.first();
}

/// The server did a command of a request that ends a transaction. A COMMIT after an error does a ROLLBACK.
pub fn on_ended(self: *Progress, command: Command, is_first: bool) Error!void {
    switch (self.kind) {
        .commit => {
            if (command == .other) return error.Unexpected;
            if (command == .rollback) self.cause = .transaction_aborted;
            self.expects = .ready;
        },
        .rollback => {
            if (command != .rollback) return error.Unexpected;
            self.expects = .ready;
        },
        // The savepoint goes away behind the way back to it.
        .rollback_to => {
            if (command != if (is_first) Command.rollback else .other) return error.Unexpected;
            if (!is_first) self.expects = .ready;
        },
        .statements, .script, .probe => unreachable,
    }
}
