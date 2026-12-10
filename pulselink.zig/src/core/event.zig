const channel = @import("channel.zig");
const intensity = @import("intensity.zig");
const battery = @import("battery.zig");
const state = @import("state.zig");
const observed = @import("observed.zig");

pub const Channel = channel.Channel;
pub const Intensity = intensity.Intensity;
pub const BatteryLevel = battery.BatteryLevel;
pub const Observed = observed.Observed;
pub const ConnectionState = state.ConnectionState;

pub const IntensitySource = enum {
    user,
    device,
    unknown,
};

pub const DeviceEvent = union(enum) {
    connection_changed: ConnectionState,
    battery_changed: BatteryLevel,
    intensity_changed: struct {
        channel: Channel,
        intensity: Observed(Intensity),
        source: IntensitySource,
    },
    settings_changed,
    error_name: []const u8,
};

test "event payload is copyable" {
    const event = DeviceEvent{ .connection_changed = .ready };
    const copy = event;
    try @import("std").testing.expect(copy == .connection_changed);
}
