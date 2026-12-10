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
        if (device.name) |name| {
            for (self.name_prefixes) |prefix| {
                if (@import("std").mem.startsWith(u8, name, prefix)) return true;
            }
        }
        for (self.service_uuids) |wanted| {
            for (device.service_uuids) |advertised| {
                if (wanted.eql(advertised)) return true;
            }
        }
        return false;
    }
};

pub const coyote_v3 = DeviceProfile{
    .kind = .coyote_v3,
    .name_prefixes = &.{"47L121000"},
    .service_uuids = &.{core.Uuid.from16(0x180C)},
};

pub fn classify(device: *const transport.DiscoveredDevice) core.DeviceKind {
    if (device.name) |name| {
        if (@import("std").mem.startsWith(u8, name, "47L121000")) return .coyote_v3;
    }
    for (device.service_uuids) |uuid| {
        if (uuid.eql(core.Uuid.from16(0x180C))) return .coyote_v3;
    }
    return .unknown;
}

test "coyote v3 profile matches name" {
    const device = transport.DiscoveredDevice{
        .id = try core.BleAddress.parse("aa:bb:cc:dd:ee:ff"),
        .name = "47L121000",
    };
    try @import("std").testing.expect(coyote_v3.matches(&device));
    try @import("std").testing.expectEqual(core.DeviceKind.coyote_v3, classify(&device));
}
