const core = @import("pulselink_core");
const protocol = @import("pulselink_protocol");
const config = @import("config.zig");

pub const CoyoteV3Settings = struct {
    soft_limit: core.ChannelMap(core.Intensity),
    frequency_balance: core.ChannelMap(u8),
    intensity_balance: core.ChannelMap(u8),
};

pub const PatternId = u64;

pub const PlayEndReason = enum {
    completed,
    stopped,
    replaced,
    link_lost,
};

pub const PlayOptions = struct {
    replace: bool = false,
};

pub const StopOutcome = enum {
    acknowledged,
    sent,
    best_effort,
};

pub const IntensityChange = struct {
    channel: core.Channel,
    requested: core.Intensity,
    applied: core.Intensity,
};

pub const PatternPlaybackState = struct {
    id: PatternId,
    elapsed_ms: u64,
    frame_index: usize,
    looped: bool,
};

pub const CoyoteV3State = struct {
    common: core.DeviceState = .{},
    settings: core.Observed(CoyoteV3Settings) = .unknown,
    last_b1: ?protocol.coyote.v3.B1Message = null,
    pattern: ?PatternPlaybackState = null,
};

pub fn defaultSettings(cfg: config.Config) CoyoteV3Settings {
    const balance = cfg.balance orelse config.CoyoteV3Balance{};
    return .{
        .soft_limit = cfg.initial_soft_limit,
        .frequency_balance = balance.frequency,
        .intensity_balance = balance.intensity,
    };
}
