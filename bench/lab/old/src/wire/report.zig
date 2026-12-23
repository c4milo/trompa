//! An error or a notice of the server (protocol.sgml, "ErrorResponse", "NoticeResponse" and "Error and
//! Notice Message Fields"). The two messages have one format.
const std = @import("std");
const core = @import("core");
const limits = @import("limits.zig");

pub const Error = core.Reader.Error;

/// How bad it is. `failure` ends the statement, and `fatal` and `panic` end the session.
pub const Severity = enum {
    failure,
    fatal,
    panic,
    warning,
    notice,
    debug,
    info,
    log,
    /// A word that the documentation does not name. A server older than 9.6 or a program between the
    /// two can send the word in another language. A caller treats it as the worst that it can be.
    other,

    pub fn from_text(text: []const u8) Severity {
        return words.get(text) orelse .other;
    }

    const words = std.StaticStringMap(Severity).initComptime(.{
        .{ "ERROR", .failure },
        .{ "FATAL", .fatal },
        .{ "PANIC", .panic },
        .{ "WARNING", .warning },
        .{ "NOTICE", .notice },
        .{ "DEBUG", .debug },
        .{ "INFO", .info },
        .{ "LOG", .log },
    });
};

/// The fields that this library reads. Each text is in the message. The server leaves out what does
/// not apply, so each field but the first three can be null.
pub const Report = struct {
    severity: Severity,
    state: core.SqlState,
    message: []const u8,
    detail: ?[]const u8,
    hint: ?[]const u8,
    schema: ?[]const u8,
    table: ?[]const u8,
    column: ?[]const u8,
    data_type: ?[]const u8,
    constraint: ?[]const u8,

    pub fn parse(body: []const u8) Error!Report {
        const fields = try read_fields(body);
        // The documentation says that these three are always there. The severity `V`, which no language
        // changes, is there from version 9.6, and `S` is there in each version.
        const severity = fields.severity orelse fields.severity_localized orelse return error.Malformed;
        const code = fields.code orelse return error.Malformed;
        return .{
            .severity = Severity.from_text(severity),
            .state = core.SqlState.from_text(code) orelse return error.Malformed,
            .message = fields.message orelse return error.Malformed,
            .detail = fields.detail,
            .hint = fields.hint,
            .schema = fields.schema,
            .table = fields.table,
            .column = fields.column,
            .data_type = fields.data_type,
            .constraint = fields.constraint,
        };
    }
};

/// Each field as the server sent it.
pub const Fields = struct {
    severity: ?[]const u8 = null,
    severity_localized: ?[]const u8 = null,
    code: ?[]const u8 = null,
    message: ?[]const u8 = null,
    detail: ?[]const u8 = null,
    hint: ?[]const u8 = null,
    schema: ?[]const u8 = null,
    table: ?[]const u8 = null,
    column: ?[]const u8 = null,
    data_type: ?[]const u8 = null,
    constraint: ?[]const u8 = null,

    fn set(self: *Fields, kind: u8, text: []const u8) void {
        switch (kind) {
            'V' => self.severity = text,
            'S' => self.severity_localized = text,
            'C' => self.code = text,
            'M' => self.message = text,
            'D' => self.detail = text,
            'H' => self.hint = text,
            's' => self.schema = text,
            't' => self.table = text,
            'c' => self.column = text,
            'd' => self.data_type = text,
            'n' => self.constraint = text,
            // "Frontends should silently ignore fields of unrecognized type."
            else => {},
        }
    }
};

/// Reads the fields, up to the zero byte that ends the list.
pub fn read_fields(body: []const u8) Error!Fields {
    var reader = core.Reader.init(body);
    var fields: Fields = .{};
    var count: usize = 0;
    while (count <= limits.report_fields_max) : (count += 1) {
        const kind = try reader.int(u8);
        if (kind == core.constants.string_end) {
            try reader.finish();
            return fields;
        }
        fields.set(kind, try reader.string());
    }
    return error.Malformed;
}

// Tests.

const testing = std.testing;
const least = "SERREUR\x00VERROR\x00C23505\x00Mtwice\x00";

test "a report gives the severity that no language changes" {
    const report = try Report.parse(least ++ "\x00");
    try testing.expectEqual(Severity.failure, report.severity);
    try testing.expectEqual(core.SqlState.unique_violation, report.state);
    try testing.expectEqualStrings("twice", report.message);
    try testing.expectEqual(@as(?[]const u8, null), report.detail);
}

test "a report with no such severity uses the other one, and an unknown word is the worst" {
    const plain = try Report.parse("SFATAL\x00C57P01\x00Mend\x00\x00");
    try testing.expectEqual(Severity.fatal, plain.severity);
    const translated = try Report.parse("SERREUR\x00C57P01\x00Mend\x00\x00");
    try testing.expectEqual(Severity.other, translated.severity);
}

test "each field goes to its own name, and an unknown field is dropped" {
    const report = try Report.parse(least ++ "D1\x00H2\x00s3\x00t4\x00c5\x00d6\x00n7\x00Zz\x00P9\x00\x00");
    const fields = [_]?[]const u8{
        report.detail, report.hint,      report.schema,     report.table,
        report.column, report.data_type, report.constraint,
    };
    for (fields, [_][]const u8{ "1", "2", "3", "4", "5", "6", "7" }) |field, text| {
        try testing.expectEqualStrings(text, field.?);
    }
}

test "a report without its end or one of its three fields is malformed" {
    const bodies = [_][]const u8{
        "",
        "\x00",
        least,
        least ++ "\x00x",
        least ++ "Dno end",
        "C23505\x00Mtwice\x00\x00",
        "VERROR\x00Mtwice\x00\x00",
        "VERROR\x00C23505\x00\x00",
        "VERROR\x00C2350\x00Mtwice\x00\x00",
    };
    for (bodies) |body| try testing.expectError(error.Malformed, Report.parse(body));
}

test "a report has a bound on its fields" {
    const field = "Zz\x00";
    const at_limit = least ++ field ** (limits.report_fields_max - 4) ++ "\x00";
    _ = try Report.parse(at_limit);
    try testing.expectError(error.Malformed, Report.parse(field ++ at_limit));
}
