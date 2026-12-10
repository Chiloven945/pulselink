const std = @import("std");
const core = @import("pulselink_core");
const pattern = @import("pulselink_pattern");
const ProtocolError = @import("../../error.zig").ProtocolError;
const frequency = @import("frequency.zig");

/// A 4-bit B0 sequence number. Zero means the device must not send B1.
pub const Sequence = struct {
    raw: u4,

    pub const zero: Sequence = .{ .raw = 0 };
    pub const max_value: u8 = 15;

    pub fn init(raw: u8) ProtocolError!Sequence {
        if (raw > max_value) return error.InvalidSequence;
        return .{ .raw = @intCast(raw) };
    }

    pub fn value(self: Sequence) u8 {
        return self.raw;
    }
};

pub const IntensityOp = union(enum) {
    keep,
    increase: core.Intensity,
    decrease: core.Intensity,
    set: core.Intensity,

    fn encode(self: IntensityOp) struct { mode: u2, value: u8 } {
        return switch (self) {
            .keep => .{ .mode = 0b00, .value = 0 },
            .increase => |v| .{ .mode = 0b01, .value = v.value() },
            .decrease => |v| .{ .mode = 0b10, .value = v.value() },
            .set => |v| .{ .mode = 0b11, .value = v.value() },
        };
    }
};

pub const StereoIntensityOp = struct {
    a: IntensityOp = .keep,
    b: IntensityOp = .keep,
};

pub const ChannelWaveform = union(enum) {
    active: [4]pattern.PulseSample,
    silent,

    fn encodeInto(self: ChannelWaveform, output: *[8]u8) void {
        switch (self) {
            .active => |samples| {
                for (samples, 0..) |sample, index| {
                    output[index] = frequency.encodeInterval(sample.interval);
                    output[4 + index] = sample.intensity.value();
                }
            },
            .silent => {
                output.* = @splat(0);
                output[7] = 101;
            },
        }
    }
};

pub const StereoWaveform = struct {
    a: ChannelWaveform = .silent,
    b: ChannelWaveform = .silent,
};

const Header = packed struct(u8) {
    mode_b: u2,
    mode_a: u2,
    sequence: u4,
};

/// A 20-byte Coyote V3 B0 control command.
pub const B0Command = struct {
    sequence: Sequence = .zero,
    intensity: StereoIntensityOp = .{},
    waveform: StereoWaveform = .{},

    pub fn encode(self: B0Command) [20]u8 {
        const a_op = self.intensity.a.encode();
        const b_op = self.intensity.b.encode();
        const header: Header = .{
            .mode_b = b_op.mode,
            .mode_a = a_op.mode,
            .sequence = self.sequence.raw,
        };

        var output: [20]u8 = undefined;
        output[0] = 0xB0;
        output[1] = @bitCast(header);
        output[2] = a_op.value;
        output[3] = b_op.value;

        var a: [8]u8 = undefined;
        self.waveform.a.encodeInto(&a);
        @memcpy(output[4..12], &a);

        var b: [8]u8 = undefined;
        self.waveform.b.encodeInto(&b);
        @memcpy(output[12..20], &b);
        return output;
    }
};

fn bytesToHex(bytes: []const u8, out: *[40]u8) []const u8 {
    const hex = "0123456789ABCDEF";
    var index: usize = 0;
    for (bytes) |byte| {
        out[index] = hex[byte >> 4];
        out[index + 1] = hex[byte & 0x0f];
        index += 2;
    }
    return out[0..index];
}

test "official no1 first frame" {
    const sample = pattern.PulseSample.init(
        try pattern.PulseInterval.init(10),
        try pattern.PulseIntensity.init(0),
    );
    const command = B0Command{
        .waveform = .{
            .a = .{ .active = .{
                pattern.PulseSample.init(try pattern.PulseInterval.init(10), try pattern.PulseIntensity.init(0)),
                pattern.PulseSample.init(try pattern.PulseInterval.init(10), try pattern.PulseIntensity.init(10)),
                pattern.PulseSample.init(try pattern.PulseInterval.init(10), try pattern.PulseIntensity.init(20)),
                pattern.PulseSample.init(try pattern.PulseInterval.init(10), try pattern.PulseIntensity.init(30)),
            } },
            .b = .silent,
        },
    };
    _ = sample;
    var buf: [40]u8 = undefined;
    try std.testing.expectEqualStrings(
        "B00000000A0A0A0A000A141E0000000000000065",
        bytesToHex(&command.encode(), &buf),
    );
}

test "sequence and mode bits" {
    const command = B0Command{
        .sequence = try Sequence.init(15),
        .intensity = .{
            .a = .{ .set = try core.Intensity.init(200) },
            .b = .{ .decrease = try core.Intensity.init(7) },
        },
    };
    const bytes = command.encode();
    try std.testing.expectEqual(@as(u8, (15 << 4) | (0b11 << 2) | 0b10), bytes[1]);
    try std.testing.expectEqual(@as(u8, 200), bytes[2]);
    try std.testing.expectEqual(@as(u8, 7), bytes[3]);
    try std.testing.expectEqual(@as(u8, 101), bytes[11]);
    try std.testing.expectEqual(@as(u8, 101), bytes[19]);
}
