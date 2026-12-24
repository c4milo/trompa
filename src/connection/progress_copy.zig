//! How the server comes through a COPY that the program asked for (docs/design.md §4, "COPY", and §6, rules 15
//! and 16). A COPY in any other request is refused, which `progress.zig` does.
const assert = @import("std").debug.assert;
const progress_module = @import("progress.zig");
const Error = progress_module.Error;
const Progress = progress_module.Progress;
const Step = progress_module.Step;

pub const Copy = enum {
    /// The request is no COPY.
    none,
    /// A COPY of the program's text, from the client or to it.
    stream,
    /// A COPY from the client. The server first describes a query with the same columns.
    load,
};

/// What holds in a COPY. The rules of each request hold too.
pub fn is_valid(self: *const Progress) bool {
    if (self.copy == .none) return !self.unusual.has_copied and !self.unusual.is_data_unwanted;
    if (self.kind != .statements or self.part_count != 1 or self.stage != .running or self.unusual.is_bundle) return false;
    if (self.dynamic.count() > 0 or self.mismatched_part != null) return false;
    // The server sends data only to a COPY of the program's text.
    if (self.unusual.is_copying and (self.copy != .stream or !self.unusual.has_copied)) return false;
    if (self.has_result and lacks_data(self)) return false;
    return switch (self.expects) {
        .result, .ready => true,
        .client_data => !self.unusual.has_copied and !self.unusual.is_data_unwanted and self.cause == null,
        else => !self.unusual.has_copied,
    };
}

/// Whether the server drops no Sync any more. It drops each one while it waits for the data (§6, rule 15).
pub fn is_sync_safe(self: *const Progress) bool {
    assert(self.copy != .none);
    return self.unusual.has_copied or self.expects == .ready;
}

/// The server has described the columns of a load. Wrong types do not stop the COPY behind the query, so the load is
/// refused once the server asks for the data.
pub fn on_columns(self: *Progress, are_right: bool) Error!Step {
    assert(self.copy == .load and self.expects == .columns);
    if (!are_right and self.cause == null) self.cause = .type_mismatch;
    self.expects = .copy_parse;
    return .go_on;
}

/// The server has begun the COPY.
pub fn start(self: *Progress, is_from_client: bool) Error!Step {
    assert(self.expects == .result and !self.unusual.is_copying);
    if (self.unusual.has_copied) return error.Unexpected;
    if (!is_from_client) {
        if (self.copy == .load) return error.Unexpected;
        self.unusual.is_copying = true;
        self.unusual.has_copied = true;
        return .go_on;
    }
    if (self.cause != null or self.unusual.is_data_unwanted) {
        self.expects = .copy_failure;
        return .refuse_copy;
    }
    self.expects = .client_data;
    return .take_data;
}

/// Whether a result comes too early. A load is a COPY from the client, whatever its table is.
pub fn lacks_data(self: *const Progress) bool {
    return self.copy == .load and !self.unusual.has_copied;
}

/// Data of the server. `is_kept` is false when it is too long.
pub fn on_data(self: *Progress, is_kept: bool) Error!Step {
    if (!self.unusual.is_copying) return error.Unexpected;
    if (!is_kept and self.cause == null) self.cause = .row_too_large;
    return if (self.copy == .stream and self.cause == null) .data else .go_on;
}

/// The program gave its last data.
pub fn finish(self: *Progress) void {
    assert(self.expects == .client_data);
    self.unusual.has_copied = true;
    self.expects = .result;
}

/// The program stops its COPY. True says that the server waits for the data, so that the refusal goes out now. If
/// not, it goes out once the server asks for the data.
pub fn refuse(self: *Progress) bool {
    if (self.copy == .none or self.unusual.has_copied) return false;
    if (self.expects != .client_data) {
        self.unusual.is_data_unwanted = true;
        return false;
    }
    self.expects = .copy_failure;
    return true;
}
