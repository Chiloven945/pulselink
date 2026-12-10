const std = @import("std");
const pattern = @import("pulselink_pattern");

pub fn elapsedMs(start_ns: i96, now_ns: i96) u64 {
    if (now_ns <= start_ns) return 0;
    const delta: u96 = @intCast(now_ns - start_ns);
    return @intCast(delta / 1_000_000);
}

pub fn frameIndex(elapsed_ms: u64) usize {
    return @intCast(elapsed_ms / pattern.frame_duration_ms);
}

pub fn isLagging(actual_ns: i96, expected_ns: i96, threshold_ns: i96) bool {
    return actual_ns - expected_ns > threshold_ns;
}

test "elapsed and frame index" {
    try std.testing.expectEqual(@as(u64, 250), elapsedMs(0, 250_000_000));
    try std.testing.expectEqual(@as(usize, 2), frameIndex(250));
}
