const std = @import("std");

const core = @import("pulselink_core");
const protocol = @import("pulselink_protocol");
const v2 = protocol.coyote.v2;
const paw = protocol.paw_prints;
const op = protocol.opossum;
const transport = @import("pulselink_transport");

const control = core.Uuid.from16(0x150A);
const notify = core.Uuid.from16(0x150B);
const Error = transport.Error || protocol.ProtocolError;

pub const Message = union(enum) {
    coyote_v2: v2.PwmAb2,
    paw_prints: paw.Message,
    civet: protocol.civet.PressureReport,
    opossum: op.Message,
};

/// A single-owner BLE session. Consume notifications with next to keep channel state current.
pub const AccessorySession = struct {
    link: transport.Link,
    kind: core.DeviceKind,
    stream: transport.NotificationStream,
    battery: ?core.BatteryLevel = null,
    pwm: v2.PwmAb2 = .{},
    vibration: core.ChannelMap([4]u8) = .{ .a = @splat(0), .b = @splat(0) },
    closed: bool = false,

    pub fn init(io: std.Io, link: transport.Link, kind: core.DeviceKind) transport.Error!AccessorySession {
        errdefer {
            link.disconnect(io) catch {};
            link.deinit(io);
        }
        const characteristic = switch (kind) {
            .coyote_v2 => v2.pwm_ab2,
            .civet, .opossum, .paw_prints => notify,
            else => return error.Unsupported,
        };
        var session = AccessorySession{
            .link = link,
            .kind = kind,
            .stream = try link.subscribe(io, characteristic),
        };
        errdefer session.stream.deinit(io);
        if (kind == .paw_prints) {
            try link.write(io, control, &(paw.Trigger.encode(.none, 0) catch unreachable), .auto);
        } else {
            session.refreshBattery(io) catch {};
        }
        return session;
    }

    pub fn refreshBattery(self: *AccessorySession, io: std.Io) Error!void {
        if (self.closed) return error.Disconnected;
        if (self.kind == .paw_prints) return error.Unsupported;
        var buf: [8]u8 = undefined;
        const n = try self.link.read(io, .from16(0x1500), &buf);
        self.battery = try protocol.coyote.v3.battery.decodeBattery(buf[0..n]);
    }

    pub fn next(self: *AccessorySession, io: std.Io) Error!?Message {
        if (self.closed) return null;
        const data = try self.stream.next(io) orelse return null;
        switch (self.kind) {
            .coyote_v2 => {
                self.pwm = try v2.PwmAb2.decode(data);
                return .{ .coyote_v2 = self.pwm };
            },
            .paw_prints => {
                const msg = try paw.Message.decode(data);
                if (msg == .info) self.battery = msg.info.battery;
                return .{ .paw_prints = msg };
            },
            .civet => return .{ .civet = try protocol.civet.PressureReport.decode(data) },
            .opossum => return .{ .opossum = try op.Message.decode(data) },
            else => return error.Unsupported,
        }
    }

    fn send(self: *AccessorySession, io: std.Io, kind: core.DeviceKind, uuid: core.Uuid, data: []const u8) transport.Error!void {
        if (self.closed) return error.Disconnected;
        if (self.kind != kind) return error.Unsupported;
        try self.link.write(io, uuid, data, .auto);
    }

    pub fn setPwmIntensity(self: *AccessorySession, io: std.Io, channel: core.Channel, value: v2.CoyoteV2Intensity) transport.Error!void {
        var pair = self.pwm;
        switch (channel) {
            .a => pair.a = value,
            .b => pair.b = value,
        }
        try self.send(io, .coyote_v2, v2.pwm_ab2, &pair.encode());
        self.pwm = pair;
    }

    pub fn setPulse(self: *AccessorySession, io: std.Io, channel: core.Channel, pulse: v2.PwmPulse) transport.Error!void {
        try self.send(io, .coyote_v2, if (channel == .a) v2.pwm_a34 else v2.pwm_b34, &pulse.encode());
    }

    pub fn setTrigger(self: *AccessorySession, io: std.Io, trigger: paw.Trigger, color: u8) Error!void {
        try self.send(io, .paw_prints, control, &try trigger.encode(color));
    }

    pub fn resetParameter(self: *AccessorySession, io: std.Io) transport.Error!void {
        try self.send(io, .paw_prints, control, &.{0x5F});
    }

    pub fn detectAngles(self: *AccessorySession, io: std.Io) transport.Error!void {
        try self.send(io, .paw_prints, control, &.{0x60});
    }

    pub fn shoulderLight(self: *AccessorySession, io: std.Io, color: u8) transport.Error!void {
        try self.send(io, .paw_prints, control, &.{ 0x70, color });
    }

    pub fn flashShoulderLight(self: *AccessorySession, io: std.Io, a: u8, b: u8, speed: u8) transport.Error!void {
        try self.send(io, .paw_prints, control, &.{ 0x70, a, b, speed });
    }

    pub fn reportPressure(self: *AccessorySession, io: std.Io, enabled: bool, color: u8) transport.Error!void {
        try self.send(io, .civet, control, &protocol.civet.report(enabled, color));
    }

    pub fn configurePressure(self: *AccessorySession, io: std.Io, reset: bool, orientation: ?u8) Error!void {
        try self.send(io, .civet, control, &try protocol.civet.configure(reset, orientation));
    }

    pub fn indicator(self: *AccessorySession, io: std.Io, color: u8, buttons: bool) transport.Error!void {
        try self.send(io, .opossum, control, &op.indicator(color, buttons));
    }

    pub fn setIntensity(self: *AccessorySession, io: std.Io, a: ?core.Intensity, b: ?core.Intensity) transport.Error!void {
        try self.send(io, .opossum, control, &op.setIntensity(a, b));
    }

    pub fn vibrate(self: *AccessorySession, io: std.Io, channel: core.Channel, samples: [4]u8) Error!void {
        var pair = self.vibration;
        pair.getPtr(channel).* = samples;
        try self.send(io, .opossum, control, &try op.vibrate(pair.a, pair.b));
        self.vibration = pair;
    }

    pub fn syncDisplay(self: *AccessorySession, io: std.Io, a: core.Intensity, b: core.Intensity) transport.Error!void {
        if ((self.link.mtu() orelse 0) < 24) return error.Unsupported;
        try self.send(io, .opossum, control, &op.display(a, b));
    }

    pub fn stop(self: *AccessorySession, io: std.Io) transport.Error!void {
        if (self.closed) return error.Disconnected;
        var failure: ?transport.Error = null;
        switch (self.kind) {
            .coyote_v2 => {
                for ([_]core.Uuid{ v2.pwm_ab2, v2.pwm_a34, v2.pwm_b34 }) |id| {
                    self.link.write(io, id, &.{ 0, 0, 0 }, .auto) catch |err| {
                        failure = failure orelse err;
                        continue;
                    };
                    if (id.eql(v2.pwm_ab2)) self.pwm = .{};
                }
            },
            .opossum => {
                const zero = op.vibrate(@splat(0), @splat(0)) catch unreachable;
                if (self.link.write(io, control, &zero, .auto)) |_| {
                    self.vibration = .{ .a = @splat(0), .b = @splat(0) };
                } else |err| failure = err;
                self.setIntensity(io, .min, .min) catch |err| return failure orelse err;
            },
            .civet => try self.reportPressure(io, false, 0),
            .paw_prints => try self.link.write(io, control, &(paw.Trigger.encode(.none, 0) catch unreachable), .auto),
            else => return error.Unsupported,
        }
        if (failure) |err| return err;
    }

    pub fn shutdown(self: *AccessorySession, io: std.Io) transport.Error!void {
        if (self.closed) return;
        const result = self.stop(io);
        self.closed = true;
        self.stream.deinit(io);
        const disconnect = self.link.disconnect(io);
        try result;
        try disconnect;
    }

    pub fn deinit(self: *AccessorySession, io: std.Io) void {
        self.shutdown(io) catch {};
        self.link.deinit(io);
        self.* = undefined;
    }
};
