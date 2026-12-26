//! The channels of a session of the simulated server, and when it learns of a NOTIFY. Each rule is from PostgreSQL's
//! source, src/backend/commands/async.c.
const std = @import("std");
const assert = std.debug.assert;
const limits = @import("limits.zig");
const script_module = @import("script.zig");
const server_message = @import("server_message.zig");
const Name = @import("server_statements.zig").Name;
const Notice = script_module.Notice;
const Server = @import("server.zig").Server;

/// src/backend/tcop/utility.c, `ClassifyUtilityCommandAsReadOnly` and `standard_ProcessUtility`.
pub const standby_refusal: script_module.Report = .{ .code = "25006", .message = "cannot execute LISTEN during recovery" };

/// A LISTEN or an UNLISTEN, which counts once its transaction commits.
pub const Change = struct { channel: Name, is_listen: bool };

/// What a transaction does to channels when it commits.
pub const Pending = struct {
    changes: [limits.channels_max]Change = undefined,
    change_count: usize = 0,
    notices: [limits.channels_max]Notice = undefined,
    notice_count: usize = 0,

    pub fn add_change(self: *Pending, change: Change) void {
        self.changes[self.change_count] = change;
        self.change_count += 1;
    }

    /// The same text on the same channel counts once for one transaction.
    pub fn add_notice(self: *Pending, notice: Notice) void {
        for (self.notices[0..self.notice_count]) |*other| {
            if (std.mem.eql(u8, other.channel, notice.channel) and std.mem.eql(u8, other.payload, notice.payload)) return;
        }
        self.notices[self.notice_count] = notice;
        self.notice_count += 1;
    }
};

/// The channels that a session listens to.
pub const Channels = struct {
    list: [limits.channels_max]Name = undefined,
    count: usize = 0,
    /// The notices of the database that the session has gone past.
    seen: usize = 0,

    /// Whether the session listens to the channel.
    pub fn has(self: *const Channels, channel: []const u8) bool {
        return self.place(channel) != null;
    }

    fn place(self: *const Channels, channel: []const u8) ?usize {
        for (self.list[0..self.count], 0..) |*name, index| if (name.is(channel)) return index;
        return null;
    }

    fn change(self: *Channels, wanted: *const Change, noticed: usize) void {
        const index = self.place(wanted.channel.bytes[0..wanted.channel.len]) orelse self.count;
        if (wanted.is_listen) {
            if (self.count == 0) self.seen = noticed;
            self.list[index] = wanted.channel;
            self.count = @max(self.count, index + 1);
        } else if (index < self.count) {
            self.count -= 1;
            self.list[index] = self.list[self.count];
        }
    }
};

/// The channel, or the savepoint, that `sql` names behind `command`, or null when it is another command. A name in
/// quotes is as it is written, and one without them is in small letters.
pub fn name_behind(sql: []const u8, command: []const u8) ?Name {
    if (!std.mem.startsWith(u8, sql, command) or sql.len == command.len) return null;
    const text = sql[command.len..];
    var name: Name = .init("");
    if (text[0] != '"') return .init(text);
    var is_escape = false;
    for (text[1 .. text.len - 1]) |byte| {
        is_escape = byte == '"' and !is_escape;
        if (is_escape) continue;
        name.bytes[name.len] = byte;
        name.len += 1;
    }
    return if (text[text.len - 1] == '"' and !is_escape) name else null;
}

/// The transaction commits. A session that starts to listen receives the notices of that transaction too.
pub fn commit(server: *Server) void {
    const pending = &server.work.changes.channels;
    for (pending.changes[0..pending.change_count]) |*change| server.channels.change(change, server.database.notice_count);
    for (pending.notices[0..pending.notice_count]) |*notice| server.database.notify(notice.channel, notice.payload, server.options.process_id);
}

/// Sends what the session has not received. A session in a transaction waits until the end of it.
pub fn send_notifications(server: *Server) void {
    const database = server.database;
    if (server.channels.count == 0) return;
    for (database.notices[server.channels.seen..database.notice_count]) |*notice| {
        if (server.channels.has(notice.channel)) server.send(server_message.notification_response, .{ notice.process_id, notice.channel, notice.payload });
    }
    server.channels.seen = database.notice_count;
}

/// Whether another session notified this one, which runs nothing and is in no transaction.
pub fn has_pending(server: *const Server) bool {
    const work = &server.work;
    const is_waiting = server.phase == .ready and work.wait == null and work.query == null and work.transaction == .idle and !server.is_skipping;
    return is_waiting and server.channels.count > 0 and server.channels.seen < server.database.notice_count;
}

/// A session that waits for its client says at once what is new. Returns whether there was something.
pub fn send_at_once(server: *Server) bool {
    if (!has_pending(server)) return false;
    send_notifications(server);
    server.flush();
    return true;
}

const testing = std.testing;

test "the name of a channel is read as SQL" {
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ "LISTEN \"Jobs\"", "Jobs" }, .{ "LISTEN jobs", "jobs" }, .{ "LISTEN \"a\"\"b\"", "a\"b" }, .{ "LISTEN \"a\"\"", null }, .{ "LISTEN ", null }, .{ "UNLISTEN \"a\"", null },
    };
    for (&cases) |*case| {
        const name = name_behind(case[0], "LISTEN ");
        try testing.expectEqual(case[1] == null, name == null);
        if (name) |*found| try testing.expect(found.is(case[1].?));
    }
}

test "a session receives what came after its first LISTEN" {
    var channels: Channels = .{};
    channels.change(&.{ .channel = .init("a"), .is_listen = true }, 1);
    channels.change(&.{ .channel = .init("b"), .is_listen = true }, 2);
    try testing.expectEqual(1, channels.seen);
}

test "a session keeps the channels that it still listens to" {
    var channels: Channels = .{};
    for ([_][]const u8{ "a", "b", "a", "c" }) |channel| channels.change(&.{ .channel = .init(channel), .is_listen = true }, 1);
    try testing.expectEqual(3, channels.count);
    for ([_][]const u8{ "a", "d" }) |channel| channels.change(&.{ .channel = .init(channel), .is_listen = false }, 1);
    try testing.expect(channels.has("b") and channels.has("c") and !channels.has("a"));
    try testing.expectEqual(2, channels.count);
}
