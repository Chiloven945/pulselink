const std = @import("std");
const core = @import("pulselink_core");
const PulseInterval = @import("pulselink_pattern").PulseInterval;
const ProtocolError = @import("../error.zig").ProtocolError;

pub const pwm_ab2 = core.Uuid.from16(0x1504);
pub const pwm_a34 = core.Uuid.from16(0x1505);
pub const pwm_b34 = core.Uuid.from16(0x1506);

pub const CoyoteV2Intensity = struct {
    raw: u11,

    pub fn init(raw: u16) ProtocolError!CoyoteV2Intensity {
        return .{ .raw = std.math.cast(u11, raw) orelse return error.ValueOutOfRange };
    }

    pub fn fromDisplay(level: core.Intensity) CoyoteV2Intensity {
        return .{ .raw = @as(u11, level.value()) * 7 };
    }

    pub fn display(self: CoyoteV2Intensity) core.Intensity {
        return .{ .raw = @intCast(@min(200, self.raw / 7)) };
    }
};

pub const PwmAb2 = struct {
    a: CoyoteV2Intensity = .{ .raw = 0 },
    b: CoyoteV2Intensity = .{ .raw = 0 },

    pub fn encode(self: PwmAb2) [3]u8 {
        var bytes: [3]u8 = undefined;
        std.mem.writeInt(u24, &bytes, (@as(u24, self.a.raw) << 11) | self.b.raw, .little);
        return bytes;
    }

    pub fn decode(bytes: []const u8) ProtocolError!PwmAb2 {
        if (bytes.len != 3) return error.InvalidLength;
        const bits = std.mem.readInt(u24, bytes[0..3], .little);
        return .{ .a = .{ .raw = @truncate(bits >> 11) }, .b = .{ .raw = @truncate(bits) } };
    }
};

pub const PwmPulse = struct {
    x: u5,
    y: u10,
    z: u5,

    pub fn fromInterval(interval: PulseInterval, width: u5) PwmPulse {
        const ms = interval.value();
        const x: u5 = @intFromFloat(@max(1, @sqrt(@as(f64, @floatFromInt(ms)) / 1000) * 15));
        return .{ .x = x, .y = @intCast(ms - x), .z = width };
    }

    pub fn toInterval(self: PwmPulse) ProtocolError!PulseInterval {
        return PulseInterval.init(@as(u16, self.x) + self.y) catch error.ValueOutOfRange;
    }

    pub fn encode(self: PwmPulse) [3]u8 {
        var bytes: [3]u8 = undefined;
        std.mem.writeInt(u24, &bytes, self.x | (@as(u24, self.y) << 5) | (@as(u24, self.z) << 15), .little);
        return bytes;
    }

    pub fn decode(bytes: []const u8) ProtocolError!PwmPulse {
        if (bytes.len != 3) return error.InvalidLength;
        const bits = std.mem.readInt(u24, bytes[0..3], .little);
        return .{ .x = @truncate(bits), .y = @truncate(bits >> 5), .z = @truncate(bits >> 15) };
    }
};
