const std = @import("std");
const core = @import("pulselink_core");
const transport = @import("pulselink_transport");
const runtime = @import("pulselink_runtime");
const profile = @import("profile.zig");
const AccessorySession = @import("accessory.zig").AccessorySession;

pub const DeviceError = error{
    Unsupported,
    Transport,
    Runtime,
    OutOfMemory,
};

pub const Client = struct {
    backend: transport.Backend,

    pub fn init(backend: transport.Backend) Client {
        return .{ .backend = backend };
    }

    pub fn scan(
        self: Client,
        io: std.Io,
        allocator: std.mem.Allocator,
        filter: transport.ScanFilter,
        timeout: std.Io.Duration,
    ) DeviceError![]transport.DiscoveredDevice {
        return self.backend.scan(io, allocator, filter, timeout) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.Transport,
        };
    }

    pub fn scanProfile(
        self: Client,
        io: std.Io,
        allocator: std.mem.Allocator,
        device_profile: profile.DeviceProfile,
        timeout: std.Io.Duration,
    ) DeviceError![]transport.DiscoveredDevice {
        const named = try self.scan(io, allocator, device_profile.scanFilter(), timeout);
        if (named.len != 0 or !device_profile.kind.isCoyote()) return named;
        allocator.free(named);

        const devices = try self.scan(io, allocator, device_profile.fallbackFilter(), timeout);
        errdefer transport.freeScanResults(allocator, devices);
        var count: usize = 0;
        for (devices) |*device| {
            if (device_profile.matches(device)) count += 1;
        }
        const result = try allocator.alloc(transport.DiscoveredDevice, count);
        var i: usize = 0;
        for (devices) |*device| {
            if (device_profile.matches(device)) {
                result[i] = device.*;
                i += 1;
            } else device.deinit(allocator);
        }
        allocator.free(devices);
        return result;
    }

    pub fn connectAccessory(self: Client, io: std.Io, device: transport.DiscoveredDevice) transport.Error!AccessorySession {
        const kind = profile.classify(&device);
        if (kind == .unknown or kind == .coyote_v3) return error.Unsupported;
        return AccessorySession.init(io, try self.backend.connect(io, device), kind);
    }

    pub fn connectCoyoteV3(
        self: Client,
        io: std.Io,
        allocator: std.mem.Allocator,
        device: transport.DiscoveredDevice,
        config: runtime.Config,
    ) DeviceError!runtime.Session {
        if (!profile.coyote_v3.matches(&device)) return error.Unsupported;
        return runtime.Session.connect(io, allocator, self.backend, device, config) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Unsupported => error.Unsupported,
            else => error.Runtime,
        };
    }
};

test "device profiles classify" {
    const device = transport.DiscoveredDevice{
        .id = try core.BleAddress.parse("aa:bb:cc:dd:ee:ff"),
        .name = "47L121000",
    };
    try std.testing.expectEqual(core.DeviceKind.coyote_v3, profile.classify(&device));
}

test "device client scans and connects to Coyote V3" {
    var mock = transport.mock.MockBackend.init(std.testing.allocator);
    defer mock.deinit();
    try mock.addDevice(.{
        .id = core.BleAddress.parse("aa:bb:cc:dd:ee:03") catch unreachable,
        .name = "47L121000",
    });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const client = Client.init(mock.asBackend());
    const devices = try client.scanProfile(std.testing.io, arena.allocator(), profile.coyote_v3, .fromSeconds(1));
    try std.testing.expectEqual(@as(usize, 1), devices.len);
    var session = try client.connectCoyoteV3(std.testing.io, std.testing.allocator, devices[0], .{
        .tick_interval = .fromMilliseconds(10),
    });
    defer session.deinit(std.testing.io);
    try session.shutdown(std.testing.io);
}
