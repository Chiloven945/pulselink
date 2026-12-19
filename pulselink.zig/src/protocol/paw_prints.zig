const std = @import("std");
const core = @import("pulselink_core");
const ProtocolError = @import("error.zig").ProtocolError;

pub const Trigger = union(enum) {
    none,
    raw_sensor,
    random_reaction: struct {
        event_id: u8,
        min_delay: u16,
        max_delay: u16,
        seconds: u16,
        increase_rate: u8,
        decrease_on_release: u8,
        decrease_rate: u8,
        increase_on_activation: u8,
    },
    probability: struct {
        events: [6]struct { id: u8, probability: u8 },
        cooldown_seconds: u16,
    },
    external_voltage: struct {
        event_id: u8,
        high_impedance: bool,
        lower: u8,
        upper: u8,
        range: u8,
    },

    pub fn encode(self: Trigger, color: u8) ProtocolError![17]u8 {
        var bytes: [17]u8 = @splat(0);
        bytes[0] = 0x50;
        bytes[1] = color;
        switch (self) {
            .none => {},
            .raw_sensor => bytes[2..4].* = .{ 0xD0, 1 },
            .random_reaction => |r| {
                if (r.min_delay > r.max_delay) return error.InvalidParameters;
                bytes[2..4].* = .{ 3, r.event_id };
                std.mem.writeInt(u16, bytes[4..6], r.min_delay, .little);
                std.mem.writeInt(u16, bytes[6..8], r.max_delay, .little);
                std.mem.writeInt(u16, bytes[8..10], r.seconds, .little);
                bytes[10..14].* = .{ r.increase_rate, r.decrease_on_release, r.decrease_rate, r.increase_on_activation };
            },
            .probability => |p| {
                bytes[2] = 4;
                for (p.events, 0..) |event, i| {
                    bytes[3 + 2 * i] = event.id;
                    bytes[4 + 2 * i] = event.probability;
                }
                std.mem.writeInt(u16, bytes[15..17], p.cooldown_seconds, .little);
            },
            .external_voltage => |v| {
                bytes[2..8].* = .{ 15, v.event_id, @intFromBool(v.high_impedance), v.lower, v.upper, v.range };
            },
        }
        return bytes;
    }
};

pub const Event = struct { color: u8, event_id: u8, parameter: u8 };
pub const Sensor = struct {
    color: u8,
    sequence: u8,
    button: u8,
    acceleration: u8,
    x: i8,
    y: i8,
    z: i8,
    voltage: u8,
};

pub const Message = union(enum) {
    info: struct { color: u8, device_type: u8, battery: core.BatteryLevel },
    activated: Event,
    deactivated: struct { color: u8, event_id: u8 },
    parameter: Event,
    sensor: Sensor,
    angles: [6]i8,

    pub fn decode(bytes: []const u8) ProtocolError!Message {
        if (bytes.len == 0) return error.InvalidLength;
        const len: usize = switch (bytes[0]) {
            0x51, 0x5A, 0x5C => 4,
            0x5B => 3,
            0xD0 => 9,
            0xF1 => 14,
            else => return error.InvalidHeader,
        };
        if (bytes.len != len) return error.InvalidLength;
        switch (bytes[0]) {
            0x51 => return .{ .info = .{
                .color = bytes[1],
                .device_type = bytes[2],
                .battery = core.BatteryLevel.init(bytes[3]) catch return error.ValueOutOfRange,
            } },
            0x5A, 0x5C => {
                const e = Event{ .color = bytes[1], .event_id = bytes[2], .parameter = bytes[3] };
                return if (bytes[0] == 0x5A) .{ .activated = e } else .{ .parameter = e };
            },
            0x5B => return .{ .deactivated = .{ .color = bytes[1], .event_id = bytes[2] } },
            0xD0 => return .{ .sensor = .{
                .color = bytes[1],
                .sequence = bytes[2],
                .button = bytes[3],
                .acceleration = bytes[4],
                .x = @bitCast(bytes[5]),
                .y = @bitCast(bytes[6]),
                .z = @bitCast(bytes[7]),
                .voltage = bytes[8],
            } },
            0xF1 => {
                if (bytes[1] != 0x61) return error.InvalidHeader;
                var angles: [6]i8 = undefined;
                for (&angles, 0..) |*angle, i| {
                    const raw = std.mem.readInt(i16, bytes[2 + 2 * i ..][0..2], .little);
                    angle.* = @intCast(std.math.clamp(@divTrunc(raw, 2), -128, 127));
                }
                return .{ .angles = angles };
            },
            else => unreachable,
        }
    }
};
