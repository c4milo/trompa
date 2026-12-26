//! How far a replication is: what the program has stored, what came, and where the next session starts (docs/design.md
//! §4, "Logical replication"). These are the rules of the client in spec/tla/replicate/Replicate.tla, and the names are
//! the same.
const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const Position = core.Position;

/// The start of a log. No commit ends here.
pub const log_start: Position = @enumFromInt(0);
/// Behind each place that a server can have.
pub const log_end: Position = @enumFromInt(std.math.maxInt(u64));

/// What a server says before it sends changes.
pub const Server = struct {
    /// What the slot has confirmed, on whichever server it was.
    slot: Position,
    /// How far the log of the server goes.
    end: Position,
    /// How much of the log of the last session is in this one. A new primary can lack the end of it.
    shared: Position = log_end,
};

pub const Place = struct {
    /// Whether the replication has had no session.
    is_first: bool = true,
    /// The last commit that the program has stored.
    confirmed: Position,
    /// The last commit that came.
    given: Position,
    /// The last place that the server said when it had nothing to send.
    seen: Position = log_start,
    /// The last place that the slot can have from this client, or from the run of the program before it.
    reported: Position = log_start,

    /// `after` is the last position that the program stored in an earlier run.
    pub fn init(after: ?Position) Place {
        const stored = after orelse log_start;
        return .{ .confirmed = stored, .given = stored };
    }

    /// What the client tells the server that it has stored. A place that the server said with nothing to send counts once
    /// the program has confirmed each commit that came. So a slot whose tables are quiet holds back no log.
    pub fn flush_position(self: *const Place) Position {
        return if (self.confirmed.includes(self.given)) later(self.confirmed, self.seen) else self.confirmed;
    }

    /// The client tells the server what it has stored.
    pub fn say(self: *Place) Position {
        self.reported = later(self.reported, self.flush_position());
        return self.flush_position();
    }

    /// Notes what the program has stored. A position that is not later than the last one says nothing new. False for a
    /// position behind each commit that came: the program cannot have it from here.
    pub fn confirm(self: *Place, position: Position) bool {
        if (!self.given.includes(position)) return false;
        self.confirmed = later(self.confirmed, position);
        return true;
    }

    /// The program gets a commit that ends here. After a new session, it can be one that came before.
    pub fn give(self: *Place, commit_end: Position) void {
        self.given = later(self.given, commit_end);
    }

    /// The server has sent all that lies before `position`.
    pub fn see(self: *Place, position: Position) void {
        self.seen = later(self.seen, position);
    }

    /// Whether the server can go on from here without a gap. False says that changes are missing.
    pub fn can_start(self: *const Place, server: *const Server) bool {
        // An earlier run can have told the server more than the program has. So the first session cannot ask this. The others
        // compare the slot with what the client said, because it says less once another commit has come.
        const is_same_slot = self.is_first or self.reported.includes(server.slot);
        const has_what_came = server.end.includes(self.given) and server.shared.includes(self.given);
        return is_same_slot and has_what_came;
    }

    /// Where the next session starts. What another server said with nothing to send counts only as far as the two logs are
    /// the same.
    pub fn start(self: *Place, server: *const Server) Position {
        assert(self.can_start(server));
        if (self.is_first) self.reported = server.slot;
        self.is_first = false;
        self.seen = earlier(self.seen, earlier(server.shared, server.end));
        return self.flush_position();
    }
};

fn later(one: Position, other: Position) Position {
    return if (one.includes(other)) one else other;
}

fn earlier(one: Position, other: Position) Position {
    return if (one.includes(other)) other else one;
}

// Tests.

const testing = std.testing;

fn at(place: u64) Position {
    return @enumFromInt(place);
}

fn server_at(slot: u64, end: u64) Server {
    return .{ .slot = at(slot), .end = at(end) };
}

test "a quiet log is confirmed only when each commit is" {
    var place: Place = .init(null);
    place.see(at(5));
    try testing.expectEqual(at(5), place.flush_position());
    place.give(at(8));
    place.see(at(12));
    try testing.expectEqual(at(0), place.flush_position());
    try testing.expect(place.confirm(at(8)));
    try testing.expectEqual(at(12), place.flush_position());
    // An older place of the server says nothing new.
    place.see(at(11));
    try testing.expectEqual(at(12), place.flush_position());
}

test "a program confirms what came, and an earlier position changes nothing" {
    var place: Place = .init(at(3));
    try testing.expect(place.confirm(at(3)) and !place.confirm(at(4)));
    place.give(at(6));
    place.give(at(9));
    try testing.expect(place.confirm(at(6)) and place.confirm(at(5)));
    try testing.expectEqual(at(6), place.flush_position());
    try testing.expect(!place.confirm(at(10)));
}

test "a slot that somebody made again is refused, but not by the first session" {
    var place: Place = .init(at(3));
    try testing.expect(place.can_start(&server_at(7, 9)));
    try testing.expectEqual(at(3), place.start(&server_at(7, 9)));
    try testing.expect(place.can_start(&server_at(7, 9)) and !place.can_start(&server_at(8, 9)));
}

test "a slot is the same one when a commit came after the client confirmed a quiet log" {
    var place: Place = .init(null);
    _ = place.start(&server_at(0, 9));
    place.see(at(7));
    try testing.expectEqual(at(7), place.say());
    place.give(at(8));
    try testing.expectEqual(at(0), place.say());
    try testing.expect(place.can_start(&server_at(7, 9)) and !place.can_start(&server_at(8, 9)));
}

test "a server that lacks a commit is refused, and one that lacks only quiet log is not" {
    var place: Place = .init(at(4));
    try testing.expect(!place.can_start(&server_at(0, 3)));
    _ = place.start(&server_at(0, 4));
    try testing.expectEqual(at(4), place.say());
    place.give(at(6));
    try testing.expect(place.confirm(at(6)));
    place.see(at(9));
    try testing.expect(!place.can_start(&.{ .slot = at(4), .end = at(20), .shared = at(5) }));
    const server: Server = .{ .slot = at(4), .end = at(20), .shared = at(7) };
    try testing.expect(place.can_start(&server));
    try testing.expectEqual(at(7), place.start(&server));
}
