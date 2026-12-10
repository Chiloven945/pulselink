const address = @import("address.zig");

pub const BleAddress = address.BleAddress;

pub const DeviceKind = enum {
    coyote_v2,
    coyote_v3,
    paw_prints,
    civet,
    opossum,
    unknown,

    pub fn isCoyote(self: DeviceKind) bool {
        return self == .coyote_v2 or self == .coyote_v3;
    }

    pub fn fromRemoteType(value: []const u8) DeviceKind {
        if (stdEql(value, "COYOTE_020")) return .coyote_v2;
        if (stdEql(value, "COYOTE_030")) return .coyote_v3;
        if (stdEql(value, "BMTR_1")) return .opossum;
        if (stdEql(value, "OVC_1")) return .civet;
        return .unknown;
    }
};

pub const DeviceInfo = struct {
    kind: DeviceKind,
    name: []const u8 = "",
    id: ?BleAddress = null,
};

fn stdEql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (x != y) return false;
    return true;
}

test "remote device types" {
    try @import("std").testing.expectEqual(DeviceKind.coyote_v3, DeviceKind.fromRemoteType("COYOTE_030"));
    try @import("std").testing.expectEqual(DeviceKind.opossum, DeviceKind.fromRemoteType("BMTR_1"));
    try @import("std").testing.expectEqual(DeviceKind.unknown, DeviceKind.fromRemoteType("FUTURE"));
}
