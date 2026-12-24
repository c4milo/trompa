//! How the server describes the statements that a connection prepares, before it runs any of them (docs/design.md §6).
const assert = @import("std").debug.assert;
const progress_module = @import("progress.zig");
const Error = progress_module.Error;
const Expects = progress_module.Expects;
const Progress = progress_module.Progress;
const Step = progress_module.Step;

/// What holds while the server describes the statements. The rules of each request hold too.
pub fn is_valid(self: *const Progress) bool {
    const is_left = self.part < self.part_count and self.unprepared.isSet(self.part);
    return switch (self.expects) {
        .begin_parse, .begin_bind, .begin_complete, .close, .parse, .parameters, .columns => is_left,
        .names_parse, .names_parameters, .names_columns => is_left and self.named.isSet(self.part),
        .ready => self.unusual.has_error or self.unprepared.count() == 0,
        .copy_parse, .bind, .result, .client_data, .copy_failure => false,
    };
}

/// The first answer about a statement.
pub fn start_of(self: *const Progress, part: u8) Expects {
    return if (self.named.isSet(part)) .names_parse else .close;
}

/// The server has described the types that a statement names. The statement comes next, or the columns of a load.
pub fn on_names(self: *Progress, are_right: bool) Step {
    assert(self.expects == .names_columns);
    self.are_names_right = self.are_names_right and are_right;
    self.expects = if (self.copy == .load) .parse else .close;
    return .go_on;
}

/// The server has described the statement of this part.
pub fn on_described(self: *Progress, are_right: bool) Step {
    assert(self.stage == .describing and self.expects == .columns);
    const part = self.part;
    self.unprepared.unset(part);
    self.are_names_right = true;
    if (self.unprepared.findFirstSet()) |next| self.part = @intCast(next);
    self.expects = if (self.unprepared.count() > 0) start_of(self, self.part) else .ready;
    if (are_right) return .{ .prepared = part };
    if (self.cause == null) self.cause = .type_mismatch;
    if (self.mismatched_part == null) self.mismatched_part = part;
    return .go_on;
}
