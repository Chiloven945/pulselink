const channel = @import("channel.zig");
const intensity = @import("intensity.zig");

pub const ChannelSet = packed struct(u8) {
    a: bool = false,
    b: bool = false,
    _padding: u6 = 0,

    pub const both: ChannelSet = .{ .a = true, .b = true };

    pub fn has(self: ChannelSet, ch: channel.Channel) bool {
        return switch (ch) {
            .a => self.a,
            .b => self.b,
        };
    }
};

pub const IntensityCapabilities = struct {
    min: intensity.Intensity = intensity.Intensity.min,
    max: intensity.Intensity = intensity.Intensity.max,
};

pub const WaveformCapabilities = struct {
    min_interval_ms: u16 = 10,
    max_interval_ms: u16 = 1000,
    max_pulse_intensity: u8 = 100,
};

pub const DeviceCapabilities = struct {
    channels: ChannelSet = .both,
    intensity: IntensityCapabilities = .{},
    waveform: WaveformCapabilities = .{},
};

test "channel set" {
    try @import("std").testing.expect(ChannelSet.both.has(.a));
    try @import("std").testing.expect(ChannelSet.both.has(.b));
}
