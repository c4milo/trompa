//! The names of the endpoints, over a resolver that runs on the same loop, such as cocuyo's `cocuyo_rotor`. Each
//! name is asked for its IPv6 and for its IPv4 addresses, and the pool gets both.
const std = @import("std");
const assert = std.debug.assert;
const trompa = @import("trompa");
const constants = @import("constants.zig");
const limits = @import("limits.zig");

/// One name that a connection waits for. `Handle` names a question to the resolver.
pub fn Name(comptime Handle: type) type {
    return struct {
        const Self = @This();

        /// The questions that have no answer yet.
        questions: [constants.families_count]?Handle = @splat(null),
        addresses: [constants.families_count][limits.family_addresses_max]trompa.Address = undefined,
        counts: [constants.families_count]usize = @splat(0),

        pub fn is_waiting(self: *const Self) bool {
            for (self.questions) |question| if (question != null) return true;
            return false;
        }

        /// Writes the addresses to `found`, one of each family in turn. So a family that leads nowhere costs one
        /// try before the other one gets its own.
        pub fn write_addresses(self: *const Self, found: []trompa.Address) []const trompa.Address {
            assert(!self.is_waiting());
            var count: usize = 0;
            for (0..limits.family_addresses_max) |place| {
                for (&self.addresses, self.counts) |*addresses, family_count| {
                    if (place >= family_count or count == found.len) continue;
                    found[count] = addresses[place];
                    count += 1;
                }
            }
            return found[0..count];
        }
    };
}

/// What a question to the resolver is. A program without a resolver has none.
pub fn HandleOf(comptime Resolver: type) type {
    if (Resolver == void) return void;
    return @typeInfo(@typeInfo(@TypeOf(Resolver.start)).@"fn".return_type.?).error_union.payload;
}

/// Asks for both families. Returns false when no question is left to wait for: the text is no name, or the resolver
/// has no space.
pub fn start(resolver: anytype, name: anytype, text: []const u8, now_ns: u64) bool {
    assert(!name.is_waiting());
    name.* = .{};
    // The type of a question comes from the resolver, so the program's build gives trompa no cocuyo.
    const Question = @typeInfo(@typeInfo(@TypeOf(@TypeOf(resolver.*).start)).@"fn".params[1].type.?).pointer.child;
    inline for (.{ .aaaa, .a }, &name.questions) |kind, *question| {
        if (Question.parse(text, kind)) |asked| {
            question.* = resolver.start(&asked, now_ns) catch null;
        } else |_| {}
    }
    return name.is_waiting();
}

/// Ends the questions. The resolver still gives a result for each, which finds no name.
pub fn cancel(resolver: anytype, name: anytype, now_ns: u64) void {
    assert(name.is_waiting());
    const questions = name.questions;
    name.questions = @splat(null);
    for (questions) |question| if (question) |handle| resolver.cancel(handle, now_ns);
    assert(!name.is_waiting());
}

/// Keeps a result of the resolver. Returns the name that has all its answers now, or null.
pub fn keep(names: anytype, result: anytype) ?usize {
    for (names, 0..) |*name, index| {
        for (&name.questions, &name.addresses, &name.counts) |*question, *addresses, *count| {
            const handle = question.* orelse continue;
            if (handle != result.handle) continue;
            question.* = null;
            count.* = if (result.outcome == .answer) copy(result.outcome.answer.addresses, addresses) else 0;
            return if (name.is_waiting()) null else index;
        }
    }
    return null;
}

fn copy(from: anytype, addresses: *[limits.family_addresses_max]trompa.Address) usize {
    const count = @min(from.len, addresses.len);
    for (from[0..count], addresses[0..count]) |*address, *place| {
        place.* = .{ .family = if (address.family == .ipv4) .ipv4 else .ipv6, .bytes = address.octets };
    }
    return count;
}
