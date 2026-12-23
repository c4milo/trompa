//! Every case, in the order of the table.
const std = @import("std");
const Case = @import("case.zig").Case;
const Program = @import("program.zig").Program;

const decode_cases = @import("decode_cases.zig");

pub const decodes_fixed = decode_cases.fixed;
pub const decodes_in_place = decode_cases.in_place;
pub const requests = @import("query_cases.zig").all ++ @import("load_cases.zig").all ++ @import("connect_cases.zig").all;
pub const all = decode_cases.all ++ requests;

// Tests.

const testing = std.testing;
const memory = struct {
    var program: Program = undefined;
};

test "each case runs from its recording, round after round" {
    for (all) |case| {
        case.setup(&memory.program);
        for (0..3) |_| case.run(&memory.program);
    }
}

test "no two cases share a name" {
    for (all, 1..) |case, next| {
        for (all[next..]) |other| try testing.expect(!std.mem.eql(u8, case.name, other.name));
    }
}
