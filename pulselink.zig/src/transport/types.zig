const std = @import("std");
const core = @import("pulselink_core");

pub const Error = error{
    NoAdapter,
    NotReady,
    Disconnected,
    ConnectionFailed,
    ConnectionTimeout,
    CharacteristicNotFound,
    PermissionDenied,
    Unsupported,
    Timeout,
    BackendFailure,
    OutOfMemory,
};

pub const WriteMode = enum {
    auto,
    with_response,
    without_response,
};

pub const ManufacturerData = struct {
    company_id: u16,
    data: []const u8,
};

pub const DiscoveredDevice = struct {
    id: core.BleAddress,
    name: ?[]const u8 = null,
    rssi: ?i16 = null,
    service_uuids: []const core.Uuid = &.{},
    manufacturer_data: []const ManufacturerData = &.{},

    pub fn deinit(self: *DiscoveredDevice, allocator: std.mem.Allocator) void {
        if (self.name) |name| allocator.free(name);
        if (self.service_uuids.len != 0) allocator.free(self.service_uuids);
        for (self.manufacturer_data) |item| {
            if (item.data.len != 0) allocator.free(item.data);
        }
        if (self.manufacturer_data.len != 0) allocator.free(self.manufacturer_data);
        self.* = undefined;
    }
};

pub fn freeScanResults(allocator: std.mem.Allocator, devices: []DiscoveredDevice) void {
    for (devices) |*device| device.deinit(allocator);
    allocator.free(devices);
}

pub const ScanFilter = struct {
    name_prefixes: []const []const u8 = &.{},
    service_uuids: []const core.Uuid = &.{},
    min_rssi: ?i16 = null,

    pub fn matches(self: ScanFilter, device: *const DiscoveredDevice) bool {
        if (self.min_rssi) |min| {
            const rssi = device.rssi orelse return false;
            if (rssi < min) return false;
        }

        if (self.name_prefixes.len == 0 and self.service_uuids.len == 0) return true;

        if (device.name) |name| {
            for (self.name_prefixes) |prefix| {
                if (std.mem.startsWith(u8, name, prefix)) return true;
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

pub const ReconnectTarget = struct {
    id: core.BleAddress,
    filter: ScanFilter,
};

test "scan filter or semantics" {
    const uuid = core.Uuid.from16(0x180C);
    const device = DiscoveredDevice{
        .id = try core.BleAddress.parse("aa:bb:cc:dd:ee:ff"),
        .name = "47L121000",
        .service_uuids = &.{uuid},
    };
    try std.testing.expect((ScanFilter{ .name_prefixes = &.{"47L"} }).matches(&device));
    try std.testing.expect((ScanFilter{ .service_uuids = &.{uuid} }).matches(&device));
    try std.testing.expect(!(ScanFilter{ .name_prefixes = &.{"other"} }).matches(&device));
}
