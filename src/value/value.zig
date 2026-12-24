//! value: the types of docs/design.md §11 in PostgreSQL's binary form, and the statements that use them.
//! It imports `core` for the reader and the writer, and stdx for UTF-8. It knows no message.
pub const constants = @import("constants.zig");
pub const limits = @import("limits.zig");

const stdx = @import("stdx");
const array = @import("array.zig");
const field = @import("field.zig");
pub const numeric = @import("numeric.zig");
pub const replicated = @import("replicated.zig");
const scalar = @import("scalar.zig");
const statement = @import("statement.zig");

pub const Array = array.Array;
pub const Bytes = scalar.Bytes;
pub const CalendarDay = @import("calendar.zig").Day;
pub const Date = @import("date.zig").Date;
pub const Inet = @import("inet.zig").Inet;
pub const Interval = @import("interval.zig").Interval;
pub const Json = scalar.Json;
pub const Jsonb = scalar.Jsonb;
pub const LocalTimestamp = @import("timestamp.zig").LocalTimestamp;
pub const MaybeUnchanged = replicated.MaybeUnchanged;
pub const Numeric = numeric.Numeric;
pub const Time = @import("time.zig").Time;
pub const Timestamp = @import("timestamp.zig").Timestamp;
pub const Uuid = @import("uuid.zig").Uuid;

pub const Load = @import("load.zig").Load;
pub const Notify = @import("notify.zig").Notify;
pub const Replicated = replicated.Replicated;
pub const Statement = statement.Statement;
pub const Description = statement.Description;
pub const Field = field.Field;
pub const column_type_ids = field.column_type_ids;
pub const read_column = field.read_column;
pub const TypeId = @import("type_id.zig").TypeId;
pub const controls_transaction = @import("transaction_control.zig").controls_transaction;
pub const starts_with_command = @import("transaction_control.zig").starts_with_command;
pub const Value = @import("dynamic_value.zig").Value;
pub const ReadError = scalar.ReadError;
pub const WriteError = scalar.WriteError;

comptime {
    // The build links the C of stdx's TLS into each program that has stdx. Zig compiles the hook that the
    // C calls only when a file names stdx. So this module names it, whatever the program uses.
    _ = stdx;
}

test {
    _ = array;
    _ = scalar;
    _ = statement;
    _ = @import("calendar.zig");
    _ = @import("date.zig");
    _ = @import("dynamic_value.zig");
    _ = @import("field.zig");
    _ = @import("inet.zig");
    _ = @import("load.zig");
    _ = @import("notify.zig");
    _ = numeric;
    _ = replicated;
    _ = @import("time.zig");
    _ = @import("timestamp.zig");
    _ = @import("transaction_control.zig");
    _ = @import("type_id.zig");
    _ = @import("uuid.zig");
}
