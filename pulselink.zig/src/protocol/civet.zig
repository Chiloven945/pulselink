const std = @import("std");
const core = @import("pulselink_core");
const ProtocolError = @import("error.zig").ProtocolError;

pub fn report(enabled: bool, color: u8) [17]u8 {
    return [3]u8{ 0x50, color, if (enabled) 0xD0 else 0 } ++ @as([14]u8, @splat(0));
}

pub fn configure(reset: bool, orientation: ?u8) ProtocolError![13]u8 {
    if (orientation) |value| {
        if (value != 1 and value != 3) return error.ValueOutOfRange;
    }
    var bytes: [13]u8 = @splat(0);
    bytes[0] = 0x66;
    bytes[10] = orientation orelse 0;
    bytes[12] = if (reset) 2 else 0;
    return bytes;
}

pub const PressureReport = struct {
    color: u8,
    pressure: core.Pressure,

    pub fn decode(bytes: []const u8) ProtocolError!PressureReport {
        if (bytes.len != 17) return error.InvalidLength;
        if (bytes[0] != 0xD0) return error.InvalidHeader;
        return .{
            .color = bytes[1],
            .pressure = .fromCentiKpa(std.mem.readInt(i16, bytes[8..10], .little)),
        };
    }
};
