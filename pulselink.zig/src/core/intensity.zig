const std = @import("std");
const CoreError = @import("error.zig").CoreError;

/// Logical Coyote V3 / V4 channel intensity, 0..200.
pub const Intensity = struct {
    raw: u8,

    pub const min: Intensity = .{ .raw = 0 };
    pub const max: Intensity = .{ .raw = 200 };

    pub fn init(raw: u8) CoreError!Intensity {
        if (raw > max.raw) return error.InvalidIntensity;
        return .{ .raw = raw };
    }

    pub fn value(self: Intensity) u8 {
        return self.raw;
    }

    pub fn isZero(self: Intensity) bool {
        return self.raw == 0;
    }

    pub fn checkedAdd(self: Intensity, delta: u8) ?Intensity {
        const sum = @as(u16, self.raw) + delta;
        if (sum > max.raw) return null;
        return .{ .raw = @intCast(sum) };
    }

    pub fn checkedSub(self: Intensity, delta: u8) ?Intensity {
        if (delta > self.raw) return null;
        return .{ .raw = self.raw - delta };
    }

    pub fn saturatingAdd(self: Intensity, delta: u8) Intensity {
        const sum = @as(u16, self.raw) + delta;
        return .{ .raw = @intCast(@min(sum, max.raw)) };
    }

    pub fn saturatingSub(self: Intensity, delta: u8) Intensity {
        return .{ .raw = self.raw -| delta };
    }

    pub fn eql(a: Intensity, b: Intensity) bool {
        return a.raw == b.raw;
    }

    pub fn format(self: Intensity, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("{d}", .{self.raw});
    }
};

/// Signed intensity delta, -200..200.
pub const IntensityDelta = struct {
    raw: i16,

    pub const min: IntensityDelta = .{ .raw = -200 };
    pub const max: IntensityDelta = .{ .raw = 200 };

    pub fn init(raw: i16) CoreError!IntensityDelta {
        if (raw < min.raw or raw > max.raw) return error.InvalidIntensityDelta;
        return .{ .raw = raw };
    }

    pub fn value(self: IntensityDelta) i16 {
        return self.raw;
    }

    pub fn magnitude(self: IntensityDelta) u16 {
        return @intCast(@abs(self.raw));
    }

    pub fn isZero(self: IntensityDelta) bool {
        return self.raw == 0;
    }
};

test "intensity bounds" {
    try std.testing.expectEqual(@as(u8, 200), (try Intensity.init(200)).value());
    try std.testing.expectError(error.InvalidIntensity, Intensity.init(201));
    try std.testing.expectEqual(@as(u8, 200), Intensity.max.saturatingAdd(1).value());
    try std.testing.expectEqual(@as(u8, 0), Intensity.min.saturatingSub(1).value());
}

test "delta bounds" {
    try std.testing.expectEqual(@as(i16, -200), (try IntensityDelta.init(-200)).value());
    try std.testing.expectError(error.InvalidIntensityDelta, IntensityDelta.init(201));
}
