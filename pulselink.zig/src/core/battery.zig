const CoreError = @import("error.zig").CoreError;

/// Battery charge percentage, 0..100.
pub const BatteryLevel = struct {
    raw: u8,

    pub fn init(raw: u8) CoreError!BatteryLevel {
        if (raw > 100) return error.InvalidBattery;
        return .{ .raw = raw };
    }

    pub fn value(self: BatteryLevel) u8 {
        return self.raw;
    }
};

test "battery bounds" {
    try @import("std").testing.expectEqual(@as(u8, 100), (try BatteryLevel.init(100)).value());
    try @import("std").testing.expectError(error.InvalidBattery, BatteryLevel.init(101));
}
