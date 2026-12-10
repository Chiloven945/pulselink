const std = @import("std");
const core = @import("pulselink_core");
const config = @import("config.zig");
const RuntimeError = @import("error.zig").RuntimeError;

pub fn effectiveLimit(
    policy: *const config.SafetyPolicy,
    channel: core.Channel,
    soft_limit: ?core.Intensity,
) core.Intensity {
    const policy_limit = policy.max_intensity.get(channel);
    return if (soft_limit) |limit| if (limit.value() < policy_limit.value()) limit else policy_limit else policy_limit;
}

pub fn checkAbsolute(
    policy: *const config.SafetyPolicy,
    channel: core.Channel,
    target: core.Intensity,
    soft_limit: ?core.Intensity,
) RuntimeError!void {
    const limit = effectiveLimit(policy, channel, soft_limit);
    if (target.value() > limit.value()) return error.SafetyLimit;
}

pub fn checkDelta(
    policy: *const config.SafetyPolicy,
    channel: core.Channel,
    delta: core.IntensityDelta,
) RuntimeError!void {
    if (policy.max_delta) |limits| {
        const limit = limits.get(channel).magnitude();
        if (delta.magnitude() > limit) return error.SafetyLimit;
    }
}

test "soft and policy limits choose the stricter value" {
    var policy = config.SafetyPolicy{};
    policy.max_intensity = .init(try core.Intensity.init(100), try core.Intensity.init(80));
    const soft = try core.Intensity.init(50);
    try checkAbsolute(&policy, .a, try core.Intensity.init(50), soft);
    try std.testing.expectError(error.SafetyLimit, checkAbsolute(&policy, .a, try core.Intensity.init(51), soft));
    try std.testing.expectError(error.SafetyLimit, checkAbsolute(&policy, .b, try core.Intensity.init(81), null));
}
