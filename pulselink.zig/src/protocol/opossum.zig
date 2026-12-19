const std = @import("std");
const core = @import("pulselink_core");
const ProtocolError = @import("error.zig").ProtocolError;

pub const Intensities = core.ChannelMap(core.Intensity);
pub const ButtonReport = struct { sequence: u8, buttons: u16 };

pub fn indicator(color: u8, buttons: bool) [3]u8 {
    return .{ 0x50, color, @intFromBool(buttons) };
}

pub fn vibrate(a: [4]u8, b: [4]u8) ProtocolError![20]u8 {
    for (a ++ b) |value| if (value > 100) return error.ValueOutOfRange;
    var bytes: [20]u8 = @splat(0);
    bytes[0] = 0xB0;
    bytes[8..12].* = a;
    bytes[16..20].* = b;
    return bytes;
}

pub fn setIntensity(a: ?core.Intensity, b: ?core.Intensity) [3]u8 {
    return .{ 0xB3, if (a) |i| i.value() else 0xFF, if (b) |i| i.value() else 0xFF };
}

pub fn display(a: core.Intensity, b: core.Intensity) [24]u8 {
    var bytes: [24]u8 = @splat(0xFF);
    bytes[0] = 0xB2;
    bytes[3] = 0;
    bytes[20..24].* = .{ 8, 9, a.value(), b.value() };
    return bytes;
}

pub const Message = union(enum) {
    intensity: Intensities,
    buttons: ButtonReport,

    pub fn decode(bytes: []const u8) ProtocolError!Message {
        if (bytes.len == 0) return error.InvalidLength;
        switch (bytes[0]) {
            0xB3 => {
                if (bytes.len != 3) return error.InvalidLength;
                return .{ .intensity = .{
                    .a = core.Intensity.init(bytes[1]) catch return error.ValueOutOfRange,
                    .b = core.Intensity.init(bytes[2]) catch return error.ValueOutOfRange,
                } };
            },
            0xD0 => {
                if (bytes.len != 16) return error.InvalidLength;
                return .{ .buttons = .{ .sequence = bytes[1], .buttons = std.mem.readInt(u16, bytes[2..4], .little) } };
            },
            else => return error.InvalidHeader,
        }
    }
};
