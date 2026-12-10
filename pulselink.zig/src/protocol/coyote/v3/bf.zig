const core = @import("pulselink_core");

pub const BfCommand = struct {
    soft_limit: core.ChannelMap(core.Intensity),
    frequency_balance: core.ChannelMap(u8),
    intensity_balance: core.ChannelMap(u8),

    pub fn encode(self: BfCommand) [7]u8 {
        return .{
            0xBF,
            self.soft_limit.a.value(),
            self.soft_limit.b.value(),
            self.frequency_balance.a,
            self.frequency_balance.b,
            self.intensity_balance.a,
            self.intensity_balance.b,
        };
    }
};

test "bf layout" {
    const command = BfCommand{
        .soft_limit = .init(try core.Intensity.init(50), try core.Intensity.init(60)),
        .frequency_balance = .init(128, 129),
        .intensity_balance = .init(130, 131),
    };
    try @import("std").testing.expectEqualSlices(u8, &.{ 0xBF, 50, 60, 128, 129, 130, 131 }, &command.encode());
}
