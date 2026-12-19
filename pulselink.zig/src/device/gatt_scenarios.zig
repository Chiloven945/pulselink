const std = @import("std");
const testing = std.testing;
const io = testing.io;

const core = @import("pulselink_core");
const transport = @import("pulselink_transport");
const v2 = @import("pulselink_protocol").coyote.v2;

const AccessorySession = @import("accessory.zig").AccessorySession;
const Client = @import("client.zig").Client;

const Step = struct {
    op: []const u8,
    args: []const u16 = &.{},
    writes: []const []const u8,
    reply: ?[]const u8 = null,

    fn byte(self: Step, i: usize) u8 {
        return @intCast(self.args[i]);
    }

    fn checkWrites(self: Step, link: *transport.mock.MockLink, offset: *usize) !void {
        try testing.expectEqual(offset.* + self.writes.len, link.writeCount(io));
        for (self.writes) |expected| {
            const record = link.writeAt(io, offset.*).?;
            var buf: [128]u8 = undefined;
            const actual = try std.fmt.bufPrint(&buf, "{X:0>4}:{X}", .{ record.characteristic.as16().?, record.data });
            try testing.expectEqualStrings(expected, actual);
            offset.* += 1;
        }
    }

    fn execute(self: Step, session: *AccessorySession) !void {
        const eq = std.mem.eql;
        const op = self.op;
        const channel: core.Channel = if (std.mem.endsWith(u8, op, "-a")) .a else .b;
        if (eq(u8, op, "shutdown")) return session.shutdown(io);
        if (eq(u8, op, "connected") and session.kind == .paw_prints) return;
        if (eq(u8, op, "intensity-a") or eq(u8, op, "intensity-b")) {
            if (session.kind == .coyote_v2) return session.setPwmIntensity(io, channel, try .init(self.args[0]));
            const intensity = try core.Intensity.init(self.byte(0));
            return session.setIntensity(io, if (channel == .a) intensity else null, if (channel == .b) intensity else null);
        }
        if (eq(u8, op, "pulse-a") or eq(u8, op, "pulse-b")) {
            if (session.kind == .coyote_v2) {
                return session.setPulse(io, channel, .{
                    .x = @intCast(self.args[0]),
                    .y = @intCast(self.args[1]),
                    .z = @intCast(self.args[2]),
                });
            }
            return session.vibrate(io, channel, .{ self.byte(0), self.byte(1), self.byte(2), self.byte(3) });
        }
        if (eq(u8, op, "indicator")) return session.indicator(io, self.byte(0), true);
        if (eq(u8, op, "report")) return session.reportPressure(io, true, self.byte(0));
        if (eq(u8, op, "orientation")) return session.configurePressure(io, false, self.byte(0));
        if (eq(u8, op, "reset")) {
            if (session.kind == .civet) return session.configurePressure(io, true, null);
            return session.resetParameter(io);
        }
        if (eq(u8, op, "sensor")) return session.setTrigger(io, .raw_sensor, self.byte(0));
        if (eq(u8, op, "light")) return session.shoulderLight(io, self.byte(0));
        if (eq(u8, op, "flash")) return session.flashShoulderLight(io, self.byte(0), self.byte(1), self.byte(2));
        if (eq(u8, op, "angles")) return session.detectAngles(io);
        return error.UnknownStep;
    }
};

fn replayV3(backend: *transport.mock.MockBackend, device: transport.DiscoveredDevice, steps: []const Step) !void {
    const limit = try core.Intensity.init(20);
    var session = try Client.init(backend.asBackend()).connectCoyoteV3(io, testing.allocator, device, .{
        .initial_soft_limit = .init(limit, limit),
    });
    defer session.deinit(io);
    const link = backend.last_link.?;
    var offset: usize = 0;
    for (steps) |step| {
        errdefer std.debug.print("V3 {s}\n", .{step.op});
        const eq = std.mem.eql;
        const request = if (eq(u8, step.op, "limit-b"))
            try session.setSoftLimit(io, .b, try .init(step.byte(0)))
        else if (eq(u8, step.op, "intensity-a"))
            try session.setIntensity(io, .a, try .init(step.byte(0)))
        else if (eq(u8, step.op, "increase-a"))
            try session.adjustIntensity(io, .a, try .init(step.byte(0)))
        else if (eq(u8, step.op, "stop"))
            try session.stop(io)
        else if (eq(u8, step.op, "connected"))
            null
        else
            return error.UnknownStep;
        var response: [4]u8 = undefined;
        if (step.reply) |text| {
            const data = try std.fmt.hexToBytes(&response, text);
            try testing.expectEqual(4, data.len);
            for (0..400) |_| {
                if (link.writeCount(io) > offset) break;
                try std.Io.sleep(io, .fromMilliseconds(2), .awake);
            } else return error.Timeout;
            try link.pushNotification(io, .from16(0x150B), data);
        }
        if (request) |id| {
            const result = try session.wait(io, id, .fromSeconds(2));
            if (result == .stop) try testing.expect(result.stop == .acknowledged);
        }
        if (step.reply != null) {
            const a = session.state(io).common.channels.a.intensity.value().?;
            try testing.expectEqual(response[2], a.value());
        }
        try step.checkWrites(link, &offset);
    }
    try session.shutdown(io);
}

test "shared GATT scenarios" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const path = try testing.environ.getAlloc(allocator, "PULSELINK_SCENARIOS");
    const source = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(4 * 1024 * 1024));
    const Scenario = struct { name: []const u8, steps: []const Step };
    const cases = try std.json.parseFromSliceLeaky([]const Scenario, allocator, source, .{});
    try testing.expect(cases.len > 0);
    for (cases) |case| {
        var backend = transport.mock.MockBackend.init(testing.allocator);
        defer backend.deinit();
        const device = transport.DiscoveredDevice{
            .id = try .parse("aa:bb:cc:dd:ee:ff"),
            .name = case.name,
        };
        if (@import("profile.zig").classify(&device) == .coyote_v3) {
            try replayV3(&backend, device, case.steps);
            continue;
        }
        var session = try Client.init(backend.asBackend()).connectAccessory(io, device);
        defer session.deinit(io);
        const link = backend.last_link.?;
        link.mtu_value = 23;
        var offset: usize = 0;
        for (case.steps) |step| {
            errdefer std.debug.print("{s} {s}\n", .{ case.name, step.op });
            try step.execute(&session);
            try step.checkWrites(link, &offset);
        }
        try testing.expect(!session.link.isConnected());
    }
}

test "physical PWM feedback is preserved on a single-channel update" {
    var backend = transport.mock.MockBackend.init(testing.allocator);
    defer backend.deinit();
    var session = try Client.init(backend.asBackend()).connectAccessory(io, .{
        .id = try .parse("aa:bb:cc:dd:ee:ff"),
        .name = "D-LAB ESTIM01",
    });
    defer session.deinit(io);
    const link = backend.last_link.?;
    try link.pushNotification(io, v2.pwm_ab2, &.{ 20, 80, 0 });
    try testing.expectEqual(20, (try session.next(io)).?.coyote_v2.b.raw);
    try session.setPwmIntensity(io, .a, try .init(1));
    try testing.expectEqualSlices(u8, &.{ 20, 8, 0 }, link.writeAt(io, 0).?.data);
    try testing.expectError(error.Unsupported, session.vibrate(io, .a, @splat(0)));
    try session.shutdown(io);
    try testing.expectError(error.Disconnected, session.setPwmIntensity(io, .b, try .init(5)));
}

test "display needs MTU 24 and invalid samples never enter the vibration cache" {
    var backend = transport.mock.MockBackend.init(testing.allocator);
    defer backend.deinit();
    var session = try Client.init(backend.asBackend()).connectAccessory(io, .{
        .id = try .parse("aa:bb:cc:dd:ee:ff"),
        .name = "47L127000",
    });
    defer session.deinit(io);
    const link = backend.last_link.?;
    link.mtu_value = 23;
    try testing.expectError(error.Unsupported, session.syncDisplay(io, .min, .min));
    try testing.expectError(error.ValueOutOfRange, session.vibrate(io, .a, @splat(101)));
    try session.vibrate(io, .b, @splat(10));
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, link.writeAt(io, 0).?.data[8..12]);
    link.mtu_value = 24;
    try session.syncDisplay(io, .min, .min);
    try testing.expectEqual(24, link.writeAt(io, 1).?.data.len);
}
