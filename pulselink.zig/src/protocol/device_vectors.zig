const std = @import("std");
const core = @import("pulselink_core");
const v2 = @import("coyote/v2.zig");
const paw = @import("paw_prints.zig");
const civet = @import("civet.zig");
const op = @import("opossum.zig");
const readVector = @import("test_vectors.zig").readVector;
const Value = std.json.Value;
const expectEqual = std.testing.expectEqual;

fn number(obj: Value, key: []const u8) i64 {
    return obj.object.get(key).?.integer;
}

fn byte(obj: Value, key: []const u8) u8 {
    return @intCast(number(obj, key));
}

fn samples(obj: Value, key: []const u8) [4]u8 {
    var result: [4]u8 = undefined;
    for (&result, obj.object.get(key).?.array.items) |*out, value| out.* = @intCast(value.integer);
    return result;
}

fn check(kind: []const u8, input: Value, want: Value) !void {
    const eq = std.mem.eql;
    var buffer: [64]u8 = undefined;
    const bytes = try std.fmt.hexToBytes(&buffer, (input.object.get("hex") orelse want.object.get("hex").?).string);
    if (eq(u8, kind, "v2.intensity")) {
        const v = v2.PwmAb2{
            .a = try .init(@intCast(number(input, "a"))),
            .b = try .init(@intCast(number(input, "b"))),
        };
        try std.testing.expectEqualSlices(u8, bytes, &v.encode());
        try expectEqual(v, try v2.PwmAb2.decode(bytes));
    } else if (eq(u8, kind, "v2.pulse")) {
        const v = v2.PwmPulse{
            .x = @intCast(number(input, "x")),
            .y = @intCast(number(input, "y")),
            .z = @intCast(number(input, "z")),
        };
        try std.testing.expectEqualSlices(u8, bytes, &v.encode());
        try expectEqual(v, try v2.PwmPulse.decode(bytes));
    } else if (eq(u8, kind, "v2.intensity.decode")) {
        _ = try v2.PwmAb2.decode(bytes);
    } else if (eq(u8, kind, "v2.pulse.decode")) {
        _ = try v2.PwmPulse.decode(bytes);
    } else if (eq(u8, kind, "civet.report")) {
        try std.testing.expectEqualSlices(u8, bytes, &civet.report(input.object.get("enabled").?.bool, byte(input, "color")));
    } else if (eq(u8, kind, "civet.pressure")) {
        const msg = try civet.PressureReport.decode(bytes);
        try expectEqual(byte(want, "color"), msg.color);
        try expectEqual(number(want, "centi_kpa"), msg.pressure.asCentiKpa());
    } else if (eq(u8, kind, "opossum.vibrate")) {
        try std.testing.expectEqualSlices(u8, bytes, &try op.vibrate(samples(input, "a"), samples(input, "b")));
    } else if (eq(u8, kind, "opossum.display")) {
        try std.testing.expectEqualSlices(u8, bytes, &op.display(try core.Intensity.init(byte(input, "a")), try core.Intensity.init(byte(input, "b"))));
    } else if (eq(u8, kind, "opossum.intensity")) {
        const msg = (try op.Message.decode(bytes)).intensity;
        try expectEqual(byte(want, "a"), msg.a.value());
        try expectEqual(byte(want, "b"), msg.b.value());
    } else if (eq(u8, kind, "opossum.buttons")) {
        const msg = (try op.Message.decode(bytes)).buttons;
        try expectEqual(byte(want, "sequence"), msg.sequence);
        try expectEqual(number(want, "buttons"), msg.buttons);
    } else if (eq(u8, kind, "paw.none") or eq(u8, kind, "paw.raw")) {
        const mode: paw.Trigger = if (eq(u8, kind, "paw.none")) .none else .raw_sensor;
        try std.testing.expectEqualSlices(u8, bytes, &try mode.encode(byte(input, "color")));
    } else if (eq(u8, kind, "paw.info")) {
        const msg = (try paw.Message.decode(bytes)).info;
        try expectEqual(byte(want, "color"), msg.color);
        try expectEqual(byte(want, "type"), msg.device_type);
        try expectEqual(byte(want, "battery"), msg.battery.value());
    } else if (eq(u8, kind, "paw.activated")) {
        const msg = (try paw.Message.decode(bytes)).activated;
        try expectEqual(byte(want, "color"), msg.color);
        try expectEqual(byte(want, "event"), msg.event_id);
        try expectEqual(byte(want, "parameter"), msg.parameter);
    } else if (eq(u8, kind, "paw.sensor")) {
        const msg = (try paw.Message.decode(bytes)).sensor;
        inline for (.{ "color", "sequence", "button", "acceleration", "x", "y", "z", "voltage" }) |name| {
            try expectEqual(number(want, name), @field(msg, name));
        }
    } else if (eq(u8, kind, "paw.angles")) {
        const angles = (try paw.Message.decode(bytes)).angles;
        for (angles, want.object.get("degrees").?.array.items) |actual, expected| try expectEqual(expected.integer, actual);
    } else return error.UnknownCase;
}

test "device wire vectors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    for ([_][]const u8{ "coyote-v2/pwm.json", "paw-prints/messages.json", "civet/pressure.json", "opossum/packets.json" }) |path| {
        const root = try std.json.parseFromSliceLeaky(Value, allocator, try readVector(allocator, path), .{});
        for (root.object.get("cases").?.array.items) |item| {
            errdefer std.debug.print("case {s}\n", .{item.object.get("id").?.string});
            const want = item.object.get("expect").?;
            const result = check(item.object.get("kind").?.string, item.object.get("input").?, want);
            if (want.object.get("error")) |_| {
                if (result) |_| return error.ExpectedRejection else |err| switch (err) {
                    error.InvalidLength, error.InvalidHeader, error.ValueOutOfRange => {},
                    else => return err,
                }
            } else try result;
        }
    }
}
