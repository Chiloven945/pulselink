const std = @import("std");
const protocol = @import("pulselink_protocol");

pub const SequenceAllocator = struct {
    current: u8 = 0,

    pub fn next(self: *SequenceAllocator) protocol.coyote.v3.Sequence {
        self.current += 1;
        if (self.current > 15) self.current = 1;
        return protocol.coyote.v3.Sequence.init(self.current) catch unreachable;
    }

    pub fn reset(self: *SequenceAllocator) void {
        self.current = 0;
    }
};

test "sequence wraps from 15 to 1" {
    var allocator = SequenceAllocator{};
    for (0..15) |_| _ = allocator.next();
    try std.testing.expectEqual(@as(u8, 15), allocator.next().value());
    try std.testing.expectEqual(@as(u8, 1), allocator.next().value());
}
