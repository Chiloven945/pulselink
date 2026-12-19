const std = @import("std");
const core = @import("pulselink_core");
const transport = @import("pulselink_transport");

pub const DeviceProfile = struct {
    kind: core.DeviceKind,
    name_prefixes: []const []const u8,
    service_uuids: []const core.Uuid,

    pub fn scanFilter(self: DeviceProfile) transport.ScanFilter {
        return .{ .name_prefixes = self.name_prefixes };
    }

    pub fn fallbackFilter(self: DeviceProfile) transport.ScanFilter {
        return .{ .service_uuids = self.service_uuids };
    }

    pub fn matches(self: DeviceProfile, device: *const transport.DiscoveredDevice) bool {
        if (std.mem.trim(u8, device.name orelse "", " \t\r\n").len != 0) {
            return self.scanFilter().matches(device);
        }
        return self.kind.isCoyote() and self.fallbackFilter().matches(device);
    }
};

const control = [_]core.Uuid{core.Uuid.from16(0x180C)};
pub const coyote_v2 = DeviceProfile{
    .kind = .coyote_v2,
    .name_prefixes = &.{"D-LAB ESTIM01"},
    .service_uuids = &.{core.Uuid.from16(0x180B)},
};
pub const coyote_v3 = DeviceProfile{ .kind = .coyote_v3, .name_prefixes = &.{"47L121000"}, .service_uuids = &control };
pub const paw_prints = DeviceProfile{ .kind = .paw_prints, .name_prefixes = &.{ "47L120100", "47L120300" }, .service_uuids = &control };
pub const civet = DeviceProfile{ .kind = .civet, .name_prefixes = &.{"47L124000"}, .service_uuids = &control };
pub const opossum = DeviceProfile{ .kind = .opossum, .name_prefixes = &.{"47L127000"}, .service_uuids = &control };

pub fn classify(device: *const transport.DiscoveredDevice) core.DeviceKind {
    for ([_]DeviceProfile{ coyote_v2, coyote_v3, paw_prints, civet, opossum }) |p| {
        if (p.scanFilter().matches(device)) return p.kind;
    }
    return if (coyote_v2.matches(device)) .coyote_v2 else .unknown;
}

test "shared control service is only a V3 candidate during targeted discovery" {
    var device = transport.DiscoveredDevice{
        .id = try core.BleAddress.parse("aa:bb:cc:dd:ee:ff"),
        .service_uuids = &control,
    };
    try std.testing.expectEqual(core.DeviceKind.unknown, classify(&device));
    try std.testing.expect(coyote_v3.matches(&device));
    try std.testing.expect(!opossum.matches(&device));
    device.name = "47L124000-A";
    try std.testing.expectEqual(core.DeviceKind.civet, classify(&device));
    try std.testing.expect(!coyote_v3.matches(&device));
    device.name = "other";
    try std.testing.expect(!coyote_v3.matches(&device));
}
