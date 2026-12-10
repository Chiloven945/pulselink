const std = @import("std");
const core = @import("pulselink_core");
const pattern = @import("pulselink_pattern");
const protocol = @import("pulselink_protocol");

pub fn main() !void {
    const command = protocol.coyote.v3.B0Command{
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
    const bytes = command.encode();
    var buffer: [40]u8 = undefined;
    const hex = "0123456789ABCDEF";
    for (bytes, 0..) |byte, index| {
        buffer[index * 2] = hex[byte >> 4];
        buffer[index * 2 + 1] = hex[byte & 0x0f];
    }
    std.debug.print("{s}\n", .{buffer});
    _ = core;
}
