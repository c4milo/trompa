//! A SQLSTATE: the five characters that name the kind of a server's error or notice.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

/// The five characters as one integer, the first in the most significant byte. So a comparison and a
/// `switch` cost what they cost for an integer. It holds each code of five digits or capital letters,
/// and it names the common ones as PostgreSQL's `errcodes.txt` names them.
pub const SqlState = enum(u40) {
    successful_completion = code("00000"),
    warning = code("01000"),
    no_data = code("02000"),
    connection_exception = code("08000"),
    connection_does_not_exist = code("08003"),
    connection_failure = code("08006"),
    protocol_violation = code("08P01"),
    feature_not_supported = code("0A000"),
    string_data_right_truncation = code("22001"),
    numeric_value_out_of_range = code("22003"),
    division_by_zero = code("22012"),
    invalid_parameter_value = code("22023"),
    invalid_text_representation = code("22P02"),
    bad_copy_file_format = code("22P04"),
    not_null_violation = code("23502"),
    foreign_key_violation = code("23503"),
    unique_violation = code("23505"),
    check_violation = code("23514"),
    exclusion_violation = code("23P01"),
    read_only_sql_transaction = code("25006"),
    in_failed_sql_transaction = code("25P02"),
    idle_in_transaction_session_timeout = code("25P03"),
    transaction_timeout = code("25P04"),
    invalid_sql_statement_name = code("26000"),
    invalid_authorization_specification = code("28000"),
    invalid_password = code("28P01"),
    invalid_catalog_name = code("3D000"),
    serialization_failure = code("40001"),
    deadlock_detected = code("40P01"),
    insufficient_privilege = code("42501"),
    syntax_error = code("42601"),
    undefined_column = code("42703"),
    undefined_object = code("42704"),
    duplicate_object = code("42710"),
    undefined_function = code("42883"),
    undefined_table = code("42P01"),
    duplicate_table = code("42P07"),
    disk_full = code("53100"),
    out_of_memory = code("53200"),
    too_many_connections = code("53300"),
    configuration_limit_exceeded = code("53400"),
    object_not_in_prerequisite_state = code("55000"),
    object_in_use = code("55006"),
    lock_not_available = code("55P03"),
    query_canceled = code("57014"),
    admin_shutdown = code("57P01"),
    crash_shutdown = code("57P02"),
    cannot_connect_now = code("57P03"),
    idle_session_timeout = code("57P05"),
    raise_exception = code("P0001"),
    internal_error = code("XX000"),
    data_corrupted = code("XX001"),
    _,

    /// The code that `text` spells, or null when it is not five digits or capital letters.
    pub fn from_text(text: []const u8) ?SqlState {
        if (text.len != constants.sql_state_bytes) return null;
        for (text) |character| {
            if (!is_code_character(character)) return null;
        }
        return @enumFromInt(std.mem.readInt(u40, text[0..constants.sql_state_bytes], .big));
    }

    /// The five characters.
    pub fn to_text(self: SqlState) [constants.sql_state_bytes]u8 {
        var text: [constants.sql_state_bytes]u8 = undefined;
        std.mem.writeInt(u40, &text, @intFromEnum(self), .big);
        return text;
    }

    /// The two characters of the class, such as `23` for each broken constraint.
    pub fn class(self: SqlState) [constants.sql_state_class_bytes]u8 {
        return self.to_text()[0..constants.sql_state_class_bytes].*;
    }
};

fn is_code_character(character: u8) bool {
    return switch (character) {
        '0'...'9', 'A'...'Z' => true,
        else => false,
    };
}

/// The integer of a code that this file names.
fn code(comptime text: *const [constants.sql_state_bytes]u8) u40 {
    comptime for (text) |character| assert(is_code_character(character));
    return std.mem.readInt(u40, text, .big);
}

// Tests.

const testing = std.testing;

test "a code reads as its name and writes as its text" {
    const state = SqlState.from_text("23505").?;
    try testing.expectEqual(SqlState.unique_violation, state);
    try testing.expectEqualStrings("23505", &state.to_text());
    try testing.expectEqualStrings("23", &state.class());
}

test "a code with no name keeps its text" {
    const state = SqlState.from_text("ZZ9A0").?;
    try testing.expectEqualStrings("ZZ9A0", &state.to_text());
    try testing.expect(state != .internal_error);
}

test "a text that is no code is refused" {
    for ([_][]const u8{ "", "2350", "235050", "2350a", "2350 ", "23\x0005" }) |text| {
        try testing.expectEqual(@as(?SqlState, null), SqlState.from_text(text));
    }
}
