//! A pool that asks for what a test says.
const trompa = @import("trompa");

/// It gives its operations in one turn, and keeps each result.
pub const ScriptedPool = struct {
    const operations_per_socket_max: usize = 3;
    pub const sockets_max: usize = 6;
    pub const operations_max: usize = operations_per_socket_max * sockets_max;
    pub const addresses_max: usize = 16;

    operations: []const trompa.Operation = &.{},
    deadline_ns: ?u64 = null,
    /// Whether an operation ended after the last turn. Then the pool can have more work now.
    is_turn_due: bool = false,
    /// How many operations ended in each way.
    connected: usize = 0,
    closed_count: usize = 0,
    failed: usize = 0,
    /// The bytes of the last receive and of the last send.
    received: ?usize = null,
    sent: ?usize = null,
    /// The addresses of the last name.
    addresses: [addresses_max]trompa.Address = undefined,
    address_count: usize = 0,

    pub fn has_names(_: *const ScriptedPool) bool {
        return false;
    }

    pub fn turn(self: *ScriptedPool, _: trompa.Now, operations: []trompa.Operation) usize {
        const count = self.operations.len;
        @memcpy(operations[0..count], self.operations);
        self.operations = &.{};
        self.is_turn_due = false;
        return count;
    }

    pub fn complete(self: *ScriptedPool, _: trompa.OperationId, result: *const trompa.Result, _: trompa.Now) void {
        self.is_turn_due = true;
        switch (result.*) {
            .connected => self.connected += 1,
            .closed => self.closed_count += 1,
            .failed => self.failed += 1,
            .resolved => |addresses| {
                self.address_count = addresses.len;
                @memcpy(self.addresses[0..addresses.len], addresses);
            },
            .received => |count| self.received = count,
            .sent => |count| self.sent = count,
        }
    }

    pub fn closed(self: *const ScriptedPool) bool {
        return self.closed_count == sockets_max;
    }

    pub fn turn_deadline(self: *const ScriptedPool) ?u64 {
        return self.deadline();
    }

    pub fn deadline(self: *const ScriptedPool) ?u64 {
        return if (self.is_turn_due) 0 else self.deadline_ns;
    }
};
