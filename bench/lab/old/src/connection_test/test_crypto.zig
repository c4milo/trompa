//! The crypto of the tests that log in.
const stdx = @import("stdx");

fn fill_with_zeros(_: *anyopaque, buffer: []u8) void {
    @memset(buffer, 0);
}

/// Its source gives zeros, and no call of these tests draws from it.
pub fn context() stdx.crypto.Context {
    return stdx.crypto.init(stdx.platform.CpuFeatures.detect(), .{ .ptr = undefined, .fillFn = fill_with_zeros });
}
