/// A value that distinguishes "not known yet" from a known zero.
pub fn Observed(comptime T: type) type {
    return union(enum) {
        unknown,
        known: T,

        const Self = @This();

        pub fn isKnown(self: Self) bool {
            return self == .known;
        }

        pub fn value(self: Self) ?T {
            return switch (self) {
                .unknown => null,
                .known => |v| v,
            };
        }

        pub fn knownValue(self: Self) ?T {
            return self.value();
        }

        pub fn eql(a: Self, b: Self, comptime eq: fn (T, T) bool) bool {
            return switch (a) {
                .unknown => b == .unknown,
                .known => |av| switch (b) {
                    .unknown => false,
                    .known => |bv| eq(av, bv),
                },
            };
        }
    };
}

test "unknown is not zero" {
    const ObservedU8 = Observed(u8);
    const unknown: ObservedU8 = .unknown;
    const zero: ObservedU8 = .{ .known = 0 };
    try @import("std").testing.expect(unknown.value() == null);
    try @import("std").testing.expectEqual(@as(?u8, 0), zero.value());
}
