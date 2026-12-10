pub const Channel = enum(u1) {
    a = 0,
    b = 1,

    pub const all = [_]Channel{ .a, .b };

    pub fn index(self: Channel) usize {
        return @backingInt(self);
    }

    pub fn other(self: Channel) Channel {
        return switch (self) {
            .a => .b,
            .b => .a,
        };
    }
};

pub fn ChannelMap(comptime T: type) type {
    return struct {
        a: T,
        b: T,

        const Self = @This();

        pub fn init(a: T, b: T) Self {
            return .{ .a = a, .b = b };
        }

        pub fn get(self: Self, channel: Channel) T {
            return switch (channel) {
                .a => self.a,
                .b => self.b,
            };
        }

        pub fn getPtr(self: *Self, channel: Channel) *T {
            return switch (channel) {
                .a => &self.a,
                .b => &self.b,
            };
        }

        pub fn set(self: *Self, channel: Channel, value: T) void {
            switch (channel) {
                .a => self.a = value,
                .b => self.b = value,
            }
        }
    };
}

test "channel map" {
    var map = ChannelMap(u8).init(1, 2);
    try @import("std").testing.expectEqual(@as(u8, 2), map.get(.b));
    map.set(.a, 9);
    try @import("std").testing.expectEqual(@as(u8, 9), map.get(.a));
}
