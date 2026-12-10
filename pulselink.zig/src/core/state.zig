const std = @import("std");
const channel = @import("channel.zig");
const intensity = @import("intensity.zig");
const battery = @import("battery.zig");
const observed = @import("observed.zig");

pub const Channel = channel.Channel;
pub const ChannelMap = channel.ChannelMap;
pub const Intensity = intensity.Intensity;
pub const BatteryLevel = battery.BatteryLevel;
pub const Observed = observed.Observed;

pub const ConnectionState = enum {
    disconnected,
    connecting,
    initializing,
    ready,
    degraded,
    reconnecting,
    closing,
};

pub const ChannelState = struct {
    intensity: Observed(Intensity) = .unknown,
    soft_limit: Observed(Intensity) = .unknown,
};

pub const DeviceState = struct {
    connection: ConnectionState = .disconnected,
    battery: Observed(BatteryLevel) = .unknown,
    channels: ChannelMap(ChannelState) = .{
        .a = .{},
        .b = .{},
    },
    updated_at_ns: i96 = 0,

    pub fn init(connection: ConnectionState) DeviceState {
        return .{ .connection = connection };
    }

    pub fn touch(self: *DeviceState, now_ns: i96) void {
        self.updated_at_ns = now_ns;
    }
};

test "fresh device state uses unknown, not zero" {
    const state = DeviceState.init(.disconnected);
    try std.testing.expect(state.channels.a.intensity.value() == null);
    try std.testing.expect(state.battery.value() == null);
}
