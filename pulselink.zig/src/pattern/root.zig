pub const error_mod = @import("error.zig");
pub const sample = @import("sample.zig");
pub const frame = @import("frame.zig");
pub const timeline = @import("timeline.zig");
pub const pattern = @import("pattern.zig");

pub const PatternError = error_mod.PatternError;
pub const PulseInterval = sample.PulseInterval;
pub const PulseIntensity = sample.PulseIntensity;
pub const PulseSample = sample.PulseSample;
pub const ChannelFrame = frame.ChannelFrame;
pub const StereoFrame = frame.StereoFrame;
pub const Timeline = timeline.Timeline;
pub const frame_duration_ms = timeline.frame_duration_ms;
pub const Pattern = pattern.Pattern;
pub const PatternCursor = pattern.PatternCursor;

test {
    @import("std").testing.refAllDecls(@This());
}
