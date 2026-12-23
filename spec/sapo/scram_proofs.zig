//! sapo's proofs of `scram`: what reads the server's two messages. The server is not proved yet when it sends
//! them. Each proof covers a message of any length up to the bound, with any bytes.
const sapo = @import("sapo");
const server_message = @import("scram").server_message;

const input_bytes_max = 64;

fn stays_in(index: usize, bytes: []const u8) bool {
    return index <= bytes.len;
}

fn comes_to_the_end(index: usize, bytes: []const u8) usize {
    return bytes.len - index;
}

const value_len_contract = sapo.Contract(server_message.value_len, struct {
    pub fn ensures(result: usize, bytes: []const u8) bool {
        return result <= bytes.len and (result == bytes.len or bytes[result] == ',');
    }
});

const value_len_loop = sapo.loop_invariant(server_message.value_len, stays_in, .{
    .values = &.{ "index", "bytes" },
    .decreases = comes_to_the_end,
});
const is_printable_loop = sapo.loop_invariant(server_message.is_printable, stays_in, .{
    .values = &.{ "index", "text" },
    .decreases = comes_to_the_end,
});
const parse_count_loop = sapo.loop_invariant(server_message.parse_count, stays_in, .{
    .values = &.{ "index", "text" },
    .decreases = comes_to_the_end,
});

pub const proof_a_value_ends_at_a_comma_or_at_the_end_options: sapo.Options = .{
    .contract = value_len_contract.checked,
    .loop_invariants = &.{value_len_loop},
};
pub fn proof_a_value_ends_at_a_comma_or_at_the_end() void {
    value_len_contract.check(.{sapo.any_new_slice(u8, input_bytes_max)});
}

/// Whether `part` lies in `whole`.
fn lies_in(part: []const u8, whole: []const u8) bool {
    const start = @intFromPtr(whole.ptr);
    const at = @intFromPtr(part.ptr);
    return at >= start and part.len <= whole.len and at - start <= whole.len - part.len;
}

pub const proof_the_first_message_is_read_in_its_bytes_options: sapo.Options = .{
    .loop_invariants = &.{ value_len_loop, is_printable_loop, parse_count_loop },
};
pub fn proof_the_first_message_is_read_in_its_bytes() void {
    const message = sapo.any_new_slice(u8, input_bytes_max);
    const first = server_message.parse_first(message) catch return;
    sapo.assert(lies_in(first.nonce, message) and lies_in(first.salt, message), "each field lies in the message");
    sapo.assert(first.nonce.len > 0 and first.salt.len > 0, "no field is empty");
    sapo.assert(first.iterations > 0, "a login has an iteration");
}

pub const proof_the_final_message_is_read_in_its_bytes_options: sapo.Options = .{
    .loop_invariants = &.{value_len_loop},
};
pub fn proof_the_final_message_is_read_in_its_bytes() void {
    const message = sapo.any_new_slice(u8, input_bytes_max);
    const text = switch (server_message.parse_final(message) catch return) {
        .signature => |text| text,
        .failure => |text| text,
    };
    sapo.assert(text.len > 0 and lies_in(text, message), "the field lies in the message");
}

pub const proof_a_count_never_overflows_options: sapo.Options = .{ .loop_invariants = &.{parse_count_loop} };
pub fn proof_a_count_never_overflows() void {
    const text = sapo.any_new_slice(u8, input_bytes_max);
    const count = server_message.parse_count(text) catch return;
    sapo.assert(count > 0 and text.len > 0, "a count has a digit and is not zero");
}
