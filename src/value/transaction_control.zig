//! Finds SQL that starts or ends a transaction by itself. Such SQL would make the outcome of
//! docs/design.md §7 a false claim, because the pool would not know of it.
const std = @import("std");
const assert = std.debug.assert;

/// The first words of the commands that start or end a transaction (PostgreSQL's documentation, "SQL
/// Commands"). `PREPARE TRANSACTION` ends one, and a `PREPARE` of a statement has no use here.
const commands = [_][]const u8{ "BEGIN", "START", "COMMIT", "END", "ROLLBACK", "ABORT", "PREPARE" };

/// The words that `ROLLBACK` can have before `TO`, which add nothing.
const noise = [_][]const u8{ "WORK", "TRANSACTION" };

/// Whether the first command of `sql` starts or ends a transaction. `ROLLBACK TO` a savepoint does
/// neither. The server parses the SQL in full, so this call reads only its first words.
pub fn controls_transaction(sql: []const u8) bool {
    var words: Words = .{ .sql = sql };
    const first = words.next();
    if (!is_one_of(first, &commands)) return false;
    if (!std.ascii.eqlIgnoreCase(first, "ROLLBACK")) return true;
    const second = words.next();
    const target = if (is_one_of(second, &noise)) words.next() else second;
    return !std.ascii.eqlIgnoreCase(target, "TO");
}

/// Whether the first command of `sql` is `command`, such as `COPY`.
pub fn starts_with_command(sql: []const u8, command: []const u8) bool {
    var words: Words = .{ .sql = sql };
    return std.ascii.eqlIgnoreCase(words.next(), command);
}

fn is_one_of(word: []const u8, list: []const []const u8) bool {
    for (list) |item| {
        if (std.ascii.eqlIgnoreCase(word, item)) return true;
    }
    return false;
}

/// The words of SQL, up to the first text that is no word.
const Words = struct {
    sql: []const u8,
    index: usize = 0,

    /// The next word, or an empty one where no word is next.
    fn next(self: *Words) []const u8 {
        self.skip_blanks();
        const start = self.index;
        while (self.index < self.sql.len and is_word_character(self.sql[self.index])) self.index += 1;
        return self.sql[start..self.index];
    }

    /// Passes white space, comments and the semicolons of empty commands. Each pass takes a byte or more.
    fn skip_blanks(self: *Words) void {
        while (self.index < self.sql.len) {
            const left = self.sql[self.index..];
            const len = blank_len(left);
            assert(len <= left.len);
            if (len == 0) return;
            self.index += len;
        }
    }
};

fn is_word_character(character: u8) bool {
    return std.ascii.isAlphanumeric(character) or character == '_' or !std.ascii.isAscii(character);
}

/// The bytes of the blank or of the comment that `sql` starts with, or 0.
fn blank_len(sql: []const u8) usize {
    if (std.ascii.isWhitespace(sql[0]) or sql[0] == ';') return 1;
    if (std.mem.startsWith(u8, sql, line_comment_start)) return std.mem.indexOfAny(u8, sql, "\n\r") orelse sql.len;
    if (std.mem.startsWith(u8, sql, comment_start)) return comment_len(sql);
    return 0;
}

const line_comment_start = "--";
const comment_start = "/*";
const comment_end = "*/";

/// The bytes of the comment that `sql` starts with. A comment of PostgreSQL can hold another one
/// (documentation, "Comments"). One that does not end goes to the end of the SQL.
fn comment_len(sql: []const u8) usize {
    var depth: usize = 0;
    var index: usize = 0;
    while (index < sql.len) {
        const left = sql[index..];
        if (std.mem.startsWith(u8, left, comment_start)) {
            depth += 1;
            index += comment_start.len;
        } else if (std.mem.startsWith(u8, left, comment_end)) {
            depth -= 1;
            index += comment_end.len;
            if (depth == 0) return index;
        } else index += 1;
    }
    return sql.len;
}

// Tests.

const testing = std.testing;

test "a command that starts or ends a transaction is found, whatever comes before it" {
    const texts = [_][]const u8{
        "BEGIN",
        "begin;",
        "Start Transaction ISOLATION LEVEL SERIALIZABLE",
        "COMMIT",
        "COMMIT PREPARED 'a'",
        "END",
        "ABORT",
        "ROLLBACK",
        "ROLLBACK;",
        "ROLLBACK WORK",
        "ROLLBACK AND CHAIN",
        "ROLLBACK PREPARED 'to'",
        "ROLLBACK -- TO a",
        "PREPARE TRANSACTION 'a'",
        " \t\r\n;; COMMIT",
        "-- a note\nCOMMIT",
        "-- a note\rCOMMIT",
        "/* a /* note */ of two */COMMIT",
        "/**/-- x\n/*'*/ COMMIT",
        "COMMIT/* now */",
    };
    for (texts) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expect(controls_transaction(text));
    }
}

test "other SQL is left alone" {
    const texts = [_][]const u8{
        "",
        " ",
        "SELECT 1",
        "SELECT 'COMMIT'",
        "\"BEGIN\"",
        "BEGINNING",
        "end_of_day",
        "commit\u{e9}",
        "ENDED",
        "ROLLBACK TO a",
        "rollback to savepoint a",
        "ROLLBACK WORK TO a",
        "ROLLBACK TRANSACTION TO SAVEPOINT a",
        "ROLLBACK /* back */ TO a",
        "SAVEPOINT a",
        "RELEASE a",
        "-- COMMIT",
        "/* COMMIT",
        "/* /* */ COMMIT",
        "(COMMIT)",
        "-",
        "/",
        "--",
        "/*",
    };
    for (texts) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expect(!controls_transaction(text));
    }
}

test "the first command of the SQL is found behind blanks and comments" {
    for ([_][]const u8{ "COPY a FROM STDIN", " -- a line\n/* a comment */ copy a TO STDOUT", ";Copy" }) |sql| {
        try testing.expect(starts_with_command(sql, "COPY"));
    }
    for ([_][]const u8{ "", "SELECT 'COPY'", "COPYING", "-- COPY", "\"COPY\"" }) |sql| {
        try testing.expect(!starts_with_command(sql, "COPY"));
    }
}
