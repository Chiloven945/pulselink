const core = @import("pulselink_core");
const ProtocolError = @import("../../error.zig").ProtocolError;
const Sequence = @import("b0.zig").Sequence;

pub const B1Message = struct {
    sequence: Sequence,
    intensity: core.ChannelMap(core.Intensity),

    pub fn decode(bytes: []const u8) ProtocolError!B1Message {
        if (bytes.len != 4) return error.InvalidLength;
        if (bytes[0] != 0xB1) return error.InvalidHeader;
        const sequence = try Sequence.init(bytes[1]);
        const a = core.Intensity.init(bytes[2]) catch return error.ValueOutOfRange;
        const b = core.Intensity.init(bytes[3]) catch return error.ValueOutOfRange;
        return .{
            .sequence = sequence,
            .intensity = core.ChannelMap(core.Intensity).init(a, b),
        };
    }
};

test "decode b1" {
    const message = try B1Message.decode(&.{ 0xB1, 7, 25, 40 });
    try @import("std").testing.expectEqual(@as(u8, 7), message.sequence.value());
    try @import("std").testing.expectEqual(@as(u8, 25), message.intensity.a.value());
    try @import("std").testing.expectEqual(@as(u8, 40), message.intensity.b.value());
}

test "reject malformed b1" {
    try @import("std").testing.expectError(error.InvalidLength, B1Message.decode(&.{ 0xB1, 1, 2 }));
    try @import("std").testing.expectError(error.InvalidHeader, B1Message.decode(&.{ 0xB0, 1, 2, 3 }));
    try @import("std").testing.expectError(error.InvalidSequence, B1Message.decode(&.{ 0xB1, 16, 2, 3 }));
    try @import("std").testing.expectError(error.ValueOutOfRange, B1Message.decode(&.{ 0xB1, 1, 201, 3 }));
}
