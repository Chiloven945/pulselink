const sample = @import("sample.zig");
const core = @import("pulselink_core");

pub const PulseSample = sample.PulseSample;

pub const ChannelFrame = union(enum) {
    active: [4]PulseSample,
    silent,

    pub fn isSilent(self: ChannelFrame) bool {
        return self == .silent;
    }

    pub fn samples(self: *const ChannelFrame) ?*const [4]PulseSample {
        return switch (self.*) {
            .active => |*s| s,
            .silent => null,
        };
    }
};

pub const StereoFrame = struct {
    a: ChannelFrame = .silent,
    b: ChannelFrame = .silent,

    pub fn silent() StereoFrame {
        return .{};
    }

    pub fn init(a: ChannelFrame, b: ChannelFrame) StereoFrame {
        return .{ .a = a, .b = b };
    }

    pub fn channel(self: *const StereoFrame, ch: core.Channel) *const ChannelFrame {
        return switch (ch) {
            .a => &self.a,
            .b => &self.b,
        };
    }
};

test "silent stereo frame" {
    const frame = StereoFrame.silent();
    try @import("std").testing.expect(frame.a.isSilent());
    try @import("std").testing.expect(frame.b.isSilent());
}
