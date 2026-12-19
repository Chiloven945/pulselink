pub const error_mod = @import("error.zig");
pub const uuid = @import("uuid.zig");
pub const address = @import("address.zig");
pub const channel = @import("channel.zig");
pub const intensity = @import("intensity.zig");
pub const pressure = @import("pressure.zig");
pub const battery = @import("battery.zig");
pub const observed = @import("observed.zig");
pub const state = @import("state.zig");
pub const event = @import("event.zig");
pub const capability = @import("capability.zig");
pub const device = @import("device.zig");

pub const CoreError = error_mod.CoreError;
pub const Uuid = uuid.Uuid;
pub const BleAddress = address.BleAddress;
pub const Channel = channel.Channel;
pub const ChannelMap = channel.ChannelMap;
pub const Intensity = intensity.Intensity;
pub const IntensityDelta = intensity.IntensityDelta;
pub const Pressure = pressure.Pressure;
pub const BatteryLevel = battery.BatteryLevel;
pub const Observed = observed.Observed;
pub const ConnectionState = state.ConnectionState;
pub const ChannelState = state.ChannelState;
pub const DeviceState = state.DeviceState;
pub const IntensitySource = event.IntensitySource;
pub const DeviceEvent = event.DeviceEvent;
pub const ChannelSet = capability.ChannelSet;
pub const IntensityCapabilities = capability.IntensityCapabilities;
pub const WaveformCapabilities = capability.WaveformCapabilities;
pub const DeviceCapabilities = capability.DeviceCapabilities;
pub const DeviceKind = device.DeviceKind;
pub const DeviceInfo = device.DeviceInfo;

test {
    @import("std").testing.refAllDecls(@This());
}
