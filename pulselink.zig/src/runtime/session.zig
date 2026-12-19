const std = @import("std");
const core = @import("pulselink_core");
const pattern = @import("pulselink_pattern");
const protocol = @import("pulselink_protocol");
const transport = @import("pulselink_transport");
const util = @import("pulselink_util");

const config = @import("config.zig");
const error_mod = @import("error.zig");
const state_mod = @import("state.zig");
const event = @import("event.zig");
const safety = @import("safety.zig");
const sequence = @import("sequence.zig");
const scheduler = @import("scheduler.zig");

const coyote_v3_filter = transport.ScanFilter{
    .name_prefixes = &.{protocol.coyote.v3.gatt.device_name},
    .service_uuids = &.{protocol.coyote.v3.gatt.service_control},
};

pub const RuntimeError = error_mod.RuntimeError;
pub const Config = config.Config;
pub const SafetyPolicy = config.SafetyPolicy;
pub const ReconnectPolicy = config.ReconnectPolicy;
pub const CoyoteV3Balance = config.CoyoteV3Balance;
pub const CoyoteV3State = state_mod.CoyoteV3State;
pub const CoyoteV3Settings = state_mod.CoyoteV3Settings;
pub const PatternId = state_mod.PatternId;
pub const PlayOptions = state_mod.PlayOptions;
pub const StopOutcome = state_mod.StopOutcome;
pub const IntensityChange = state_mod.IntensityChange;
pub const CoyoteV3Event = event.CoyoteV3Event;
pub const RequestId = u64;

const Io = std.Io;
const EventQueue = Io.Queue(Event);

pub const Result = union(enum) {
    intensity: IntensityChange,
    void_result,
    play: PatternId,
    stop: StopOutcome,
    err: RuntimeError,
};

const Command = union(enum) {
    set_intensity: struct {
        request_id: RequestId,
        channel: core.Channel,
        value: core.Intensity,
    },
    adjust_intensity: struct {
        request_id: RequestId,
        channel: core.Channel,
        delta: core.IntensityDelta,
    },
    set_soft_limit: struct {
        request_id: RequestId,
        channel: core.Channel,
        value: core.Intensity,
    },
    set_balance: struct {
        request_id: RequestId,
        balance: CoyoteV3Balance,
    },
    play: struct {
        request_id: RequestId,
        pattern: pattern.Pattern,
        options: PlayOptions,
    },
    stop_playback: struct {
        request_id: RequestId,
        id: PatternId,
    },
    stop: struct {
        request_id: RequestId,
    },
    reconnect: struct {
        request_id: RequestId,
    },
    shutdown: struct {
        request_id: RequestId,
    },
};

const Event = union(enum) {
    command: Command,
    tick,
    b1: [4]u8,
    battery: u8,
    link_ended,
    reconnect_success: transport.Link,
    reconnect_failed: u32,
};

const IntensityRequest = struct {
    request_id: RequestId,
    channel: core.Channel,
    operation: protocol.coyote.v3.IntensityOp,
    target: core.Intensity,
};

const Pending = union(enum) {
    intensity: struct {
        request_id: RequestId,
        sequence: protocol.coyote.v3.Sequence,
        channel: core.Channel,
        target: core.Intensity,
        deadline_ns: i96,
    },
    stop: struct {
        request_id: RequestId,
        sequence: protocol.coyote.v3.Sequence,
        deadline_ns: i96,
    },
};

const Playback = struct {
    id: PatternId,
    pattern: pattern.Pattern,
    started_ns: i96,
    last_frame_index: usize,
};

const Inner = struct {
    allocator: std.mem.Allocator,
    io: Io,
    config: Config,
    backend: transport.Backend,
    target: transport.ReconnectTarget,

    queue_buffer: [256]Event = undefined,
    queue: EventQueue,
    replies: util.ReplyTable(Result),
    events: util.EventBus(CoyoteV3Event),

    state_mutex: Io.Mutex = .init,
    state: CoyoteV3State = .{},

    link: ?transport.Link = null,
    link_tasks: Io.Group = .init,
    timer_tasks: Io.Group = .init,
    reconnect_tasks: Io.Group = .init,
    actor_future: ?Io.Future(Io.Cancelable!void) = null,
    timer_started: bool = false,

    closed: bool = false,
    link_lost: bool = false,
    reconnect_running: bool = false,

    sequence: sequence.SequenceAllocator = .{},
    pending: ?Pending = null,
    intensity_queue: std.ArrayList(IntensityRequest) = .empty,
    desired: core.ChannelMap(core.Observed(core.Intensity)) = .init(.unknown, .unknown),
    settings: ?CoyoteV3Settings = null,
    playback: ?Playback = null,
    next_pattern_id: PatternId = 1,
    last_tick_ns: i96 = 0,
    reconnect_reply: ?RequestId = null,
};

pub const Session = struct {
    inner: *Inner,

    pub fn connect(
        io: Io,
        allocator: std.mem.Allocator,
        backend: transport.Backend,
        device: transport.DiscoveredDevice,
        cfg: Config,
    ) RuntimeError!Session {
        const inner = allocator.create(Inner) catch return error.OutOfMemory;
        inner.* = .{
            .allocator = allocator,
            .io = io,
            .config = cfg,
            .backend = backend,
            .target = .{ .id = device.id, .filter = coyote_v3_filter },
            .queue = undefined,
            .replies = .{},
            .events = util.EventBus(CoyoteV3Event).init(allocator),
        };
        inner.queue = .init(&inner.queue_buffer);
        inner.last_tick_ns = Io.Timestamp.now(io, .awake).nanoseconds;

        var session = Session{ .inner = inner };
        session.initialize(device) catch |err| {
            session.destroyWithoutActor();
            return err;
        };
        return session;
    }

    pub fn deinit(self: *Session, io: Io) void {
        const inner = self.inner;
        if (!inner.closed) {
            inner.queue.putOne(io, .{ .command = .{ .shutdown = .{ .request_id = 0 } } }) catch {};
        }
        if (inner.actor_future) |*future| {
            _ = future.await(io) catch {};
            inner.actor_future = null;
        }
        inner.timer_tasks.cancel(io);
        inner.link_tasks.cancel(io);
        inner.reconnect_tasks.cancel(io);
        inner.events.deinit(io);
        inner.replies.close(io);
        inner.intensity_queue.deinit(inner.allocator);
        if (inner.playback) |*playback| playback.pattern.deinit();
        if (inner.link) |link| link.deinit(io);
        inner.allocator.destroy(inner);
        self.* = undefined;
    }

    pub fn state(self: *Session, io: Io) CoyoteV3State {
        const inner = self.inner;
        inner.state_mutex.lockUncancelable(io);
        defer inner.state_mutex.unlock(io);
        return inner.state;
    }

    pub fn subscribe(
        self: *Session,
        io: Io,
        allocator: std.mem.Allocator,
        capacity: usize,
    ) !*util.EventBus(CoyoteV3Event).Subscriber {
        return self.inner.events.subscribe(io, allocator, capacity);
    }

    pub fn setIntensity(self: *Session, io: Io, channel: core.Channel, value: core.Intensity) RuntimeError!RequestId {
        const inner = self.inner;
        const id = try self.reserve(io);
        self.enqueue(io, .{ .command = .{ .set_intensity = .{
            .request_id = id,
            .channel = channel,
            .value = value,
        } } }) catch |err| {
            inner.replies.abandon(io, id);
            return err;
        };
        return id;
    }

    pub fn adjustIntensity(self: *Session, io: Io, channel: core.Channel, delta: core.IntensityDelta) RuntimeError!RequestId {
        const inner = self.inner;
        const id = try self.reserve(io);
        self.enqueue(io, .{ .command = .{ .adjust_intensity = .{
            .request_id = id,
            .channel = channel,
            .delta = delta,
        } } }) catch |err| {
            inner.replies.abandon(io, id);
            return err;
        };
        return id;
    }

    pub fn setSoftLimit(self: *Session, io: Io, channel: core.Channel, value: core.Intensity) RuntimeError!RequestId {
        const inner = self.inner;
        const id = try self.reserve(io);
        self.enqueue(io, .{ .command = .{ .set_soft_limit = .{
            .request_id = id,
            .channel = channel,
            .value = value,
        } } }) catch |err| {
            inner.replies.abandon(io, id);
            return err;
        };
        return id;
    }

    pub fn setBalance(self: *Session, io: Io, balance: CoyoteV3Balance) RuntimeError!RequestId {
        const inner = self.inner;
        const id = try self.reserve(io);
        self.enqueue(io, .{ .command = .{ .set_balance = .{
            .request_id = id,
            .balance = balance,
        } } }) catch |err| {
            inner.replies.abandon(io, id);
            return err;
        };
        return id;
    }

    pub fn play(self: *Session, io: Io, source: *const pattern.Pattern, options: PlayOptions) RuntimeError!RequestId {
        const inner = self.inner;
        const id = try self.reserve(io);
        const owned = pattern.Pattern.init(inner.allocator, source.frames, source.looped) catch |err| {
            inner.replies.abandon(io, id);
            return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.Empty => error.NotReady,
                else => error.Transport,
            };
        };
        self.enqueue(io, .{ .command = .{ .play = .{
            .request_id = id,
            .pattern = owned,
            .options = options,
        } } }) catch |err| {
            var mutable = owned;
            mutable.deinit();
            inner.replies.abandon(io, id);
            return err;
        };
        return id;
    }

    pub fn stopPlayback(self: *Session, io: Io, id: PatternId) RuntimeError!RequestId {
        const inner = self.inner;
        const request_id = try self.reserve(io);
        self.enqueue(io, .{ .command = .{ .stop_playback = .{
            .request_id = request_id,
            .id = id,
        } } }) catch |err| {
            inner.replies.abandon(io, request_id);
            return err;
        };
        return request_id;
    }

    pub fn stop(self: *Session, io: Io) RuntimeError!RequestId {
        const inner = self.inner;
        const id = try self.reserve(io);
        self.enqueue(io, .{ .command = .{ .stop = .{ .request_id = id } } }) catch |err| {
            inner.replies.abandon(io, id);
            return err;
        };
        return id;
    }

    pub fn reconnect(self: *Session, io: Io) RuntimeError!RequestId {
        const inner = self.inner;
        const id = try self.reserve(io);
        self.enqueue(io, .{ .command = .{ .reconnect = .{ .request_id = id } } }) catch |err| {
            inner.replies.abandon(io, id);
            return err;
        };
        return id;
    }

    pub fn shutdown(self: *Session, io: Io) RuntimeError!void {
        const inner = self.inner;
        if (inner.closed) return error.Closed;
        const id = try self.reserve(io);
        self.enqueue(io, .{ .command = .{ .shutdown = .{ .request_id = id } } }) catch |err| {
            inner.replies.abandon(io, id);
            return err;
        };
        const result = try self.wait(io, id, .fromSeconds(5));
        return switch (result) {
            .err => |err| err,
            else => {},
        };
    }

    pub fn wait(self: *Session, io: Io, id: RequestId, timeout: Io.Duration) RuntimeError!Result {
        const inner = self.inner;
        const result = inner.replies.wait(io, id, timeout) catch |err| switch (err) {
            error.Busy => return error.Busy,
            error.Closed => return error.Closed,
            error.NotFound => return error.Closed,
            error.Timeout => return error.Timeout,
            error.Canceled => return error.Canceled,
        };
        return switch (result) {
            .err => |err| err,
            else => result,
        };
    }

    fn reserve(self: *Session, io: Io) RuntimeError!RequestId {
        return self.inner.replies.reserve(io) catch |err| switch (err) {
            error.Busy => error.Busy,
            error.Closed => error.Closed,
            else => error.Busy,
        };
    }

    fn enqueue(self: *Session, io: Io, ev: Event) RuntimeError!void {
        self.inner.queue.putOne(io, ev) catch |err| switch (err) {
            error.Closed => return error.Closed,
            error.Canceled => return error.Canceled,
        };
    }

    fn initialize(self: *Session, device: transport.DiscoveredDevice) RuntimeError!void {
        const inner = self.inner;
        const link = inner.backend.connect(inner.io, device) catch |err| return mapTransport(err);

        var b1_stream = link.subscribe(inner.io, protocol.coyote.v3.gatt.char_notify) catch |err| {
            link.deinit(inner.io);
            return mapTransport(err);
        };
        var battery_stream: ?transport.NotificationStream = link.subscribe(inner.io, protocol.coyote.v3.gatt.char_battery) catch null;

        var battery_value: ?core.BatteryLevel = null;
        var battery_buffer: [8]u8 = undefined;
        if (link.read(inner.io, protocol.coyote.v3.gatt.char_battery, &battery_buffer)) |len| {
            if (len == 1) battery_value = protocol.coyote.v3.battery.decodeBattery(battery_buffer[0..1]) catch null;
        } else |_| {}

        const settings = inner.settings orelse state_mod.defaultSettings(inner.config);
        const bf = protocol.coyote.v3.BfCommand{
            .soft_limit = settings.soft_limit,
            .frequency_balance = settings.frequency_balance,
            .intensity_balance = settings.intensity_balance,
        };
        link.write(inner.io, protocol.coyote.v3.gatt.char_write, &bf.encode(), .auto) catch |err| {
            b1_stream.deinit(inner.io);
            if (battery_stream) |*stream| stream.deinit(inner.io);
            link.deinit(inner.io);
            return mapTransport(err);
        };

        inner.link = link;
        inner.settings = settings;
        inner.link_lost = false;
        inner.sequence.reset();
        inner.pending = null;
        inner.intensity_queue.clearRetainingCapacity();
        inner.desired = .init(.unknown, .unknown);

        inner.state_mutex.lockUncancelable(inner.io);
        inner.state.common.connection = .ready;
        inner.state.common.battery = if (battery_value) |value| .{ .known = value } else .unknown;
        inner.state.common.channels = .init(
            .{ .intensity = .unknown, .soft_limit = .{ .known = settings.soft_limit.a } },
            .{ .intensity = .unknown, .soft_limit = .{ .known = settings.soft_limit.b } },
        );
        inner.state.settings = .{ .known = settings };
        inner.state.last_b1 = null;
        inner.state.pattern = null;
        inner.state.common.touch(Io.Timestamp.now(inner.io, .awake).nanoseconds);
        inner.state_mutex.unlock(inner.io);

        inner.timer_tasks = .init;
        inner.timer_tasks.async(inner.io, tickLoop, .{inner});
        inner.timer_started = true;

        inner.link_tasks = .init;
        inner.link_tasks.async(inner.io, pumpB1, .{ inner, b1_stream });
        if (battery_stream) |stream| {
            inner.link_tasks.async(inner.io, pumpBattery, .{ inner, stream });
        }

        inner.actor_future = inner.io.async(runActor, .{inner});
        inner.events.publish(inner.io, .{ .device = .{ .connection_changed = .ready } });
        if (battery_value) |value| {
            inner.events.publish(inner.io, .{ .device = .{ .battery_changed = value } });
        }
    }

    fn destroyWithoutActor(self: *Session) void {
        const inner = self.inner;
        inner.events.deinit(inner.io);
        inner.replies.close(inner.io);
        inner.intensity_queue.deinit(inner.allocator);
        inner.allocator.destroy(inner);
        self.* = undefined;
    }
};

fn mapTransport(err: transport.Error) RuntimeError {
    return switch (err) {
        error.NoAdapter, error.NotReady => error.NotReady,
        error.Disconnected => error.Disconnected,
        error.ConnectionFailed, error.ConnectionTimeout, error.Timeout => error.Transport,
        error.PermissionDenied => error.Transport,
        error.Unsupported => error.Unsupported,
        error.CharacteristicNotFound => error.Unsupported,
        error.OutOfMemory => error.OutOfMemory,
        error.BackendFailure => error.Transport,
    };
}

fn runActor(inner: *Inner) Io.Cancelable!void {
    while (true) {
        const ev = inner.queue.getOne(inner.io) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            error.Closed => return,
        };
        handleEvent(inner, ev) catch |err| {
            inner.events.publish(inner.io, .{ .device = .{ .error_name = @errorName(err) } });
        };
        if (inner.closed) return;
    }
}

fn tickLoop(inner: *Inner) Io.Cancelable!void {
    while (true) {
        try io_sleep(inner.io, inner.config.tick_interval);
        inner.queue.putOne(inner.io, .tick) catch return;
    }
}

fn io_sleep(io: Io, duration: Io.Duration) Io.Cancelable!void {
    return Io.sleep(io, duration, .awake);
}

fn pumpB1(inner: *Inner, stream: transport.NotificationStream) Io.Cancelable!void {
    var stream_value = stream;
    defer stream_value.deinit(inner.io);
    while (true) {
        const data = stream_value.next(inner.io) catch {
            _ = inner.queue.putOne(inner.io, .link_ended) catch {};
            return;
        } orelse {
            _ = inner.queue.putOne(inner.io, .link_ended) catch {};
            return;
        };
        if (data.len != 4) continue;
        var bytes: [4]u8 = undefined;
        @memcpy(&bytes, data[0..4]);
        inner.queue.putOne(inner.io, .{ .b1 = bytes }) catch return;
    }
}

fn pumpBattery(inner: *Inner, stream: transport.NotificationStream) Io.Cancelable!void {
    var stream_value = stream;
    defer stream_value.deinit(inner.io);
    while (true) {
        const data = stream_value.next(inner.io) catch {
            _ = inner.queue.putOne(inner.io, .link_ended) catch {};
            return;
        };
        if (data) |bytes| {
            if (bytes.len != 1) continue;
            inner.queue.putOne(inner.io, .{ .battery = bytes[0] }) catch return;
        } else {
            _ = inner.queue.putOne(inner.io, .link_ended) catch {};
            return;
        }
    }
}

fn handleEvent(inner: *Inner, ev: Event) !void {
    switch (ev) {
        .command => |command| try handleCommand(inner, command),
        .tick => try handleTick(inner),
        .b1 => |bytes| try handleB1(inner, bytes),
        .battery => |value| try handleBattery(inner, value),
        .link_ended => try linkLost(inner),
        .reconnect_success => |link| try handleReconnectSuccess(inner, link),
        .reconnect_failed => |attempts| try handleReconnectFailed(inner, attempts),
    }
}

fn handleCommand(inner: *Inner, command: Command) !void {
    switch (command) {
        .set_intensity => |cmd| try commandSetIntensity(inner, cmd),
        .adjust_intensity => |cmd| try commandAdjustIntensity(inner, cmd),
        .set_soft_limit => |cmd| try commandSetSoftLimit(inner, cmd),
        .set_balance => |cmd| try commandSetBalance(inner, cmd),
        .play => |cmd| try commandPlay(inner, cmd),
        .stop_playback => |cmd| try commandStopPlayback(inner, cmd),
        .stop => |cmd| try commandStop(inner, cmd),
        .reconnect => |cmd| try commandReconnect(inner, cmd),
        .shutdown => |cmd| try commandShutdown(inner, cmd.request_id),
    }
}

fn commandSetIntensity(inner: *Inner, cmd: anytype) !void {
    if (!isReady(inner)) {
        complete(inner, cmd.request_id, .{ .err = error.NotReady });
        return;
    }
    const settings = inner.settings orelse {
        complete(inner, cmd.request_id, .{ .err = error.NotReady });
        return;
    };
    const soft = settings.soft_limit.get(cmd.channel);
    safety.checkAbsolute(&inner.config.safety, cmd.channel, cmd.value, soft) catch |err| {
        complete(inner, cmd.request_id, .{ .err = err });
        return;
    };
    if (try queueIntensity(inner, .{
        .request_id = cmd.request_id,
        .channel = cmd.channel,
        .operation = .{ .set = cmd.value },
        .target = cmd.value,
    })) {
        inner.desired.set(cmd.channel, .{ .known = cmd.value });
    }
}

fn commandAdjustIntensity(inner: *Inner, cmd: anytype) !void {
    if (!isReady(inner)) {
        complete(inner, cmd.request_id, .{ .err = error.NotReady });
        return;
    }
    const current = inner.desired.get(cmd.channel).value() orelse {
        complete(inner, cmd.request_id, .{ .err = error.NotReady });
        return;
    };
    safety.checkDelta(&inner.config.safety, cmd.channel, cmd.delta) catch |err| {
        complete(inner, cmd.request_id, .{ .err = err });
        return;
    };
    const magnitude: u8 = @intCast(@min(cmd.delta.magnitude(), 200));
    const target = if (cmd.delta.value() >= 0)
        current.saturatingAdd(magnitude)
    else
        current.saturatingSub(magnitude);

    const settings = inner.settings orelse {
        complete(inner, cmd.request_id, .{ .err = error.NotReady });
        return;
    };
    safety.checkAbsolute(&inner.config.safety, cmd.channel, target, settings.soft_limit.get(cmd.channel)) catch |err| {
        complete(inner, cmd.request_id, .{ .err = err });
        return;
    };

    const operation: protocol.coyote.v3.IntensityOp = if (cmd.delta.isZero())
        .keep
    else if (cmd.delta.value() > 0)
        .{ .increase = core.Intensity.init(magnitude) catch core.Intensity.max }
    else
        .{ .decrease = core.Intensity.init(magnitude) catch core.Intensity.max };

    if (try queueIntensity(inner, .{
        .request_id = cmd.request_id,
        .channel = cmd.channel,
        .operation = operation,
        .target = target,
    })) {
        inner.desired.set(cmd.channel, .{ .known = target });
    }
}

fn queueIntensity(inner: *Inner, request: IntensityRequest) !bool {
    const capacity = @max(inner.config.command_capacity, 1);
    if (inner.intensity_queue.items.len >= capacity) {
        complete(inner, request.request_id, .{ .err = error.Busy });
        return false;
    }
    try inner.intensity_queue.append(inner.allocator, request);
    return true;
}

fn commandSetSoftLimit(inner: *Inner, cmd: anytype) !void {
    if (!isReady(inner)) {
        complete(inner, cmd.request_id, .{ .err = error.NotReady });
        return;
    }
    var settings = inner.settings orelse state_mod.defaultSettings(inner.config);
    settings.soft_limit.set(cmd.channel, cmd.value);
    writeSettings(inner, settings) catch |err| {
        complete(inner, cmd.request_id, .{ .err = err });
        return;
    };
    inner.settings = settings;
    inner.state_mutex.lockUncancelable(inner.io);
    inner.state.settings = .{ .known = settings };
    inner.state.common.channels.getPtr(cmd.channel).soft_limit = .{ .known = cmd.value };
    inner.state_mutex.unlock(inner.io);
    inner.events.publish(inner.io, .{ .device = .settings_changed });
    complete(inner, cmd.request_id, .void_result);
}

fn commandSetBalance(inner: *Inner, cmd: anytype) !void {
    if (!isReady(inner)) {
        complete(inner, cmd.request_id, .{ .err = error.NotReady });
        return;
    }
    var settings = inner.settings orelse state_mod.defaultSettings(inner.config);
    settings.frequency_balance = cmd.balance.frequency;
    settings.intensity_balance = cmd.balance.intensity;
    writeSettings(inner, settings) catch |err| {
        complete(inner, cmd.request_id, .{ .err = err });
        return;
    };
    inner.settings = settings;
    inner.state_mutex.lockUncancelable(inner.io);
    inner.state.settings = .{ .known = settings };
    inner.state_mutex.unlock(inner.io);
    inner.events.publish(inner.io, .{ .device = .settings_changed });
    complete(inner, cmd.request_id, .void_result);
}

fn writeSettings(inner: *Inner, settings: CoyoteV3Settings) RuntimeError!void {
    const link = inner.link orelse return error.NotReady;
    const bf = protocol.coyote.v3.BfCommand{
        .soft_limit = settings.soft_limit,
        .frequency_balance = settings.frequency_balance,
        .intensity_balance = settings.intensity_balance,
    };
    link.write(inner.io, protocol.coyote.v3.gatt.char_write, &bf.encode(), .auto) catch return error.Transport;
}

fn commandPlay(inner: *Inner, cmd: anytype) !void {
    if (!isReady(inner)) {
        var owned = cmd.pattern;
        owned.deinit();
        complete(inner, cmd.request_id, .{ .err = error.NotReady });
        return;
    }
    if (inner.playback != null) {
        if (!cmd.options.replace) {
            var owned = cmd.pattern;
            owned.deinit();
            complete(inner, cmd.request_id, .{ .err = error.Busy });
            return;
        }
        finishPlayback(inner, .replaced);
    }
    const id = inner.next_pattern_id;
    inner.next_pattern_id +%= 1;
    inner.playback = .{
        .id = id,
        .pattern = cmd.pattern,
        .started_ns = Io.Timestamp.now(inner.io, .awake).nanoseconds,
        .last_frame_index = 0,
    };
    inner.state_mutex.lockUncancelable(inner.io);
    inner.state.pattern = .{
        .id = id,
        .elapsed_ms = 0,
        .frame_index = 0,
        .looped = inner.playback.?.pattern.looped,
    };
    inner.state_mutex.unlock(inner.io);
    inner.events.publish(inner.io, .{ .pattern_started = id });
    complete(inner, cmd.request_id, .{ .play = id });
}

fn commandStopPlayback(inner: *Inner, cmd: anytype) !void {
    if (inner.playback) |playback| {
        if (playback.id == cmd.id) {
            finishPlayback(inner, .stopped);
            sendSilence(inner) catch {};
        }
    }
    complete(inner, cmd.request_id, .void_result);
}

fn commandStop(inner: *Inner, cmd: anytype) !void {
    if (!isReady(inner)) {
        complete(inner, cmd.request_id, .{ .err = error.NotReady });
        return;
    }
    finishPlayback(inner, .stopped);
    failPending(inner, error.Canceled);
    while (inner.intensity_queue.pop()) |request| {
        complete(inner, request.request_id, .{ .err = error.Canceled });
    }

    const sequence_value = inner.sequence.next();
    const command = protocol.coyote.v3.B0Command{
        .sequence = sequence_value,
        .intensity = .{
            .a = .{ .set = core.Intensity.min },
            .b = .{ .set = core.Intensity.min },
        },
    };
    const link = inner.link orelse {
        complete(inner, cmd.request_id, .{ .err = error.NotReady });
        return;
    };
    link.write(inner.io, protocol.coyote.v3.gatt.char_write, &command.encode(), .auto) catch {
        complete(inner, cmd.request_id, .{ .err = error.Transport });
        return;
    };
    inner.pending = .{ .stop = .{
        .request_id = cmd.request_id,
        .sequence = sequence_value,
        .deadline_ns = Io.Timestamp.now(inner.io, .awake).nanoseconds + inner.config.ack_timeout.nanoseconds,
    } };
}

fn commandReconnect(inner: *Inner, cmd: anytype) !void {
    if (isReady(inner)) {
        complete(inner, cmd.request_id, .void_result);
        return;
    }
    if (inner.reconnect_running) {
        complete(inner, cmd.request_id, .{ .err = error.Busy });
        return;
    }
    inner.reconnect_reply = cmd.request_id;
    startReconnect(inner);
}

fn commandShutdown(inner: *Inner, request_id: RequestId) !void {
    inner.closed = true;
    finishPlayback(inner, .stopped);
    failPending(inner, error.Closed);
    while (inner.intensity_queue.pop()) |request| {
        complete(inner, request.request_id, .{ .err = error.Closed });
    }
    inner.timer_tasks.cancel(inner.io);
    inner.link_tasks.cancel(inner.io);
    inner.reconnect_tasks.cancel(inner.io);
    if (inner.link) |link| {
        sendZeroIntensity(inner) catch {};
        link.disconnect(inner.io) catch {};
    }
    inner.state_mutex.lockUncancelable(inner.io);
    inner.state.common.connection = .disconnected;
    inner.state.pattern = null;
    inner.state_mutex.unlock(inner.io);
    complete(inner, request_id, .void_result);
    inner.replies.failAll(inner.io);
    inner.events.publish(inner.io, .closed);
}

fn isReady(inner: *Inner) bool {
    inner.state_mutex.lockUncancelable(inner.io);
    defer inner.state_mutex.unlock(inner.io);
    return inner.state.common.connection == .ready and inner.link != null;
}

fn handleTick(inner: *Inner) !void {
    const now = Io.Timestamp.now(inner.io, .awake).nanoseconds;
    const tick_ns = inner.config.tick_interval.nanoseconds;
    const lag_threshold_ns = inner.config.lag_threshold.nanoseconds;

    if (inner.pending) |pending| {
        switch (pending) {
            .intensity => |p| if (now >= p.deadline_ns) {
                inner.pending = null;
                inner.state_mutex.lockUncancelable(inner.io);
                inner.state.common.channels.getPtr(p.channel).intensity = .unknown;
                inner.state_mutex.unlock(inner.io);
                inner.desired.set(p.channel, .unknown);
                inner.events.publish(inner.io, .{ .ack_timeout = p.sequence.value() });
                inner.events.publish(inner.io, .{ .device = .{ .intensity_changed = .{
                    .channel = p.channel,
                    .intensity = .unknown,
                    .source = .unknown,
                } } });
                complete(inner, p.request_id, .{ .err = error.AckTimeout });
            },
            .stop => |p| if (now >= p.deadline_ns) {
                inner.pending = null;
                complete(inner, p.request_id, .{ .stop = .best_effort });
            },
        }
    }

    if (inner.last_tick_ns != 0 and now - inner.last_tick_ns > tick_ns + lag_threshold_ns) {
        const behind = now - inner.last_tick_ns - tick_ns;
        inner.events.publish(inner.io, .{ .lag = .{ .behind_ms = @intCast(@divTrunc(behind, 1_000_000)) } });
    }
    inner.last_tick_ns = now;

    var intensity_op: protocol.coyote.v3.StereoIntensityOp = .{};
    var sequence_value: protocol.coyote.v3.Sequence = .zero;

    if (inner.pending == null and inner.intensity_queue.items.len != 0) {
        const request = inner.intensity_queue.orderedRemove(0);
        {
            const sequence_next = inner.sequence.next();
            inner.pending = .{ .intensity = .{
                .request_id = request.request_id,
                .sequence = sequence_next,
                .channel = request.channel,
                .target = request.target,
                .deadline_ns = now + inner.config.ack_timeout.nanoseconds,
            } };
            switch (request.channel) {
                .a => intensity_op.a = request.operation,
                .b => intensity_op.b = request.operation,
            }
            sequence_value = sequence_next;
        }
    }

    var frame = pattern.StereoFrame.silent();
    if (inner.playback) |*playback| {
        const elapsed_ms = scheduler.elapsedMs(playback.started_ns, now);
        if (playback.pattern.frameAtElapsed(elapsed_ms)) |current| {
            frame = current.*;
            playback.last_frame_index = scheduler.frameIndex(elapsed_ms);
            inner.state_mutex.lockUncancelable(inner.io);
            if (inner.state.pattern) |*pattern_state| {
                pattern_state.elapsed_ms = elapsed_ms;
                pattern_state.frame_index = playback.last_frame_index;
            }
            inner.state_mutex.unlock(inner.io);
        } else {
            finishPlayback(inner, .completed);
        }
    }

    const active = inner.playback != null or inner.pending != null or inner.intensity_queue.items.len != 0;
    if (active) {
        const command = protocol.coyote.v3.B0Command{
            .sequence = sequence_value,
            .intensity = intensity_op,
            .waveform = .{
                .a = frameToWaveform(frame.a),
                .b = frameToWaveform(frame.b),
            },
        };
        const link = inner.link orelse return;
        link.write(inner.io, protocol.coyote.v3.gatt.char_write, &command.encode(), .auto) catch {
            try linkLost(inner);
            return;
        };
    }
}

fn frameToWaveform(frame: pattern.ChannelFrame) protocol.coyote.v3.ChannelWaveform {
    return switch (frame) {
        .active => |samples| .{ .active = samples },
        .silent => .silent,
    };
}

fn handleB1(inner: *Inner, bytes: [4]u8) !void {
    const message = protocol.coyote.v3.B1Message.decode(&bytes) catch {
        inner.events.publish(inner.io, .{ .device = .{ .error_name = "invalid B1" } });
        return;
    };
    inner.state_mutex.lockUncancelable(inner.io);
    inner.state.last_b1 = message;
    for (core.Channel.all) |channel| {
        inner.state.common.channels.getPtr(channel).intensity = .{ .known = message.intensity.get(channel) };
    }
    inner.state.common.touch(Io.Timestamp.now(inner.io, .awake).nanoseconds);
    inner.state_mutex.unlock(inner.io);

    for (core.Channel.all) |channel| {
        const pending_matches = if (inner.pending) |pending| switch (pending) {
            .intensity => |p| p.channel == channel and p.sequence.value() == message.sequence.value(),
            .stop => false,
        } else false;
        if (!pending_matches) {
            inner.desired.set(channel, .{ .known = message.intensity.get(channel) });
        }
        inner.events.publish(inner.io, .{ .device = .{ .intensity_changed = .{
            .channel = channel,
            .intensity = .{ .known = message.intensity.get(channel) },
            .source = .device,
        } } });
    }

    if (inner.pending) |pending| {
        switch (pending) {
            .intensity => |p| {
                if (message.sequence.value() == p.sequence.value()) {
                    inner.desired.set(p.channel, .{ .known = message.intensity.get(p.channel) });
                    inner.pending = null;
                    complete(inner, p.request_id, .{ .intensity = .{
                        .channel = p.channel,
                        .requested = p.target,
                        .applied = message.intensity.get(p.channel),
                    } });
                } else if (message.sequence.value() != 0) {
                    inner.events.publish(inner.io, .{ .b1_mismatch = .{
                        .expected = p.sequence.value(),
                        .received = message.sequence.value(),
                    } });
                }
            },
            .stop => |p| {
                if (message.sequence.value() == p.sequence.value()) {
                    inner.pending = null;
                    complete(inner, p.request_id, .{ .stop = .acknowledged });
                }
            },
        }
    }
}

fn handleBattery(inner: *Inner, value: u8) !void {
    const level = protocol.coyote.v3.battery.decodeBattery(&.{value}) catch return;
    inner.state_mutex.lockUncancelable(inner.io);
    inner.state.common.battery = .{ .known = level };
    inner.state.common.touch(Io.Timestamp.now(inner.io, .awake).nanoseconds);
    inner.state_mutex.unlock(inner.io);
    inner.events.publish(inner.io, .{ .device = .{ .battery_changed = level } });
}

fn complete(inner: *Inner, id: RequestId, result: Result) void {
    inner.replies.complete(inner.io, id, result);
}

fn failPending(inner: *Inner, err: RuntimeError) void {
    if (inner.pending) |pending| {
        switch (pending) {
            .intensity => |p| complete(inner, p.request_id, .{ .err = err }),
            .stop => |p| complete(inner, p.request_id, .{ .err = err }),
        }
        inner.pending = null;
    }
}

fn finishPlayback(inner: *Inner, reason: state_mod.PlayEndReason) void {
    if (inner.playback) |*playback| {
        const id = playback.id;
        playback.pattern.deinit();
        inner.playback = null;
        inner.state_mutex.lockUncancelable(inner.io);
        inner.state.pattern = null;
        inner.state_mutex.unlock(inner.io);
        inner.events.publish(inner.io, .{ .pattern_finished = .{ .id = id, .reason = reason } });
    }
}

fn sendSilence(inner: *Inner) RuntimeError!void {
    const link = inner.link orelse return error.NotReady;
    const command = protocol.coyote.v3.B0Command{ .sequence = .zero };
    link.write(inner.io, protocol.coyote.v3.gatt.char_write, &command.encode(), .auto) catch return error.Transport;
}

fn sendZeroIntensity(inner: *Inner) RuntimeError!void {
    const link = inner.link orelse return error.NotReady;
    const command = protocol.coyote.v3.B0Command{
        .sequence = inner.sequence.next(),
        .intensity = .{
            .a = .{ .set = core.Intensity.min },
            .b = .{ .set = core.Intensity.min },
        },
    };
    link.write(inner.io, protocol.coyote.v3.gatt.char_write, &command.encode(), .auto) catch return error.Transport;
}

fn linkLost(inner: *Inner) !void {
    if (inner.link_lost) return;
    inner.link_lost = true;
    inner.reconnect_running = false;
    inner.timer_tasks.cancel(inner.io);
    inner.link_tasks.cancel(inner.io);

    failPending(inner, error.Disconnected);
    while (inner.intensity_queue.pop()) |request| {
        complete(inner, request.request_id, .{ .err = error.Disconnected });
    }
    finishPlayback(inner, .link_lost);

    if (inner.link) |link| {
        sendZeroIntensity(inner) catch {};
        link.disconnect(inner.io) catch {};
        link.deinit(inner.io);
        inner.link = null;
    }

    inner.state_mutex.lockUncancelable(inner.io);
    inner.state.common.connection = .degraded;
    inner.state.common.channels.getPtr(.a).intensity = .unknown;
    inner.state.common.channels.getPtr(.b).intensity = .unknown;
    inner.state.pattern = null;
    inner.state_mutex.unlock(inner.io);
    inner.desired = .init(.unknown, .unknown);
    inner.events.publish(inner.io, .{ .device = .{ .connection_changed = .degraded } });

    if (inner.config.reconnect.enabled) {
        startReconnect(inner);
    } else {
        inner.state_mutex.lockUncancelable(inner.io);
        inner.state.common.connection = .disconnected;
        inner.state_mutex.unlock(inner.io);
        inner.events.publish(inner.io, .{ .device = .{ .connection_changed = .disconnected } });
    }
}

fn startReconnect(inner: *Inner) void {
    if (inner.reconnect_running) return;
    inner.reconnect_running = true;
    inner.state_mutex.lockUncancelable(inner.io);
    inner.state.common.connection = .reconnecting;
    inner.state_mutex.unlock(inner.io);
    inner.events.publish(inner.io, .{ .device = .{ .connection_changed = .reconnecting } });
    inner.reconnect_tasks = .init;
    inner.reconnect_tasks.async(inner.io, reconnectTask, .{inner});
}

fn reconnectTask(inner: *Inner) Io.Cancelable!void {
    const policy = inner.config.reconnect;
    var attempt: u32 = 1;
    while (attempt <= policy.max_attempts) : (attempt += 1) {
        const shift: u5 = @intCast(@min(attempt - 1, 16));
        var delay = policy.initial_backoff;
        var i: u5 = 0;
        while (i < shift) : (i += 1) {
            delay = .fromNanoseconds(delay.nanoseconds * 2);
        }
        if (delay.nanoseconds > policy.max_backoff.nanoseconds) delay = policy.max_backoff;
        if (policy.jitter and (attempt % 2 == 0)) {
            delay = .fromNanoseconds(delay.nanoseconds + @divTrunc(delay.nanoseconds, 10));
            if (delay.nanoseconds > policy.max_backoff.nanoseconds) delay = policy.max_backoff;
        }
        inner.events.publish(inner.io, .{ .reconnecting = .{
            .attempt = attempt,
            .delay_ms = @intCast(@divTrunc(delay.nanoseconds, 1_000_000)),
        } });
        try io_sleep(inner.io, delay);
        if (inner.backend.reconnect(inner.io, inner.target)) |link| {
            inner.queue.putOne(inner.io, .{ .reconnect_success = link }) catch {
                link.disconnect(inner.io) catch {};
                link.deinit(inner.io);
            };
            return;
        } else |_| {}
    }
    inner.queue.putOne(inner.io, .{ .reconnect_failed = policy.max_attempts }) catch return;
}

fn handleReconnectSuccess(inner: *Inner, link: transport.Link) !void {
    inner.reconnect_tasks.cancel(inner.io);
    inner.reconnect_running = false;
    inner.link_lost = false;

    const settings = inner.settings orelse state_mod.defaultSettings(inner.config);
    var b1_stream = link.subscribe(inner.io, protocol.coyote.v3.gatt.char_notify) catch {
        link.deinit(inner.io);
        try handleReconnectFailed(inner, inner.config.reconnect.max_attempts);
        return;
    };
    var battery_stream: ?transport.NotificationStream = link.subscribe(inner.io, protocol.coyote.v3.gatt.char_battery) catch null;
    var battery_value: ?core.BatteryLevel = null;
    var battery_buffer: [8]u8 = undefined;
    if (link.read(inner.io, protocol.coyote.v3.gatt.char_battery, &battery_buffer)) |len| {
        if (len == 1) battery_value = protocol.coyote.v3.battery.decodeBattery(battery_buffer[0..1]) catch null;
    } else |_| {}

    const bf = protocol.coyote.v3.BfCommand{
        .soft_limit = settings.soft_limit,
        .frequency_balance = settings.frequency_balance,
        .intensity_balance = settings.intensity_balance,
    };
    link.write(inner.io, protocol.coyote.v3.gatt.char_write, &bf.encode(), .auto) catch {
        b1_stream.deinit(inner.io);
        if (battery_stream) |*stream| stream.deinit(inner.io);
        link.deinit(inner.io);
        try handleReconnectFailed(inner, inner.config.reconnect.max_attempts);
        return;
    };

    inner.link = link;
    inner.link_lost = false;
    inner.sequence.reset();
    inner.pending = null;
    inner.intensity_queue.clearRetainingCapacity();
    inner.desired = .init(.unknown, .unknown);

    inner.state_mutex.lockUncancelable(inner.io);
    inner.state.common.connection = .ready;
    inner.state.common.battery = if (battery_value) |value| .{ .known = value } else .unknown;
    inner.state.common.channels = .init(
        .{ .intensity = .unknown, .soft_limit = .{ .known = settings.soft_limit.a } },
        .{ .intensity = .unknown, .soft_limit = .{ .known = settings.soft_limit.b } },
    );
    inner.state.settings = .{ .known = settings };
    inner.state.pattern = null;
    inner.state_mutex.unlock(inner.io);

    inner.timer_tasks = .init;
    inner.timer_tasks.async(inner.io, tickLoop, .{inner});

    inner.link_tasks = .init;
    inner.link_tasks.async(inner.io, pumpB1, .{ inner, b1_stream });
    if (battery_stream) |stream| inner.link_tasks.async(inner.io, pumpBattery, .{ inner, stream });

    inner.events.publish(inner.io, .reconnected);
    inner.events.publish(inner.io, .{ .device = .{ .connection_changed = .ready } });
    if (inner.reconnect_reply) |id| {
        inner.reconnect_reply = null;
        complete(inner, id, .void_result);
    }
}

fn handleReconnectFailed(inner: *Inner, attempts: u32) !void {
    inner.reconnect_tasks.cancel(inner.io);
    inner.reconnect_running = false;
    inner.state_mutex.lockUncancelable(inner.io);
    inner.state.common.connection = .disconnected;
    inner.state_mutex.unlock(inner.io);
    inner.events.publish(inner.io, .{ .reconnect_failed = .{ .attempts = attempts } });
    inner.events.publish(inner.io, .{ .device = .{ .connection_changed = .disconnected } });
    if (inner.reconnect_reply) |id| {
        inner.reconnect_reply = null;
        complete(inner, id, .{ .err = error.ReconnectFailed });
    }
}

fn waitForIntensity(session: *Session, channel: core.Channel, expected: u8) !void {
    for (0..100) |_| {
        const current = session.state(std.testing.io);
        if (current.common.channels.get(channel).intensity.value()) |value| {
            if (value.value() == expected) return;
        }
        std.Io.sleep(std.testing.io, .fromMilliseconds(5), .awake) catch return error.Canceled;
    }
    return error.Timeout;
}

fn latestB0(link: *transport.mock.MockLink) ?transport.mock.WriteRecord {
    var found: ?transport.mock.WriteRecord = null;
    var index: usize = 0;
    while (link.writeAt(std.testing.io, index)) |record| : (index += 1) {
        if (record.data.len == 20 and record.data[0] == 0xB0) found = record;
    }
    return found;
}
fn waitForCommand(link: *transport.mock.MockLink, start: usize) !transport.mock.WriteRecord {
    var index = start;
    for (0..200) |_| {
        while (link.writeAt(std.testing.io, index)) |record| : (index += 1) {
            if (record.data.len == 20 and record.data[0] == 0xB0 and record.data[1] >> 4 != 0) return record;
        }
        try std.Io.sleep(std.testing.io, .fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}


test "session ACK round trip and stop" {
    const core_mod = @import("pulselink_core");
    const transport_mod = @import("pulselink_transport");
    var mock = transport_mod.mock.MockBackend.init(std.testing.allocator);
    defer mock.deinit();
    try mock.addDevice(.{
        .id = core_mod.BleAddress.parse("aa:bb:cc:dd:ee:ff") catch unreachable,
        .name = "47L121000",
    });

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const backend = mock.asBackend();
    const devices = backend.scan(std.testing.io, arena.allocator(), .{ .name_prefixes = &.{"47L"} }, .fromSeconds(1)) catch unreachable;
    var session = Session.connect(std.testing.io, std.testing.allocator, backend, devices[0], .{
        .ack_timeout = .fromMilliseconds(200),
        .tick_interval = .fromMilliseconds(10),
    }) catch unreachable;
    defer session.deinit(std.testing.io);

    const value = core_mod.Intensity.init(10) catch unreachable;
    const request_id = session.setIntensity(std.testing.io, .a, value) catch unreachable;

    const link = mock.last_link orelse unreachable;
    const seq = (try waitForCommand(link, 0)).data[1] >> 4;
    link.pushNotification(std.testing.io, core_mod.Uuid.from16(0x150B), &.{ 0xB1, seq, 10, 0 }) catch unreachable;
    const result = session.wait(std.testing.io, request_id, .fromSeconds(1)) catch unreachable;
    try std.testing.expectEqual(@as(u8, 10), result.intensity.applied.value());

    const stop_id = session.stop(std.testing.io) catch unreachable;
    const stop_result = session.wait(std.testing.io, stop_id, .fromSeconds(1)) catch unreachable;
    try std.testing.expect(stop_result == .stop);
    session.shutdown(std.testing.io) catch unreachable;
}

test "session ACK timeout marks intensity unknown" {
    const core_mod = @import("pulselink_core");
    const transport_mod = @import("pulselink_transport");
    var mock = transport_mod.mock.MockBackend.init(std.testing.allocator);
    defer mock.deinit();
    try mock.addDevice(.{
        .id = core_mod.BleAddress.parse("aa:bb:cc:dd:ee:01") catch unreachable,
        .name = "47L121000",
    });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const backend = mock.asBackend();
    const devices = backend.scan(std.testing.io, arena.allocator(), .{}, .fromSeconds(1)) catch unreachable;
    var session = Session.connect(std.testing.io, std.testing.allocator, backend, devices[0], .{
        .ack_timeout = .fromMilliseconds(20),
        .tick_interval = .fromMilliseconds(10),
    }) catch unreachable;
    defer session.deinit(std.testing.io);

    const value = core_mod.Intensity.init(20) catch unreachable;
    const request_id = session.setIntensity(std.testing.io, .a, value) catch unreachable;
    const result = session.wait(std.testing.io, request_id, .fromSeconds(1));
    try std.testing.expectError(error.AckTimeout, result);
    const current = session.state(std.testing.io);
    try std.testing.expect(current.common.channels.a.intensity.value() == null);
}

test "session plays a pattern and stops" {
    const core_mod = @import("pulselink_core");
    const pattern_mod = @import("pulselink_pattern");
    const transport_mod = @import("pulselink_transport");
    var mock = transport_mod.mock.MockBackend.init(std.testing.allocator);
    defer mock.deinit();
    try mock.addDevice(.{
        .id = core_mod.BleAddress.parse("aa:bb:cc:dd:ee:02") catch unreachable,
        .name = "47L121000",
    });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const backend = mock.asBackend();
    const devices = backend.scan(std.testing.io, arena.allocator(), .{}, .fromSeconds(1)) catch unreachable;
    var session = Session.connect(std.testing.io, std.testing.allocator, backend, devices[0], .{
        .tick_interval = .fromMilliseconds(10),
    }) catch unreachable;
    defer session.deinit(std.testing.io);

    const silent = pattern_mod.StereoFrame.silent();
    var source = pattern_mod.Pattern.init(std.testing.allocator, &.{ silent, silent }, true) catch unreachable;
    defer source.deinit();
    const play_id = session.play(std.testing.io, &source, .{}) catch unreachable;
    const play_result = session.wait(std.testing.io, play_id, .fromSeconds(1)) catch unreachable;
    try std.testing.expect(play_result == .play);

    const link = mock.last_link.?;
    const start = link.writeCount(std.testing.io);
    const stop_id = try session.stop(std.testing.io);
    const seq = (try waitForCommand(link, start)).data[1] >> 4;
    try link.pushNotification(std.testing.io, core_mod.Uuid.from16(0x150B), &.{ 0xB1, seq, 0, 0 });
    const result = try session.wait(std.testing.io, stop_id, .fromSeconds(1));
    try std.testing.expectEqual(StopOutcome.acknowledged, result.stop);
}

test "adjust sends relative magnitude and uses B1 baseline" {
    const core_mod = @import("pulselink_core");
    const transport_mod = @import("pulselink_transport");
    var mock = transport_mod.mock.MockBackend.init(std.testing.allocator);
    defer mock.deinit();
    try mock.addDevice(.{
        .id = core_mod.BleAddress.parse("aa:bb:cc:dd:ee:04") catch unreachable,
        .name = "47L121000",
    });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const backend = mock.asBackend();
    const devices = backend.scan(std.testing.io, arena.allocator(), .{}, .fromSeconds(1)) catch unreachable;
    var session = Session.connect(std.testing.io, std.testing.allocator, backend, devices[0], .{
        .tick_interval = .fromMilliseconds(10),
    }) catch unreachable;
    defer session.deinit(std.testing.io);

    const link = mock.last_link orelse unreachable;
    link.pushNotification(std.testing.io, core_mod.Uuid.from16(0x150B), &.{ 0xB1, 0, 50, 50 }) catch unreachable;
    try waitForIntensity(&session, .a, 50);

    const request_id = session.adjustIntensity(std.testing.io, .a, try core_mod.IntensityDelta.init(10)) catch unreachable;
    const b0 = try waitForCommand(link, 0);
    try std.testing.expectEqual(@as(u8, 0b01), (b0.data[1] >> 2) & 0b11);
    try std.testing.expectEqual(@as(u8, 10), b0.data[2]);
    const seq = (b0.data[1] >> 4) & 0x0f;
    link.pushNotification(std.testing.io, core_mod.Uuid.from16(0x150B), &.{ 0xB1, seq, 60, 50 }) catch unreachable;
    const result = session.wait(std.testing.io, request_id, .fromSeconds(1)) catch unreachable;
    try std.testing.expectEqual(@as(u8, 60), result.intensity.applied.value());
}

test "consecutive intensity commands use the queued baseline" {
    const core_mod = @import("pulselink_core");
    const transport_mod = @import("pulselink_transport");
    var mock = transport_mod.mock.MockBackend.init(std.testing.allocator);
    defer mock.deinit();
    try mock.addDevice(.{
        .id = core_mod.BleAddress.parse("aa:bb:cc:dd:ee:05") catch unreachable,
        .name = "47L121000",
    });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const backend = mock.asBackend();
    const devices = backend.scan(std.testing.io, arena.allocator(), .{}, .fromSeconds(1)) catch unreachable;
    var cfg = Config{
        .tick_interval = .fromMilliseconds(10),
    };
    cfg.safety.max_intensity = .init(
        core_mod.Intensity.init(100) catch unreachable,
        core_mod.Intensity.init(100) catch unreachable,
    );
    var session = Session.connect(std.testing.io, std.testing.allocator, backend, devices[0], cfg) catch unreachable;
    defer session.deinit(std.testing.io);

    const link = mock.last_link orelse unreachable;
    link.pushNotification(std.testing.io, core_mod.Uuid.from16(0x150B), &.{ 0xB1, 0, 50, 50 }) catch unreachable;
    try waitForIntensity(&session, .a, 50);

    _ = session.setIntensity(std.testing.io, .a, core_mod.Intensity.init(100) catch unreachable) catch unreachable;
    const adjust_id = session.adjustIntensity(std.testing.io, .a, core_mod.IntensityDelta.init(10) catch unreachable) catch unreachable;
    try std.testing.expectError(error.SafetyLimit, session.wait(std.testing.io, adjust_id, .fromSeconds(1)));
}

test "shutdown sends zero intensity" {
    const core_mod = @import("pulselink_core");
    const transport_mod = @import("pulselink_transport");
    var mock = transport_mod.mock.MockBackend.init(std.testing.allocator);
    defer mock.deinit();
    try mock.addDevice(.{
        .id = core_mod.BleAddress.parse("aa:bb:cc:dd:ee:06") catch unreachable,
        .name = "47L121000",
    });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const backend = mock.asBackend();
    const devices = backend.scan(std.testing.io, arena.allocator(), .{}, .fromSeconds(1)) catch unreachable;
    var session = Session.connect(std.testing.io, std.testing.allocator, backend, devices[0], .{
        .tick_interval = .fromMilliseconds(10),
    }) catch unreachable;
    defer session.deinit(std.testing.io);

    session.shutdown(std.testing.io) catch unreachable;
    const link = mock.last_link orelse return error.TestUnexpectedResult;
    const b0 = latestB0(link) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u8, 0b1111), b0.data[1] & 0b1111);
    try std.testing.expectEqual(@as(u8, 0), b0.data[2]);
    try std.testing.expectEqual(@as(u8, 0), b0.data[3]);
}
