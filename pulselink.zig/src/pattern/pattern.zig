const std = @import("std");
const PatternError = @import("error.zig").PatternError;
const frame = @import("frame.zig");
const timeline = @import("timeline.zig");

pub const StereoFrame = frame.StereoFrame;
pub const Timeline = timeline.Timeline;

/// A non-empty sequence of stereo frames with an optional loop.
pub const Pattern = struct {
    allocator: std.mem.Allocator,
    frames: []StereoFrame,
    looped: bool,

    pub fn init(
        allocator: std.mem.Allocator,
        frames: []const StereoFrame,
        looped: bool,
    ) (PatternError || std.mem.Allocator.Error)!Pattern {
        if (frames.len == 0) return error.Empty;
        const owned = try allocator.dupe(StereoFrame, frames);
        return .{
            .allocator = allocator,
            .frames = owned,
            .looped = looped,
        };
    }

    /// Takes ownership of `frames`.
    pub fn fromOwnedSlice(
        allocator: std.mem.Allocator,
        frames: []StereoFrame,
        looped: bool,
    ) PatternError!Pattern {
        if (frames.len == 0) return error.Empty;
        return .{
            .allocator = allocator,
            .frames = frames,
            .looped = looped,
        };
    }

    pub fn deinit(self: *Pattern) void {
        self.allocator.free(self.frames);
        self.* = undefined;
    }

    pub fn timelineView(self: *const Pattern) Timeline {
        return .{ .frames = self.frames };
    }

    pub fn frameAtElapsed(self: *const Pattern, elapsed_ms: u64) ?*const StereoFrame {
        if (self.looped) {
            if (self.frames.len == 0) return null;
            const index = timeline.frameIndex(elapsed_ms) % self.frames.len;
            return &self.frames[index];
        }
        return self.timelineView().frameAtElapsed(elapsed_ms);
    }

    pub fn len(self: *const Pattern) usize {
        return self.frames.len;
    }
};

/// Playback cursor over a pattern.
pub const PatternCursor = struct {
    elapsed_ms: u64 = 0,
    frame_index: ?usize = 0,

    pub fn reset(self: *PatternCursor) void {
        self.* = .{};
    }

    pub fn advance(self: *PatternCursor, pattern: *const Pattern, delta_ms: u64) ?usize {
        self.elapsed_ms +%= delta_ms;
        const raw = timeline.frameIndex(self.elapsed_ms);
        if (pattern.looped) {
            const index = raw % pattern.frames.len;
            self.frame_index = index;
            return index;
        }
        if (raw < pattern.frames.len) {
            self.frame_index = raw;
            return raw;
        }
        self.frame_index = null;
        return null;
    }
};

test "pattern copies frames and loops" {
    const silent = StereoFrame.silent();
    var pattern = try Pattern.init(std.testing.allocator, &.{ silent, silent }, true);
    defer pattern.deinit();
    try std.testing.expect(pattern.frameAtElapsed(250) != null);
    try std.testing.expectEqual(@as(usize, 2), pattern.len());
}

test "cursor ends for non-looping patterns" {
    const silent = StereoFrame.silent();
    var pattern = try Pattern.init(std.testing.allocator, &.{ silent, silent }, false);
    defer pattern.deinit();
    var cursor = PatternCursor{};
    try std.testing.expectEqual(@as(?usize, 1), cursor.advance(&pattern, 100));
    try std.testing.expectEqual(@as(?usize, null), cursor.advance(&pattern, 100));
}
