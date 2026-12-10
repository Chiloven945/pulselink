const std = @import("std");
const core = @import("pulselink_core");
const protocol = @import("pulselink_protocol");
const util = @import("pulselink_util");
const ws_client = @import("websocket/client.zig");
const options = @import("options.zig");
const errors = @import("error.zig");

const Io = std.Io;

pub const WsError = errors.WsError;
pub const Options = options.Options;
pub const SocketState = options.SocketState;
pub const SocketEvent = options.SocketEvent;
pub const WsEvent = options.WsEvent;

const Pending = struct {
    req_id: []u8,
    done: bool = false,
    result_json: ?[]u8 = null,
    error_message: ?[]u8 = null,
    condition: Io.Condition = .init,
};

const App = struct {
    allocator: std.mem.Allocator,
    inner: *Inner,
    client_id: []u8,
    pending_mutex: Io.Mutex = .init,
    pending: std.ArrayList(*Pending) = .empty,
    events: util.EventBus(WsEvent),
    detached: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    cache_mutex: Io.Mutex = .init,
    cache_arena: *std.heap.ArenaAllocator,
    cached: []protocol.socket.v4.RemoteDevice = &.{},

    fn init(allocator: std.mem.Allocator, inner: *Inner, client_id: []const u8) !*App {
        const self = try allocator.create(App);
        const arena = try allocator.create(std.heap.ArenaAllocator);
        arena.* = .init(allocator);
        self.* = .{
            .allocator = allocator,
            .inner = inner,
            .client_id = try allocator.dupe(u8, client_id),
            .events = util.EventBus(WsEvent).init(allocator),
            .cache_arena = arena,
        };
        return self;
    }

    fn deinit(self: *App, io: Io) void {
        self.failAll(io);
        self.pending_mutex.lockUncancelable(io);
        for (self.pending.items) |pending| self.freePending(pending);
        self.pending.deinit(self.allocator);
        self.pending_mutex.unlock(io);
        self.events.deinit(io);
        self.cache_arena.deinit();
        self.allocator.destroy(self.cache_arena);
        self.allocator.free(self.client_id);
        self.allocator.destroy(self);
    }

    fn freePending(self: *App, pending: *Pending) void {
        self.allocator.free(pending.req_id);
        if (pending.result_json) |text| self.allocator.free(text);
        if (pending.error_message) |text| self.allocator.free(text);
        self.allocator.destroy(pending);
    }

    fn findPending(self: *App, req_id: []const u8) ?*Pending {
        for (self.pending.items) |pending| {
            if (std.mem.eql(u8, pending.req_id, req_id)) return pending;
        }
        return null;
    }

    fn removePending(self: *App, pending: *Pending) void {
        for (self.pending.items, 0..) |candidate, index| {
            if (candidate == pending) {
                _ = self.pending.orderedRemove(index);
                return;
            }
        }
    }

    fn completePending(
        self: *App,
        io: Io,
        req_id: []const u8,
        result_json: ?[]u8,
        error_message: ?[]u8,
    ) void {
        self.pending_mutex.lockUncancelable(io);
        if (self.findPending(req_id)) |pending| {
            pending.result_json = result_json;
            pending.error_message = error_message;
            pending.done = true;
            pending.condition.broadcast(io);
        } else {
            if (result_json) |text| self.allocator.free(text);
            if (error_message) |text| self.allocator.free(text);
        }
        self.pending_mutex.unlock(io);
    }

    fn failAll(self: *App, io: Io) void {
        self.pending_mutex.lockUncancelable(io);
        for (self.pending.items) |pending| {
            pending.done = true;
            pending.condition.broadcast(io);
        }
        self.pending_mutex.unlock(io);
    }

    fn snapshotDevices(self: *App, io: Io, allocator: std.mem.Allocator) WsError!DeviceSnapshot {
        const arena = allocator.create(std.heap.ArenaAllocator) catch return error.OutOfMemory;
        arena.* = .init(allocator);
        errdefer {
            arena.deinit();
            allocator.destroy(arena);
        }
        var list: std.ArrayList(protocol.socket.v4.RemoteDevice) = .empty;
        errdefer list.deinit(arena.allocator());

        self.cache_mutex.lockUncancelable(io);
        defer self.cache_mutex.unlock(io);
        for (self.cached) |device| {
            const value = deviceToValue(arena.allocator(), device) catch return error.OutOfMemory;
            list.append(arena.allocator(), protocol.socket.v4.RemoteDevice.fromValue(arena.allocator(), value) catch return error.InvalidParams) catch return error.OutOfMemory;
        }
        return .{ .arena = arena, .items = list.toOwnedSlice(arena.allocator()) catch return error.OutOfMemory };
    }

    fn snapshotDevice(self: *App, io: Io, allocator: std.mem.Allocator, slot_id: []const u8) WsError!?Device {
        const arena = allocator.create(std.heap.ArenaAllocator) catch return error.OutOfMemory;
        arena.* = .init(allocator);
        errdefer {
            arena.deinit();
            allocator.destroy(arena);
        }
        self.cache_mutex.lockUncancelable(io);
        defer self.cache_mutex.unlock(io);
        for (self.cached) |device| {
            if (!std.mem.eql(u8, device.slot_id, slot_id)) continue;
            const value = deviceToValue(arena.allocator(), device) catch return error.OutOfMemory;
            return .{ .arena = arena, .value = protocol.socket.v4.RemoteDevice.fromValue(arena.allocator(), value) catch return error.InvalidParams };
        }
        arena.deinit();
        allocator.destroy(arena);
        return null;
    }

    fn applyPatch(
        self: *App,
        added: []const protocol.socket.v4.RemoteDevice,
        removed: []const []const u8,
    ) !void {
        const arena = try self.allocator.create(std.heap.ArenaAllocator);
        arena.* = .init(self.allocator);
        errdefer {
            arena.deinit();
            self.allocator.destroy(arena);
        }

        var list: std.ArrayList(protocol.socket.v4.RemoteDevice) = .empty;
        defer list.deinit(arena.allocator());

        self.cache_mutex.lockUncancelable(self.inner.io);
        defer self.cache_mutex.unlock(self.inner.io);

        for (self.cached) |device| {
            var skip = false;
            for (removed) |slot| {
                if (std.mem.eql(u8, device.slot_id, slot)) {
                    skip = true;
                    break;
                }
            }
            if (skip) continue;
            const value = try deviceToValue(arena.allocator(), device);
            try list.append(arena.allocator(), try protocol.socket.v4.RemoteDevice.fromValue(arena.allocator(), value));
        }
        for (added) |device| {
            const value = try deviceToValue(arena.allocator(), device);
            try list.append(arena.allocator(), try protocol.socket.v4.RemoteDevice.fromValue(arena.allocator(), value));
        }

        const owned = try list.toOwnedSlice(arena.allocator());
        self.cache_arena.deinit();
        self.allocator.destroy(self.cache_arena);
        self.cache_arena = arena;
        self.cached = owned;
    }

    fn replaceSnapshot(self: *App, devices: []const protocol.socket.v4.RemoteDevice) !void {
        const arena = try self.allocator.create(std.heap.ArenaAllocator);
        arena.* = .init(self.allocator);
        errdefer {
            arena.deinit();
            self.allocator.destroy(arena);
        }
        var list: std.ArrayList(protocol.socket.v4.RemoteDevice) = .empty;
        defer list.deinit(arena.allocator());
        for (devices) |device| {
            const value = try deviceToValue(arena.allocator(), device);
            try list.append(arena.allocator(), try protocol.socket.v4.RemoteDevice.fromValue(arena.allocator(), value));
        }
        const owned = try list.toOwnedSlice(arena.allocator());
        self.cache_mutex.lockUncancelable(self.inner.io);
        defer self.cache_mutex.unlock(self.inner.io);
        self.cache_arena.deinit();
        self.allocator.destroy(self.cache_arena);
        self.cache_arena = arena;
        self.cached = owned;
    }
};

const Inner = struct {
    allocator: std.mem.Allocator,
    io: Io,
    options: Options,
    client: ws_client.Client,
    state_mutex: Io.Mutex = .init,
    state_condition: Io.Condition = .init,
    state: SocketState = .connecting,
    target_id: ?[]u8 = null,
    apps_mutex: Io.Mutex = .init,
    apps_condition: Io.Condition = .init,
    apps: std.ArrayList(*App) = .empty,
    retired_apps: std.ArrayList(*App) = .empty,
    refs: std.atomic.Value(u32) = std.atomic.Value(u32).init(1),
    next_req_id: u64 = 1,
    events: util.EventBus(SocketEvent),
    read_future: ?Io.Future(Io.Cancelable!void) = null,
    closed: bool = false,

    fn send(self: *Inner, text: []const u8) WsError!void {
        return self.client.writeText(self.io, text) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.Disconnected,
        };
    }

    fn setState(self: *Inner, state: SocketState) void {
        self.state_mutex.lockUncancelable(self.io);
        self.state = state;
        self.state_condition.broadcast(self.io);
        self.state_mutex.unlock(self.io);
        self.events.publish(self.io, .{ .state_changed = state });
    }

    fn setTarget(self: *Inner, target: []const u8) !void {
        self.state_mutex.lockUncancelable(self.io);
        defer self.state_mutex.unlock(self.io);
        if (self.target_id != null) return;
        self.target_id = try self.allocator.dupe(u8, target);
        self.state = .waiting_for_peer;
        self.state_condition.broadcast(self.io);
        self.events.publish(self.io, .{ .target_id = options.EventId.init(self.target_id.?) });
    }

    fn registerApp(self: *Inner, client_id: []const u8) !void {
        const app = try App.init(self.allocator, self, client_id);
        self.apps_mutex.lockUncancelable(self.io);
        defer self.apps_mutex.unlock(self.io);
        try self.apps.append(self.allocator, app);
        if (self.state != .ready) self.state = .ready;
        self.apps_condition.broadcast(self.io);
        self.events.publish(self.io, .{ .client_attached = options.EventId.init(app.client_id) });
    }

    fn removeApp(self: *Inner, client_id: []const u8) void {
        self.apps_mutex.lockUncancelable(self.io);
        defer self.apps_mutex.unlock(self.io);
        for (self.apps.items, 0..) |app, index| {
            if (std.mem.eql(u8, app.client_id, client_id)) {
                const removed = self.apps.orderedRemove(index);
                removed.detached.store(true, .release);
                removed.failAll(self.io);
                self.retired_apps.append(self.allocator, removed) catch {};
                self.events.publish(self.io, .{ .client_disconnected = options.EventId.init(removed.client_id) });
                if (self.apps.items.len == 0 and self.state != .closed) self.state = .waiting_for_peer;
                self.apps_condition.broadcast(self.io);
                return;
            }
        }
    }

    fn findApp(self: *Inner, client_id: []const u8) ?*App {
        for (self.apps.items) |app| {
            if (std.mem.eql(u8, app.client_id, client_id)) return app;
        }
        return null;
    }

    fn appByReqId(self: *Inner, req_id: []const u8) ?*App {
        for (self.apps.items) |app| {
            app.pending_mutex.lockUncancelable(self.io);
            const found = app.findPending(req_id) != null;
            app.pending_mutex.unlock(self.io);
            if (found) return app;
        }
        return null;
    }

    fn markClosed(self: *Inner) void {
        self.state_mutex.lockUncancelable(self.io);
        if (self.closed) {
            self.state_mutex.unlock(self.io);
            return;
        }
        self.closed = true;
        self.state = .closed;
        self.state_condition.broadcast(self.io);
        self.state_mutex.unlock(self.io);
        self.apps_mutex.lockUncancelable(self.io);
        for (self.apps.items) |app| {
            app.failAll(self.io);
            app.events.publish(self.io, .disconnected);
        }
        for (self.retired_apps.items) |app| app.failAll(self.io);
        self.apps_condition.broadcast(self.io);
        self.apps_mutex.unlock(self.io);
        self.events.publish(self.io, .{ .closed = .{ .code = null, .reason = "" } });
    }

    fn nextRequestId(self: *Inner, allocator: std.mem.Allocator) ![]u8 {
        self.apps_mutex.lockUncancelable(self.io);
        const id = self.next_req_id;
        self.next_req_id +%= 1;
        self.apps_mutex.unlock(self.io);
        return std.fmt.allocPrint(allocator, "req-{d}", .{id});
    }
};

pub const Devices = struct {
    parsed: std.json.Parsed(std.json.Value),
    items: []protocol.socket.v4.RemoteDevice,

    pub fn deinit(self: *Devices) void {
        self.parsed.deinit();
        self.items = &.{};
    }
};

pub const DeviceSnapshot = struct {
    arena: *std.heap.ArenaAllocator,
    items: []protocol.socket.v4.RemoteDevice,

    pub fn deinit(self: *DeviceSnapshot) void {
        const child = self.arena.child_allocator;
        self.arena.deinit();
        child.destroy(self.arena);
        self.* = undefined;
    }
};

pub const Device = struct {
    arena: *std.heap.ArenaAllocator,
    value: protocol.socket.v4.RemoteDevice,

    pub fn deinit(self: *Device) void {
        const child = self.arena.child_allocator;
        self.arena.deinit();
        child.destroy(self.arena);
        self.* = undefined;
    }
};

pub const OperationResult = struct {
    parsed: std.json.Parsed(std.json.Value),
    value: protocol.socket.v4.DeviceOperateResult,

    pub fn deinit(self: *OperationResult) void {
        self.parsed.deinit();
    }
};

pub const AppClient = struct {
    inner: *Inner,
    app: *App,

    pub fn deinit(self: AppClient, io: Io) void {
        releaseInner(self.inner, io);
    }

    pub fn clientId(self: AppClient) []const u8 {
        return self.app.client_id;
    }

    pub fn subscribe(self: AppClient, io: Io, allocator: std.mem.Allocator, capacity: usize) !*util.EventBus(WsEvent).Subscriber {
        return self.app.events.subscribe(io, allocator, capacity);
    }

    pub fn devices(self: AppClient, io: Io, allocator: std.mem.Allocator) WsError!DeviceSnapshot {
        return self.app.snapshotDevices(io, allocator);
    }

    pub fn device(self: AppClient, io: Io, allocator: std.mem.Allocator, slot_id: []const u8) WsError!?Device {
        return self.app.snapshotDevice(io, allocator, slot_id);
    }

    pub fn requestDevices(self: AppClient, io: Io, allocator: std.mem.Allocator, timeout: Io.Duration) WsError!Devices {
        var parsed = try self.request(io, allocator, "devices.get", null, timeout);
        errdefer parsed.deinit();
        const root = parsed.value;
        if (root != .object) return error.InvalidParams;
        const devices_value = root.object.get("devices") orelse return error.InvalidParams;
        const array = switch (devices_value) {
            .array => |array| array,
            else => return error.InvalidParams,
        };
        var list: std.ArrayList(protocol.socket.v4.RemoteDevice) = .empty;
        for (array.items) |item| {
            list.append(parsed.arena.allocator(), protocol.socket.v4.RemoteDevice.fromValue(parsed.arena.allocator(), item) catch return error.InvalidParams) catch return error.OutOfMemory;
        }
        const items = list.toOwnedSlice(parsed.arena.allocator()) catch return error.OutOfMemory;
        self.app.replaceSnapshot(items) catch {};
        return .{ .parsed = parsed, .items = items };
    }

    pub fn ping(self: AppClient, io: Io, allocator: std.mem.Allocator, timeout: Io.Duration) WsError!i64 {
        var parsed = try self.request(io, allocator, "ping", null, timeout);
        defer parsed.deinit();
        return switch (parsed.value) {
            .integer => |value| value,
            .string => |text| std.fmt.parseInt(i64, text, 10) catch return error.InvalidParams,
            else => error.InvalidParams,
        };
    }

    pub fn clearOperate(self: AppClient, io: Io, allocator: std.mem.Allocator, slot_id: ?[]const u8, channel: ?u8, timeout: Io.Duration) WsError!void {
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        var object: std.json.ObjectMap = .empty;
        if (slot_id) |slot| {
            const copy = arena.allocator().dupe(u8, slot) catch return error.OutOfMemory;
            object.put(arena.allocator(), "s", .{ .string = copy }) catch return error.OutOfMemory;
        }
        if (channel) |ch| {
            object.put(arena.allocator(), "c", .{ .integer = ch }) catch return error.OutOfMemory;
        }
        const value: std.json.Value = .{ .object = object };
        var parsed = try self.request(io, allocator, "device.op.clear", value, timeout);
        parsed.deinit();
    }

    pub fn submitOperate(
        self: AppClient,
        io: Io,
        allocator: std.mem.Allocator,
        operate: protocol.socket.v4.DeviceOperate,
        timeout: Io.Duration,
    ) WsError!OperationResult {
        operate.validate() catch return error.InvalidParams;
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const text = std.json.Stringify.valueAlloc(arena.allocator(), operate, .{}) catch return error.OutOfMemory;
        const value = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), text, .{}) catch return error.InvalidParams;
        var parsed = try self.request(io, allocator, "device.op", value, timeout);
        errdefer parsed.deinit();
        if (parsed.value != .object) return error.InvalidParams;
        const result = protocol.socket.v4.DeviceOperateResult.fromValue(parsed.arena.allocator(), parsed.value) catch return error.InvalidParams;
        return .{ .parsed = parsed, .value = result };
    }

    fn request(
        self: AppClient,
        io: Io,
        allocator: std.mem.Allocator,
        method: []const u8,
        data: ?std.json.Value,
        timeout: Io.Duration,
    ) WsError!std.json.Parsed(std.json.Value) {
        if (self.app.detached.load(.acquire)) return error.Disconnected;
        if (self.inner.closed) return error.Closed;
        const req_id = self.inner.nextRequestId(self.app.allocator) catch return error.OutOfMemory;
        errdefer self.app.allocator.free(req_id);

        const pending = self.app.allocator.create(Pending) catch return error.OutOfMemory;
        pending.* = .{ .req_id = req_id };
        self.app.pending_mutex.lockUncancelable(io);
        self.app.pending.append(self.app.allocator, pending) catch {
            self.app.pending_mutex.unlock(io);
            self.app.allocator.destroy(pending);
            return error.OutOfMemory;
        };
        self.app.pending_mutex.unlock(io);

        const out_json = buildRequestFrame(self.app.allocator, self.app.client_id, req_id, method, data) catch |err| {
            self.removeRequest(io, pending);
            return err;
        };
        defer self.app.allocator.free(out_json);
        self.inner.send(out_json) catch |err| {
            self.removeRequest(io, pending);
            return err;
        };

        self.app.pending_mutex.lockUncancelable(io);
        while (!pending.done) {
            pending.condition.waitTimeout(io, &self.app.pending_mutex, .{ .duration = .{ .raw = timeout, .clock = .awake } }) catch |err| switch (err) {
                error.Timeout => {
                    self.app.removePending(pending);
                    self.app.pending_mutex.unlock(io);
                    self.app.freePending(pending);
                    return error.RpcTimeout;
                },
                error.Canceled => {
                    self.app.removePending(pending);
                    self.app.pending_mutex.unlock(io);
                    self.app.freePending(pending);
                    return error.RpcTimeout;
                },
            };
        }
        const result_text = pending.result_json;
        const error_text = pending.error_message;
        pending.result_json = null;
        pending.error_message = null;
        self.app.removePending(pending);
        self.app.pending_mutex.unlock(io);
        self.app.freePending(pending);

        if (error_text) |text| {
            defer self.app.allocator.free(text);
            return error.RpcFailed;
        }
        const text = result_text orelse return error.InvalidParams;
        defer self.app.allocator.free(text);
        return std.json.parseFromSlice(std.json.Value, allocator, text, .{}) catch return error.InvalidParams;
    }

    fn removeRequest(self: AppClient, io: Io, pending: *Pending) void {
        self.app.pending_mutex.lockUncancelable(io);
        self.app.removePending(pending);
        self.app.pending_mutex.unlock(io);
        self.app.freePending(pending);
    }
};

fn buildRequestFrame(
    allocator: std.mem.Allocator,
    client_id: []const u8,
    req_id: []const u8,
    method: []const u8,
    data: ?std.json.Value,
) WsError![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const app_message = protocol.socket.v4.AppMessage{ .req = .{
        .req_id = req_id,
        .method = method,
        .data = data,
    } };
    const message_json = std.json.Stringify.valueAlloc(arena.allocator(), app_message, .{}) catch return error.OutOfMemory;
    const message_value = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), message_json, .{}) catch return error.InvalidParams;
    const frame = protocol.socket.v4.RelayFrame{ .message = .{
        .client_id = client_id,
        .data = message_value,
    } };
    return std.json.Stringify.valueAlloc(allocator, frame, .{}) catch return error.OutOfMemory;
}

fn destroyInner(inner: *Inner, io: Io) void {
    inner.client.close(io);
    if (inner.read_future) |*future| {
        _ = future.await(io) catch {};
        inner.read_future = null;
    }
    inner.client.deinit();
    inner.events.deinit(io);
    inner.apps_mutex.lockUncancelable(io);
    for (inner.apps.items) |app| app.deinit(io);
    for (inner.retired_apps.items) |app| app.deinit(io);
    inner.apps.deinit(inner.allocator);
    inner.retired_apps.deinit(inner.allocator);
    inner.apps_mutex.unlock(io);
    if (inner.target_id) |target| inner.allocator.free(target);
    inner.allocator.destroy(inner);
}

fn retainInner(inner: *Inner) void {
    _ = inner.refs.fetchAdd(1, .monotonic);
}

fn releaseInner(inner: *Inner, io: Io) void {
    if (inner.refs.fetchSub(1, .acq_rel) == 1) destroyInner(inner, io);
}

pub const Socket = struct {
    inner: *Inner,

    pub fn connect(io: Io, allocator: std.mem.Allocator, options_value: Options) WsError!Socket {
        var ws_conn = ws_client.Client.connect(io, allocator, .{
            .url = options_value.url,
            .connect_timeout_ms = options_value.connect_timeout_ms,
            .response_timeout_ms = options_value.response_timeout_ms,
            .max_message_size = options_value.max_message_size,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidUrl => return error.InvalidUrl,
            error.HandshakeFailed => return error.HandshakeFailed,
            else => return error.ConnectFailed,
        };
        var ws_conn_owned = true;
        errdefer if (ws_conn_owned) ws_conn.deinit();

        const inner = allocator.create(Inner) catch return error.OutOfMemory;
        inner.* = .{
            .allocator = allocator,
            .io = io,
            .options = options_value,
            .client = ws_conn,
            .events = util.EventBus(SocketEvent).init(allocator),
        };
        ws_conn_owned = false;
        inner.read_future = io.async(readLoop, .{inner});

        inner.state_mutex.lockUncancelable(io);
        while (inner.target_id == null and !inner.closed) {
            inner.state_condition.waitTimeout(io, &inner.state_mutex, .{ .duration = .{ .raw = std.Io.Duration.fromMilliseconds(options_value.connect_timeout_ms), .clock = .awake } }) catch |err| switch (err) {
                error.Timeout => break,
                error.Canceled => break,
            };
        }
        const paired = inner.target_id != null;
        inner.state_mutex.unlock(io);
        if (!paired) {
            destroyInner(inner, io);
            return error.NotPaired;
        }
        return .{ .inner = inner };
    }

    pub fn deinit(self: *Socket, io: Io) void {
        const inner = self.inner;
        if (!inner.closed) self.shutdown(io) catch {};
        if (inner.read_future) |*future| {
            _ = future.await(io) catch {};
            inner.read_future = null;
        }
        releaseInner(inner, io);
        self.* = undefined;
    }

    pub fn shutdown(self: *Socket, io: Io) WsError!void {
        const inner = self.inner;
        if (inner.closed) return error.Closed;
        inner.setState(.closing);
        inner.client.close(io);
        if (inner.read_future) |*future| _ = future.await(io) catch {};
        inner.markClosed();
    }

    pub fn targetId(self: Socket) []const u8 {
        const inner = self.inner;
        inner.state_mutex.lockUncancelable(inner.io);
        defer inner.state_mutex.unlock(inner.io);
        return inner.target_id orelse "";
    }

    pub fn state(self: Socket) SocketState {
        const inner = self.inner;
        inner.state_mutex.lockUncancelable(inner.io);
        defer inner.state_mutex.unlock(inner.io);
        return inner.state;
    }

    pub fn subscribe(self: Socket, io: Io, allocator: std.mem.Allocator, capacity: usize) !*util.EventBus(SocketEvent).Subscriber {
        return self.inner.events.subscribe(io, allocator, capacity);
    }

    pub fn waitForClient(self: Socket, io: Io, timeout: Io.Duration) WsError!AppClient {
        const inner = self.inner;
        const deadline = Io.Timestamp.now(io, .awake).nanoseconds + timeout.nanoseconds;
        while (true) {
            inner.apps_mutex.lockUncancelable(io);
            if (inner.apps.items.len != 0) {
                const app = inner.apps.items[0];
                retainInner(inner);
                inner.apps_mutex.unlock(io);
                return .{ .inner = inner, .app = app };
            }
            inner.apps_mutex.unlock(io);
            if (inner.closed or inner.state == .closed) return error.Closed;
            if (Io.Timestamp.now(io, .awake).nanoseconds >= deadline) return error.RpcTimeout;
            Io.sleep(io, .fromMilliseconds(10), .awake) catch return error.Closed;
        }
    }

    pub fn client(self: Socket, client_id: []const u8) ?AppClient {
        const inner = self.inner;
        inner.apps_mutex.lockUncancelable(inner.io);
        defer inner.apps_mutex.unlock(inner.io);
        if (inner.findApp(client_id)) |app| {
            retainInner(inner);
            return .{ .inner = inner, .app = app };
        }
        return null;
    }

    pub fn clients(self: Socket, allocator: std.mem.Allocator) ![]AppClient {
        const inner = self.inner;
        inner.apps_mutex.lockUncancelable(inner.io);
        defer inner.apps_mutex.unlock(inner.io);
        const out = try allocator.alloc(AppClient, inner.apps.items.len);
        for (inner.apps.items, 0..) |app, index| {
            retainInner(inner);
            out[index] = .{ .inner = inner, .app = app };
        }
        return out;
    }
};

fn readLoop(inner: *Inner) Io.Cancelable!void {
    while (!inner.closed) {
        const message = inner.client.read(100) catch break;
        if (message) |msg| {
            handleMessageValue(inner, msg) catch {};
            inner.client.done(msg);
            if (msg.type == .close) break;
        }
    }
    inner.markClosed();
}

fn handleMessageValue(inner: *Inner, message: anytype) !void {
    switch (message.type) {
        .text, .binary => try handleText(inner, message.data),
        .ping => inner.client.writePong(inner.io, message.data) catch {},
        .pong => {},
        .close => {},
    }
}

fn handleText(inner: *Inner, text: []const u8) !void {
    var parsed = protocol.socket.v4.json.parseValue(
        protocol.socket.v4.RelayFrame,
        protocol.socket.v4.RelayFrame.fromValue,
        inner.allocator,
        text,
    ) catch return;
    defer parsed.deinit();

    switch (parsed.value) {
        .hello => |target| {
            try inner.setTarget(target);
        },
        .client_attached => |client_id| {
            try inner.registerApp(client_id);
        },
        .client_disconnected => |client_id| {
            inner.removeApp(client_id);
        },
        .message => |message_frame| {
            try handleAppMessage(inner, message_frame.client_id, message_frame.data);
        },
        .heartbeat => inner.events.publish(inner.io, .heartbeat),
        .pong => |ts| inner.events.publish(inner.io, .{ .pong = ts }),
        .idle_timeout => {
            inner.events.publish(inner.io, .idle_timeout);
            inner.markClosed();
        },
        .error_frame => |err| {
            _ = err;
            inner.events.publish(inner.io, .{ .error_name = "relay error" });
        },
        else => {},
    }
}

fn handleAppMessage(inner: *Inner, client_id: ?[]const u8, data: std.json.Value) !void {
    var arena = std.heap.ArenaAllocator.init(inner.allocator);
    defer arena.deinit();
    const message = protocol.socket.v4.AppMessage.fromValue(arena.allocator(), data) catch return;

    switch (message) {
        .resp => |response| {
            const app = if (client_id) |id| inner.findApp(id) else null;
            const target = app orelse inner.appByReqId(response.req_id) orelse return;
            var result_text: ?[]u8 = null;
            var error_text: ?[]u8 = null;
            if (response.error_message) |text| {
                error_text = try target.allocator.dupe(u8, text);
            } else if (response.result) |result| {
                result_text = std.json.Stringify.valueAlloc(target.allocator, result, .{}) catch null;
            }
            target.completePending(inner.io, response.req_id, result_text, error_text);
        },
        .ev => |app_event| {
            const app = if (client_id) |id| inner.findApp(id) else if (inner.apps.items.len == 1) inner.apps.items[0] else null;
            if (app) |target| try applyEvent(target, app_event, data);
        },
        .req => {},
    }
}

fn applyEvent(app: *App, event: protocol.socket.v4.AppEvent, raw: std.json.Value) !void {
    switch (event) {
        .devices_snapshot => |snapshot| {
            app.replaceSnapshot(snapshot.devices) catch {};
            app.events.publish(app.inner.io, .{ .devices_snapshot = snapshot.devices.len });
        },
        .devices_patch => |patch| {
            app.applyPatch(patch.added, patch.removed) catch {};
            app.events.publish(app.inner.io, .{ .devices_patch = .{
                .added = patch.added.len,
                .removed = patch.removed.len,
            } });
        },
        .slots_patch => {
            _ = raw;
            app.events.publish(app.inner.io, .slots_patch);
        },
        .custom_action => |action| {
            app.events.publish(app.inner.io, .{ .custom_action = action });
        },
        .unknown => {},
    }
}

fn deviceToValue(allocator: std.mem.Allocator, device: protocol.socket.v4.RemoteDevice) !std.json.Value {
    const text = try std.json.Stringify.valueAlloc(allocator, device, .{});
    return std.json.parseFromSliceLeaky(std.json.Value, allocator, text, .{});
}

test "request frame contains t and escapes client id" {
    const text = try buildRequestFrame(std.testing.allocator, "app-\"x", "req-1", "devices.get", null);
    defer std.testing.allocator.free(text);
    var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, text, .{});
    defer parsed.deinit();
    const object = parsed.value.object;
    try std.testing.expectEqualStrings("message", object.get("type").?.string);
    try std.testing.expectEqualStrings("app-\"x", object.get("clientId").?.string);
    const data = object.get("data").?.object;
    try std.testing.expectEqualStrings("req", data.get("t").?.string);
    try std.testing.expectEqualStrings("devices.get", data.get("m").?.string);
}
