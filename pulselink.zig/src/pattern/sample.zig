const std = @import("std");
const PatternError = @import("error.zig").PatternError;

/// The interval between two electrical pulses, in milliseconds.
pub const PulseInterval = struct {
    millis: u16,

    pub const min: PulseInterval = .{ .millis = 10 };
    pub const max: PulseInterval = .{ .millis = 1000 };

    pub fn init(millis: u16) PatternError!PulseInterval {
        if (millis < min.millis or millis > max.millis) return error.InvalidInterval;
        return .{ .millis = millis };
    }

    pub fn fromHz(hz: f64) PatternError!PulseInterval {
        if (!std.math.isFinite(hz) or hz <= 0.0) return error.InvalidFrequency;
        const millis = @round(1000.0 / hz);
        if (millis < 10.0 or millis > 1000.0) return error.InvalidFrequency;
        return .{ .millis = @intFromFloat(millis) };
    }

    pub fn value(self: PulseInterval) u16 {
        return self.millis;
    }

    pub fn toHz(self: PulseInterval) f64 {
        return 1000.0 / @as(f64, @floatFromInt(self.millis));
    }

    pub fn asDuration(self: PulseInterval) std.Io.Duration {
        return .fromMilliseconds(@intCast(self.millis));
    }
};

/// Relative pulse amplitude, 0..100.
pub const PulseIntensity = struct {
    raw: u8,

    pub const min: PulseIntensity = .{ .raw = 0 };
    pub const max: PulseIntensity = .{ .raw = 100 };

    pub fn init(raw: u8) PatternError!PulseIntensity {
        if (raw > max.raw) return error.InvalidIntensity;
        return .{ .raw = raw };
    }

    pub fn value(self: PulseIntensity) u8 {
        return self.raw;
    }
};

pub const PulseSample = struct {
    interval: PulseInterval,
    intensity: PulseIntensity,

    pub fn init(interval: PulseInterval, intensity: PulseIntensity) PulseSample {
        return .{ .interval = interval, .intensity = intensity };
    }
};

test "interval bounds and hertz conversion" {
    try std.testing.expectEqual(@as(u16, 10), (try PulseInterval.init(10)).value());
    try std.testing.expectEqual(@as(u16, 1000), (try PulseInterval.init(1000)).value());
    try std.testing.expectError(error.InvalidInterval, PulseInterval.init(9));
    try std.testing.expectEqual(@as(u16, 10), (try PulseInterval.fromHz(100.0)).value());
}

test "pulse intensity bounds" {
    try std.testing.expectEqual(@as(u8, 100), (try PulseIntensity.init(100)).value());
    try std.testing.expectError(error.InvalidIntensity, PulseIntensity.init(101));
}
