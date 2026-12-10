const pattern = @import("pulselink_pattern");
const ProtocolError = @import("../../error.zig").ProtocolError;

/// Converts a pulse interval to the Coyote V3 wire value in 10..240.
pub fn encodeInterval(interval: pattern.PulseInterval) u8 {
    const millis = interval.value();
    return switch (millis) {
        10...100 => @intCast(millis),
        101...600 => @intCast((millis - 100) / 5 + 100),
        601...1000 => @intCast((millis - 600) / 10 + 200),
        else => 10,
    };
}

/// Converts a wire value back to the lower bound of its interval range.
pub fn decodeWireFrequency(value: u8) ProtocolError!pattern.PulseInterval {
    const millis: u16 = switch (value) {
        10...100 => value,
        101...200 => 100 + (@as(u16, value) - 100) * 5,
        201...240 => 600 + (@as(u16, value) - 200) * 10,
        else => return error.ValueOutOfRange,
    };
    return pattern.PulseInterval.init(millis) catch error.ValueOutOfRange;
}

test "forward frequency mapping" {
    try @import("std").testing.expectEqual(@as(u8, 10), encodeInterval(try pattern.PulseInterval.init(10)));
    try @import("std").testing.expectEqual(@as(u8, 100), encodeInterval(try pattern.PulseInterval.init(100)));
    try @import("std").testing.expectEqual(@as(u8, 102), encodeInterval(try pattern.PulseInterval.init(110)));
    try @import("std").testing.expectEqual(@as(u8, 200), encodeInterval(try pattern.PulseInterval.init(600)));
    try @import("std").testing.expectEqual(@as(u8, 240), encodeInterval(try pattern.PulseInterval.init(1000)));
}

test "reverse frequency mapping" {
    try @import("std").testing.expectEqual(@as(u16, 10), (try decodeWireFrequency(10)).value());
    try @import("std").testing.expectEqual(@as(u16, 105), (try decodeWireFrequency(101)).value());
    try @import("std").testing.expectEqual(@as(u16, 610), (try decodeWireFrequency(201)).value());
    try @import("std").testing.expectError(error.ValueOutOfRange, decodeWireFrequency(9));
}
