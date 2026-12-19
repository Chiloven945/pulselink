const std = @import("std");
const builtin = @import("builtin");
const core = @import("pulselink_core");
const transport = @import("pulselink_transport");
const zig_ble = @import("zig_ble");

const Io = std.Io;

fn spinLock(mutex: *std.atomic.Mutex) void {
    while (!mutex.tryLock()) std.atomic.spinLoopHint();
}

pub const Options = struct {
    adapter_index: u16 = 0,
    connect_timeout_ms: u32 = 15_000,
    scan_pump_ms: u32 = 20,
    mtu_target: u16 = 247,
};

const Native = switch (builtin.os.tag) {
    .linux => zig_ble.BluezBackend,
    .windows => zig_ble.WindowsBackend,
    else => struct {},
};

const Notification = struct {
    len: u16 = 0,
    data: [64]u8 = undefined,

    fn fromSlice(bytes: []const u8) Notification {
        var out: Notification = .{};
        const len = @min(bytes.len, out.data.len);
        out.len = @intCast(len);
        @memcpy(out.data[0..len], bytes[0..len]);
        return out;
    }
};

const Subscription = struct {
    characteristic: core.Uuid,
    queue: Io.Queue(Notification),
    buffer: [32]Notification = undefined,
    last: Notification = .{},

    fn next(ptr: *anyopaque, io: Io) transport.Error!?[]const u8 {
        const self: *Subscription = @ptrCast(@alignCast(ptr));
        self.last = self.queue.getOne(io) catch |err| switch (err) {
            error.Closed, error.Canceled => return null,
        };
        return self.last.data[0..self.last.len];
    }

    fn deinit(ptr: *anyopaque, io: Io) void {
        const self: *Subscription = @ptrCast(@alignCast(ptr));
        self.queue.close(io);
    }
};

const LinkState = struct {
    allocator: std.mem.Allocator,
    io: Io,
    backend: *Backend,
    device: zig_ble.UnifiedDevice,
    address: core.BleAddress,
    mtu_value: ?u16 = null,
    write_mode: ?bool = null,
    connected: std.atomic.Value(bool) = std.atomic.Value(bool).init(true),
    alive: std.atomic.Value(bool) = std.atomic.Value(bool).init(true),
    mutex: std.atomic.Mutex = .unlocked,
    subscriptions: std.ArrayList(*Subscription) = .empty,

    fn asLink(self: *LinkState) transport.Link {
        return .{ .ptr = @ptrCast(self), .vtable = &link_vtable };
    }

    fn onZigNotification(uuid: zig_ble.UUID, data: []const u8, user_data: ?*anyopaque) void {
        const self: *LinkState = @ptrCast(@alignCast(user_data orelse return));
        if (!self.alive.load(.acquire)) return;
        self.backend.bridge.push(.{ .notification = .{
            .address = self.address,
            .uuid = uuid,
            .data = blk: {
                var buffer: [64]u8 = undefined;
                const len = @min(data.len, buffer.len);
                @memcpy(buffer[0..len], data[0..len]);
                break :blk buffer;
            },
            .len = @intCast(@min(data.len, 64)),
        } });
    }

    fn deliverNotification(self: *LinkState, uuid: zig_ble.UUID, data: []const u8) void {
        spinLock(&self.mutex);
        defer self.mutex.unlock();
        for (self.subscriptions.items) |subscription| {
            if (std.mem.eql(u8, &subscription.characteristic.bytes, &uuid.bytes)) {
                _ = subscription.queue.put(self.io, &.{Notification.fromSlice(data)}, 0) catch {};
                return;
            }
        }
    }

    fn markDisconnected(self: *LinkState, io: Io) void {
        self.connected.store(false, .release);
        spinLock(&self.mutex);
        defer self.mutex.unlock();
        for (self.subscriptions.items) |subscription| subscription.queue.close(io);
    }

    fn deinit(self: *LinkState, io: Io) void {
        self.alive.store(false, .release);
        self.backend.unregisterLink(self);
        self.device.disconnect() catch {};
        spinLock(&self.mutex);
        defer self.mutex.unlock();
        for (self.subscriptions.items) |subscription| {
            _ = self.device.unsubscribe(zigUuid(subscription.characteristic)) catch {};
            subscription.queue.close(io);
            self.allocator.destroy(subscription);
        }
        self.subscriptions.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn deviceId(ptr: *anyopaque) core.BleAddress {
        const self: *LinkState = @ptrCast(@alignCast(ptr));
        return self.address;
    }

    fn isConnected(ptr: *anyopaque) bool {
        const self: *LinkState = @ptrCast(@alignCast(ptr));
        return self.connected.load(.acquire);
    }

    fn mtu(ptr: *anyopaque) ?u16 {
        const self: *LinkState = @ptrCast(@alignCast(ptr));
        return self.mtu_value;
    }

    fn write(ptr: *anyopaque, io: Io, characteristic: core.Uuid, data: []const u8, mode: transport.WriteMode) transport.Error!void {
        _ = io;
        const self: *LinkState = @ptrCast(@alignCast(ptr));
        if (!self.connected.load(.acquire)) return error.Disconnected;
        const with_response = switch (mode) {
            .with_response => true,
            .without_response => false,
            .auto => self.write_mode orelse false,
        };
        self.device.writeCharacteristic(zigUuid(characteristic), data, with_response) catch |err| {
            if (mode == .auto and self.write_mode == null and !with_response and isUnsupportedWriteType(err)) {
                self.device.writeCharacteristic(zigUuid(characteristic), data, true) catch |retry| return mapBleError(retry);
                self.write_mode = true;
                return;
            }
            return mapBleError(err);
        };
        if (mode == .with_response) {
            self.write_mode = true;
        } else if (mode == .without_response or mode == .auto) {
            self.write_mode = with_response;
        }
    }

    fn read(ptr: *anyopaque, io: Io, characteristic: core.Uuid, buffer: []u8) transport.Error!usize {
        _ = io;
        const self: *LinkState = @ptrCast(@alignCast(ptr));
        if (!self.connected.load(.acquire)) return error.Disconnected;
        return self.device.readCharacteristic(zigUuid(characteristic), buffer) catch |err| return mapBleError(err);
    }

    fn subscribe(ptr: *anyopaque, io: Io, characteristic: core.Uuid) transport.Error!transport.NotificationStream {
        _ = io;
        const self: *LinkState = @ptrCast(@alignCast(ptr));
        if (!self.connected.load(.acquire)) return error.Disconnected;
        spinLock(&self.mutex);
        defer self.mutex.unlock();
        for (self.subscriptions.items) |subscription| {
            if (subscription.characteristic.eql(characteristic)) {
                return .{ .ptr = @ptrCast(subscription), .vtable = &notification_vtable };
            }
        }
        const subscription = self.allocator.create(Subscription) catch return error.OutOfMemory;
        subscription.* = .{
            .characteristic = characteristic,
            .queue = undefined,
        };
        subscription.queue = .init(&subscription.buffer);
        errdefer self.allocator.destroy(subscription);
        self.device.subscribe(zigUuid(characteristic), LinkState.onZigNotification, self) catch |err| {
            self.allocator.destroy(subscription);
            return mapBleError(err);
        };
        self.subscriptions.append(self.allocator, subscription) catch {
            self.allocator.destroy(subscription);
            return error.OutOfMemory;
        };
        return .{ .ptr = @ptrCast(subscription), .vtable = &notification_vtable };
    }

    fn disconnect(ptr: *anyopaque, io: Io) transport.Error!void {
        const self: *LinkState = @ptrCast(@alignCast(ptr));
        if (!self.connected.load(.acquire)) return;
        self.device.disconnect() catch |err| return mapBleError(err);
        self.markDisconnected(io);
    }

    fn deinitLink(ptr: *anyopaque, io: Io) void {
        const self: *LinkState = @ptrCast(@alignCast(ptr));
        self.deinit(io);
    }

    const link_vtable: transport.Link.VTable = .{
        .deviceId = LinkState.deviceId,
        .isConnected = LinkState.isConnected,
        .mtu = LinkState.mtu,
        .write = LinkState.write,
        .read = LinkState.read,
        .subscribe = LinkState.subscribe,
        .disconnect = LinkState.disconnect,
        .deinit = LinkState.deinitLink,
    };

    const notification_vtable: transport.NotificationStream.VTable = .{
        .next = Subscription.next,
        .deinit = Subscription.deinit,
    };
};

const CallbackEvent = union(enum) {
    scan: zig_ble.DiscoveredDevice,
    notification: struct {
        address: core.BleAddress,
        uuid: zig_ble.UUID,
        data: [64]u8,
        len: u16,
    },
    connection: zig_ble.ConnectionEvent,
};

const CallbackBridge = struct {
    mutex: std.atomic.Mutex = .unlocked,
    events: [128]CallbackEvent = undefined,
    head: usize = 0,
    tail: usize = 0,
    count: usize = 0,

    fn push(self: *CallbackBridge, ev: CallbackEvent) void {
        spinLock(&self.mutex);
        defer self.mutex.unlock();
        if (self.count == self.events.len) {
            self.head = (self.head + 1) % self.events.len;
            self.count -= 1;
        }
        self.events[self.tail] = ev;
        self.tail = (self.tail + 1) % self.events.len;
        self.count += 1;
    }

    fn pop(self: *CallbackBridge) ?CallbackEvent {
        spinLock(&self.mutex);
        defer self.mutex.unlock();
        if (self.count == 0) return null;
        const ev = self.events[self.head];
        self.head = (self.head + 1) % self.events.len;
        self.count -= 1;
        return ev;
    }
};

const ScanState = struct {
    mutex: std.atomic.Mutex = .unlocked,
    devices: [32]zig_ble.DiscoveredDevice = undefined,
    count: usize = 0,

    fn reset(self: *ScanState) void {
        spinLock(&self.mutex);
        defer self.mutex.unlock();
        self.count = 0;
    }

    fn add(self: *ScanState, device: zig_ble.DiscoveredDevice) void {
        spinLock(&self.mutex);
        defer self.mutex.unlock();
        for (self.devices[0..self.count]) |*existing| {
            if (existing.address.eql(device.address)) {
                existing.* = device;
                return;
            }
        }
        if (self.count < self.devices.len) {
            self.devices[self.count] = device;
            self.count += 1;
        }
    }
};

pub const Backend = struct {
    allocator: std.mem.Allocator,
    io: Io,
    options: Options,
    native: *Native,
    adapter: zig_ble.UnifiedAdapter,
    pump_tasks: Io.Group = .init,
    bridge: CallbackBridge = .{},
    scan_state: ScanState = .{},
    links_mutex: std.atomic.Mutex = .unlocked,
    links: std.ArrayList(*LinkState) = .empty,

    pub fn init(io: Io, allocator: std.mem.Allocator, options: Options) transport.Error!*Backend {
        if (comptime (builtin.os.tag != .linux and builtin.os.tag != .windows)) return error.Unsupported;

        const native = allocator.create(Native) catch return error.OutOfMemory;
        native.* = Native.init();
        const native_backend = native.asBackend();
        native_backend.openAdapter(options.adapter_index) catch |err| {
            native.deinit();
            allocator.destroy(native);
            return mapBleError(err);
        };
        native.setConnectionEventCallback(Backend.onConnection, null);

        const self = allocator.create(Backend) catch {
            native.deinit();
            allocator.destroy(native);
            return error.OutOfMemory;
        };
        self.* = .{
            .allocator = allocator,
            .io = io,
            .options = options,
            .native = native,
            .adapter = zig_ble.UnifiedAdapter.init(native_backend),
        };
        native.setConnectionEventCallback(Backend.onConnection, self);
        self.pump_tasks.async(io, pump, .{self});
        return self;
    }

    pub fn deinit(self: *Backend, io: Io) void {
        self.pump_tasks.cancel(io);
        spinLock(&self.links_mutex);
        const links = self.links.toOwnedSlice(self.allocator) catch &.{};
        self.links_mutex.unlock();
        for (links) |link| link.deinit(io);
        self.allocator.free(links);
        self.native.deinit();
        self.allocator.destroy(self.native);
        self.allocator.destroy(self);
    }

    pub fn central(self: *Backend) transport.Backend {
        return .{ .ptr = @ptrCast(self), .vtable = &backend_vtable };
    }

    fn unregisterLink(self: *Backend, link: *LinkState) void {
        spinLock(&self.links_mutex);
        defer self.links_mutex.unlock();
        for (self.links.items, 0..) |candidate, index| {
            if (candidate == link) {
                _ = self.links.orderedRemove(index);
                return;
            }
        }
    }

    fn registerLink(self: *Backend, link: *LinkState) transport.Error!void {
        spinLock(&self.links_mutex);
        defer self.links_mutex.unlock();
        self.links.append(self.allocator, link) catch return error.OutOfMemory;
    }

    fn dispatchNotification(self: *Backend, address: core.BleAddress, uuid: zig_ble.UUID, data: []const u8) void {
        spinLock(&self.links_mutex);
        defer self.links_mutex.unlock();
        for (self.links.items) |link| {
            if (link.address.eql(address)) {
                if (link.alive.load(.acquire)) link.deliverNotification(uuid, data);
                return;
            }
        }
    }

    fn dispatchDisconnected(self: *Backend, address: core.BleAddress) void {
        spinLock(&self.links_mutex);
        defer self.links_mutex.unlock();
        for (self.links.items) |link| {
            if (link.address.eql(address)) {
                if (link.alive.load(.acquire)) link.markDisconnected(self.io);
                return;
            }
        }
    }

    fn scan(
        ptr: *anyopaque,
        io: Io,
        allocator: std.mem.Allocator,
        filter: transport.ScanFilter,
        timeout: Io.Duration,
    ) transport.Error![]transport.DiscoveredDevice {
        const self: *Backend = @ptrCast(@alignCast(ptr));
        var zig_filter: zig_ble.ScanFilter = .{
            .filter_duplicates = false,
            .min_rssi = filter.min_rssi,
            .active = true,
        };
        var uuids: std.ArrayList(zig_ble.UUID) = .empty;
        defer uuids.deinit(self.allocator);
        for (filter.service_uuids) |uuid| {
            uuids.append(self.allocator, zigUuid(uuid)) catch return error.OutOfMemory;
        }
        zig_filter.service_uuids = uuids.items;

        self.scan_state.reset();
        self.adapter.startScan(zig_filter, Backend.onScan, self) catch |err| return mapBleError(err);
        Io.sleep(io, timeout, .awake) catch {
            self.adapter.stopScan() catch {};
            return error.Timeout;
        };
        self.adapter.stopScan() catch {};

        var result: std.ArrayList(transport.DiscoveredDevice) = .empty;
        errdefer result.deinit(allocator);
        spinLock(&self.scan_state.mutex);
        defer self.scan_state.mutex.unlock();
        for (self.scan_state.devices[0..self.scan_state.count]) |zig_device| {
            if (!matchesZig(filter, zig_device)) continue;
            const name = if (zig_device.getName()) |text| allocator.dupe(u8, text) catch return error.OutOfMemory else null;
            var service_uuids = allocator.alloc(core.Uuid, zig_device.getServiceUuids().len) catch return error.OutOfMemory;
            for (zig_device.getServiceUuids(), 0..) |uuid, index| {
                service_uuids[index] = core.Uuid.fromBytes(uuid.bytes);
            }
            const device = transport.DiscoveredDevice{
                .id = core.BleAddress.fromBytes(zig_device.address.bytes),
                .name = name,
                .rssi = zig_device.rssi,
                .service_uuids = service_uuids,
            };
            result.append(allocator, device) catch return error.OutOfMemory;
        }
        return result.toOwnedSlice(allocator) catch return error.OutOfMemory;
    }

    fn connect(ptr: *anyopaque, io: Io, device: transport.DiscoveredDevice) transport.Error!transport.Link {
        const self: *Backend = @ptrCast(@alignCast(ptr));
        return self.connectAddress(io, device.id);
    }

    fn connectAddress(self: *Backend, io: Io, address: core.BleAddress) transport.Error!transport.Link {
        const zig_address = zig_ble.Address{ .bytes = address.bytes };
        var unified = self.adapter.connect(zig_address, self.options.connect_timeout_ms) catch |err| return mapBleError(err);
        const mtu_value = unified.exchangeMtu(self.options.mtu_target) catch null;
        const link = self.allocator.create(LinkState) catch {
            unified.disconnect() catch {};
            return error.OutOfMemory;
        };
        link.* = .{
            .allocator = self.allocator,
            .io = io,
            .backend = self,
            .device = unified,
            .address = address,
            .mtu_value = mtu_value,
        };
        self.registerLink(link) catch {
            unified.disconnect() catch {};
            self.allocator.destroy(link);
            return error.OutOfMemory;
        };
        return link.asLink();
    }

    fn reconnect(ptr: *anyopaque, io: Io, target: transport.ReconnectTarget) transport.Error!transport.Link {
        const self: *Backend = @ptrCast(@alignCast(ptr));
        if (self.connectAddress(io, target.id)) |link| return link else |_| {}
        const devices = try Backend.scan(ptr, io, self.allocator, target.filter, .fromSeconds(8));
        defer transport.freeScanResults(self.allocator, devices);
        for (devices) |device| {
            if (device.id.eql(target.id)) return self.connectAddress(io, device.id);
        }
        return error.ConnectionFailed;
    }

    fn deinitBackend(ptr: *anyopaque, io: Io) void {
        const self: *Backend = @ptrCast(@alignCast(ptr));
        self.deinit(io);
    }

    fn onScan(device: *const zig_ble.DiscoveredDevice, user_data: ?*anyopaque) void {
        const self: *Backend = @ptrCast(@alignCast(user_data orelse return));
        self.bridge.push(.{ .scan = device.* });
    }

    fn onConnection(event: zig_ble.ConnectionEvent, user_data: ?*anyopaque) void {
        const self: *Backend = @ptrCast(@alignCast(user_data orelse return));
        self.bridge.push(.{ .connection = event });
    }

    fn pump(self: *Backend) Io.Cancelable!void {
        while (true) {
            self.adapter.processEvents(self.options.scan_pump_ms) catch |err| switch (err) {
                error.InvalidState, error.AdapterNotFound => return,
                else => {},
            };
            self.drainBridge();
            try Io.checkCancel(self.io);
        }
    }

    fn drainBridge(self: *Backend) void {
        while (self.bridge.pop()) |ev| {
            switch (ev) {
                .scan => |device| self.scan_state.add(device),
                .notification => |notice| {
                    self.dispatchNotification(notice.address, notice.uuid, notice.data[0..notice.len]);
                },
                .connection => |connection| switch (connection) {
                    .disconnected => |info| {
                        self.dispatchDisconnected(core.BleAddress.fromBytes(info.address.bytes));
                    },
                    else => {},
                },
            }
        }
    }

    const backend_vtable: transport.Backend.VTable = .{
        .scan = Backend.scan,
        .connect = Backend.connect,
        .reconnect = Backend.reconnect,
        .deinit = Backend.deinitBackend,
    };
};

fn zigUuid(uuid: core.Uuid) zig_ble.UUID {
    return .{ .bytes = uuid.bytes };
}

fn matchesZig(filter: transport.ScanFilter, device: zig_ble.DiscoveredDevice) bool {
    if (filter.min_rssi) |min| {
        const rssi = device.rssi orelse return false;
        if (rssi < min) return false;
    }
    if (filter.name_prefixes.len == 0 and filter.service_uuids.len == 0) return true;
    if (device.getName()) |name| {
        for (filter.name_prefixes) |prefix| {
            if (std.mem.startsWith(u8, name, prefix)) return true;
        }
    }
    for (filter.service_uuids) |wanted| {
        for (device.getServiceUuids()) |advertised| {
            if (wanted.eql(core.Uuid.fromBytes(advertised.bytes))) return true;
        }
    }
    return false;
}

fn isUnsupportedWriteType(err: zig_ble.BleError) bool {
    return switch (err) {
        error.NotSupported, error.ValueNotAllowed, error.InvalidParameter => true,
        else => false,
    };
}

fn mapBleError(err: zig_ble.BleError) transport.Error {
    return switch (err) {
        error.OutOfMemory, error.PoolExhausted => error.OutOfMemory,
        error.NotSupported => error.Unsupported,
        error.NotPowered, error.AdapterNotFound => error.NoAdapter,
        error.DeviceNotFound => error.NotReady,
        error.NotConnected, error.Disconnected => error.Disconnected,
        error.ConnectionTimeout, error.Timeout => error.ConnectionTimeout,
        error.ConnectionFailed, error.IoError, error.DaemonDisconnected => error.ConnectionFailed,
        error.CharacteristicNotFound, error.DescriptorNotFound => error.CharacteristicNotFound,
        error.PermissionDenied, error.AuthenticationFailed, error.InsufficientAuthentication, error.InsufficientEncryption => error.PermissionDenied,
        else => error.BackendFailure,
    };
}
