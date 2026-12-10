const core = @import("pulselink_core");
const ProtocolError = @import("../../error.zig").ProtocolError;

pub fn decodeBattery(bytes: []const u8) ProtocolError!core.BatteryLevel {
    if (bytes.len != 1) return error.InvalidLength;
    return core.BatteryLevel.init(bytes[0]) catch error.ValueOutOfRange;
}

test "battery decode" {
    try @import("std").testing.expectEqual(@as(u8, 0), (try decodeBattery(&.{0})).value());
    try @import("std").testing.expectEqual(@as(u8, 100), (try decodeBattery(&.{100})).value());
    try @import("std").testing.expectError(error.ValueOutOfRange, decodeBattery(&.{101}));
    try @import("std").testing.expectError(error.InvalidLength, decodeBattery(&.{ 1, 2 }));
}
