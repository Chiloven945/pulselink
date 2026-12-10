const std = @import("std");
const core = @import("pulselink_core");
const types = @import("types.zig");
const link_mod = @import("link.zig");
const backend_mod = @import("backend.zig");

pub const WriteRecord = struct {
    characteristic: core.Uuid,
    mode: types.WriteMode,
    data: []u8,
};

const Notification = struct {
    len: u16 = 0,
    data: [64]u8 = undefined,

    fn fromSlice(bytes: []const u8) Notification {
        var notification: Notification = .{};
        const len = @min(bytes.len, notification.data.len);
        notification.len = @intCast(len);
        @memcpy(notification.data[0..len], bytes[0..len]);
        return notification;
    }
};

const Subscription = struct {
    owner: *MockLink,
    characteristic: core.Uuid,
    queue: std.Io.Queue(Notification),
    buffer: [32]Notification = undefined,
    last: Notification = .{},

    fn next(ptr: *anyopaque, io: std.Io) types.Error!?[]const u8 {
        const self: *Subscription = @ptrCast(@alignCast(ptr));
        self.last = self.queue.getOne(io) catch |err| switch (err) {
            error.Closed, error.Canceled => return null,
        };
        return self.last.data[0..self.last.len];
    }

    fn deinit(ptr: *anyopaque, io: std.Io) void {
        const self: *Subscription = @ptrCast(@alignCast(ptr));
        self.queue.close(io);
    }
};

pub const MockLink = struct {
    allocator: std.mem.Allocator,
    id: core.BleAddress,
    connected: std.atomic.Value(bool) = std.atomic.Value(bool).init(true),
    mtu_value: u16 = 247,
    battery_value: ?u8 = null,
    mutex: std.Io.Mutex = .init,
    writes: std.ArrayList(WriteRecord) = .empty,
    subscriptions: std.ArrayList(*Subscription) = .empty,

    pub fn init(allocator: std.mem.Allocator, id: core.BleAddress) !*MockLink {
        const self = try allocator.create(MockLink);
        self.* = .{ .allocator = allocator, .id = id };
        return self;
    }

    pub fn asLink(self: *MockLink) link_mod.Link {
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    pub fn deinit(self: *MockLink, io: std.Io) void {
        for (self.subscriptions.items) |subscription| {
            subscription.queue.close(io);
            self.allocator.destroy(subscription);
        }
        self.subscriptions.deinit(self.allocator);
        for (self.writes.items) |record| self.allocator.free(record.data);
        self.writes.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    pub fn disconnectLink(self: *MockLink, io: std.Io) void {
        self.connected.store(false, .release);
        for (self.subscriptions.items) |subscription| subscription.queue.close(io);
    }

    pub fn pushNotification(self: *MockLink, io: std.Io, characteristic: core.Uuid, data: []const u8) types.Error!void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.connected.load(.acquire)) return error.Disconnected;
        for (self.subscriptions.items) |subscription| {
            if (subscription.characteristic.eql(characteristic)) {
                _ = subscription.queue.put(io, &.{Notification.fromSlice(data)}, 0) catch {};
                return;
            }
        }
        return error.CharacteristicNotFound;
    }

    pub fn writeCount(self: *MockLink, io: std.Io) usize {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.writes.items.len;
    }

    pub fn writeAt(self: *MockLink, io: std.Io, index: usize) ?WriteRecord {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (index >= self.writes.items.len) return null;
        return self.writes.items[index];
    }

    fn deviceId(ptr: *anyopaque) core.BleAddress {
        const self: *MockLink = @ptrCast(@alignCast(ptr));
        return self.id;
    }

    fn isConnected(ptr: *anyopaque) bool {
        const self: *MockLink = @ptrCast(@alignCast(ptr));
        return self.connected.load(.acquire);
    }

    fn mtu(ptr: *anyopaque) ?u16 {
        const self: *MockLink = @ptrCast(@alignCast(ptr));
        return self.mtu_value;
    }

    fn write(ptr: *anyopaque, io: std.Io, characteristic: core.Uuid, data: []const u8, mode: types.WriteMode) types.Error!void {
        const self: *MockLink = @ptrCast(@alignCast(ptr));
        if (!self.connected.load(.acquire)) return error.Disconnected;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const copy = try self.allocator.dupe(u8, data);
        errdefer self.allocator.free(copy);
        try self.writes.append(self.allocator, .{
            .characteristic = characteristic,
            .mode = mode,
            .data = copy,
        });
    }

    fn read(ptr: *anyopaque, io: std.Io, characteristic: core.Uuid, buffer: []u8) types.Error!usize {
        _ = io;
        const self: *MockLink = @ptrCast(@alignCast(ptr));
        if (!self.connected.load(.acquire)) return error.Disconnected;
        if (characteristic.eql(core.Uuid.from16(0x1500))) {
            const value = self.battery_value orelse return error.CharacteristicNotFound;
            if (buffer.len == 0) return 0;
            buffer[0] = value;
            return 1;
        }
        return error.CharacteristicNotFound;
    }

    fn subscribe(ptr: *anyopaque, io: std.Io, characteristic: core.Uuid) types.Error!link_mod.NotificationStream {
        const self: *MockLink = @ptrCast(@alignCast(ptr));
        if (!self.connected.load(.acquire)) return error.Disconnected;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (self.subscriptions.items) |subscription| {
            if (subscription.characteristic.eql(characteristic)) {
                return .{ .ptr = @ptrCast(subscription), .vtable = &notification_vtable };
            }
        }
        const subscription = try self.allocator.create(Subscription);
        subscription.* = .{
            .owner = self,
            .characteristic = characteristic,
            .queue = undefined,
        };
        subscription.queue = .init(&subscription.buffer);
        errdefer self.allocator.destroy(subscription);
        try self.subscriptions.append(self.allocator, subscription);
        return .{ .ptr = @ptrCast(subscription), .vtable = &notification_vtable };
    }

    fn disconnect(ptr: *anyopaque, io: std.Io) types.Error!void {
        const self: *MockLink = @ptrCast(@alignCast(ptr));
        self.disconnectLink(io);
    }

    fn deinitLink(ptr: *anyopaque, io: std.Io) void {
        const self: *MockLink = @ptrCast(@alignCast(ptr));
        self.deinit(io);
    }

    const vtable: link_mod.Link.VTable = .{
        .deviceId = deviceId,
        .isConnected = isConnected,
        .mtu = mtu,
        .write = write,
        .read = read,
        .subscribe = subscribe,
        .disconnect = disconnect,
        .deinit = deinitLink,
    };

    const notification_vtable: link_mod.NotificationStream.VTable = .{
        .next = Subscription.next,
        .deinit = Subscription.deinit,
    };
};

pub const MockBackend = struct {
    allocator: std.mem.Allocator,
    devices: std.ArrayList(types.DiscoveredDevice) = .empty,
    reconnect_fails: bool = false,
    battery_value: ?u8 = 80,
    last_link: ?*MockLink = null,

    pub fn init(allocator: std.mem.Allocator) MockBackend {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *MockBackend) void {
        self.devices.deinit(self.allocator);
    }

    pub fn addDevice(self: *MockBackend, device: types.DiscoveredDevice) !void {
        try self.devices.append(self.allocator, device);
    }

    pub fn asBackend(self: *MockBackend) backend_mod.Backend {
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    fn scan(
        ptr: *anyopaque,
        io: std.Io,
        allocator: std.mem.Allocator,
        filter: types.ScanFilter,
        timeout: std.Io.Duration,
    ) types.Error![]types.DiscoveredDevice {
        _ = io;
        _ = timeout;
        const self: *MockBackend = @ptrCast(@alignCast(ptr));
        var result: std.ArrayList(types.DiscoveredDevice) = .empty;
        errdefer result.deinit(allocator);
        for (self.devices.items) |device| {
            if (!filter.matches(&device)) continue;
            const name = if (device.name) |text| try allocator.dupe(u8, text) else null;
            const service_uuids = try allocator.dupe(core.Uuid, device.service_uuids);
            try result.append(allocator, .{
                .id = device.id,
                .name = name,
                .rssi = device.rssi,
                .service_uuids = service_uuids,
            });
        }
        return result.toOwnedSlice(allocator);
    }

    fn connect(ptr: *anyopaque, io: std.Io, device: types.DiscoveredDevice) types.Error!link_mod.Link {
        _ = io;
        const self: *MockBackend = @ptrCast(@alignCast(ptr));
        const mock = MockLink.init(self.allocator, device.id) catch return error.OutOfMemory;
        mock.battery_value = self.battery_value;
        self.last_link = mock;
        return mock.asLink();
    }

    fn reconnect(ptr: *anyopaque, io: std.Io, target: types.ReconnectTarget) types.Error!link_mod.Link {
        const self: *MockBackend = @ptrCast(@alignCast(ptr));
        if (self.reconnect_fails) return error.ConnectionFailed;
        return connect(ptr, io, .{ .id = target.id });
    }

    fn deinitBackend(ptr: *anyopaque, io: std.Io) void {
        _ = io;
        const self: *MockBackend = @ptrCast(@alignCast(ptr));
        self.deinit();
    }

    const vtable: backend_mod.Backend.VTable = .{
        .scan = scan,
        .connect = connect,
        .reconnect = reconnect,
        .deinit = deinitBackend,
    };
};

test "mock backend scan and write" {
    var backend = MockBackend.init(std.testing.allocator);
    defer backend.deinit();
    try backend.addDevice(.{ .id = try core.BleAddress.parse("aa:bb:cc:dd:ee:ff"), .name = "47L121000" });
    const devices = try backend.asBackend().scan(std.testing.io, std.testing.allocator, .{ .name_prefixes = &.{"47L"} }, .fromSeconds(1));
    defer types.freeScanResults(std.testing.allocator, devices);
    try std.testing.expectEqual(@as(usize, 1), devices.len);

    var link = try backend.asBackend().connect(std.testing.io, devices[0]);
    defer link.deinit(std.testing.io);
    try link.write(std.testing.io, core.Uuid.from16(0x150A), &.{1}, .auto);
    try std.testing.expectEqual(@as(usize, 1), backend.last_link.?.writeCount(std.testing.io));
}
