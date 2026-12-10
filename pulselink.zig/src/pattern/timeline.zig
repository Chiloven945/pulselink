const std = @import("std");
const PatternError = @import("error.zig").PatternError;
const frame = @import("frame.zig");

pub const StereoFrame = frame.StereoFrame;

pub const frame_duration_ms: u64 = 100;

/// A non-owning view of a sequence of 100 ms frames.
pub const Timeline = struct {
    frames: []const StereoFrame,

    pub fn init(frames: []const StereoFrame) PatternError!Timeline {
        if (frames.len == 0) return error.Empty;
        return .{ .frames = frames };
    }

    pub fn frameAtElapsed(self: Timeline, elapsed_ms: u64) ?*const StereoFrame {
        const index = elapsed_ms / frame_duration_ms;
        if (index >= self.frames.len) return null;
        return &self.frames[@intCast(index)];
    }
};

/// Converts elapsed milliseconds to a 100 ms frame index.
pub fn frameIndex(elapsed_ms: u64) usize {
    return @intCast(elapsed_ms / frame_duration_ms);
}

test "timeline lookup" {
    const silent = StereoFrame.silent();
    const frames = [_]StereoFrame{ silent, silent };
    const timeline = try Timeline.init(&frames);
    try std.testing.expect(timeline.frameAtElapsed(50) != null);
    try std.testing.expect(timeline.frameAtElapsed(150) != null);
    try std.testing.expect(timeline.frameAtElapsed(250) == null);
}
