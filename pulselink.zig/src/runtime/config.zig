const std = @import("std");
const core = @import("pulselink_core");

pub const SafetyPolicy = struct {
    max_intensity: core.ChannelMap(core.Intensity) = .init(core.Intensity.max, core.Intensity.max),
    max_delta: ?core.ChannelMap(core.IntensityDelta) = null,
    allow_temporary: bool = true,
    require_soft_limit: bool = false,
};

pub const ReconnectPolicy = struct {
    enabled: bool = true,
    max_attempts: u32 = 5,
    initial_backoff: std.Io.Duration = .fromMilliseconds(500),
    max_backoff: std.Io.Duration = .fromSeconds(30),
    jitter: bool = true,
};

pub const CoyoteV3Balance = struct {
    frequency: core.ChannelMap(u8) = .init(128, 128),
    intensity: core.ChannelMap(u8) = .init(128, 128),
};

pub const Config = struct {
    ack_timeout: std.Io.Duration = .fromSeconds(1),
    tick_interval: std.Io.Duration = .fromMilliseconds(100),
    lag_threshold: std.Io.Duration = .fromMilliseconds(500),
    safety: SafetyPolicy = .{},
    reconnect: ReconnectPolicy = .{},
    initial_soft_limit: core.ChannelMap(core.Intensity) = .init(core.Intensity.max, core.Intensity.max),
    balance: ?CoyoteV3Balance = null,
    command_capacity: usize = 64,
    event_capacity: usize = 64,
};

test "defaults are safe and explicit" {
    const config = Config{};
    try std.testing.expectEqual(@as(u8, 200), config.initial_soft_limit.a.value());
    try std.testing.expect(config.reconnect.enabled);
}
