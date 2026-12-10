const std = @import("std");
const CoreError = @import("error.zig").CoreError;

/// A pressure reading in hundredths of a kilopascal.
///
/// The wire value from Civet is a signed 16-bit integer in that unit, so
/// converting through a float is only done at the API boundary.
pub const Pressure = struct {
    centi_kpa: i16,

    pub fn fromCentiKpa(value: i16) Pressure {
        return .{ .centi_kpa = value };
    }

    pub fn fromKpa(value: f64) CoreError!Pressure {
        if (!std.math.isFinite(value)) return error.InvalidPressure;
        const scaled = @round(value * 100.0);
        if (scaled < @as(f64, @floatFromInt(std.math.minInt(i16))) or
            scaled > @as(f64, @floatFromInt(std.math.maxInt(i16))))
        {
            return error.InvalidPressure;
        }
        return .{ .centi_kpa = @intFromFloat(scaled) };
    }

    pub fn asCentiKpa(self: Pressure) i16 {
        return self.centi_kpa;
    }

    pub fn asKpa(self: Pressure) f64 {
        return @as(f64, @floatFromInt(self.centi_kpa)) / 100.0;
    }

    pub fn eql(a: Pressure, b: Pressure) bool {
        return a.centi_kpa == b.centi_kpa;
    }
};

test "pressure preserves fixed point values" {
    try std.testing.expectEqual(@as(i16, 1234), (try Pressure.fromKpa(12.34)).asCentiKpa());
    try std.testing.expectError(error.InvalidPressure, Pressure.fromKpa(std.math.nan(f64)));
}
