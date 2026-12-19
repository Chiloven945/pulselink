const std = @import("std");
const core = @import("pulselink_core");
const pattern = @import("pulselink_pattern");
const chicken = @import("coyote/v3/mod.zig");

const Value = std.json.Value;

fn field(object: std.json.ObjectMap, key: []const u8) !Value {
    return object.get(key) orelse error.MissingField;
}

pub fn readVector(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    const prefixes = [_][]const u8{ "../spec/test-vectors/", "spec/test-vectors/", "../../spec/test-vectors/" };
    for (prefixes) |prefix| {
        const full = try std.fmt.allocPrint(allocator, "{s}{s}", .{ prefix, path });
        defer allocator.free(full);
        if (std.Io.Dir.cwd().readFileAlloc(std.testing.io, full, allocator, .limited(4 * 1024 * 1024))) |bytes| {
            return bytes;
        } else |_| {}
    }
    return error.VectorNotFound;
}

fn parseIntensityOp(value: Value) !chicken.IntensityOp {
    const object = switch (value) {
        .object => |object| object,
        else => return error.Invalid,
    };
    const op_text = (try field(object, "op")).string;
    if (std.mem.eql(u8, op_text, "keep")) return .keep;
    if (std.mem.eql(u8, op_text, "increase")) {
        const raw = try field(object, "value");
        return .{ .increase = try core.Intensity.init(@intCast(raw.integer)) };
    }
    if (std.mem.eql(u8, op_text, "decrease")) {
        const raw = try field(object, "value");
        return .{ .decrease = try core.Intensity.init(@intCast(raw.integer)) };
    }
    if (std.mem.eql(u8, op_text, "set")) {
        const raw = try field(object, "value");
        return .{ .set = try core.Intensity.init(@intCast(raw.integer)) };
    }
    return error.Invalid;
}

fn parseWaveform(value: Value) !chicken.ChannelWaveform {
    const object = switch (value) {
        .object => |object| object,
        else => return error.Invalid,
    };
    const kind = (try field(object, "kind")).string;
    if (std.mem.eql(u8, kind, "silent")) return .silent;
    if (std.mem.eql(u8, kind, "active")) {
        const frequencies = (try field(object, "frequencies")).array.items;
        const intensities = (try field(object, "intensities")).array.items;
        if (frequencies.len != 4 or intensities.len != 4) return error.Invalid;
        var samples: [4]pattern.PulseSample = undefined;
        for (0..4) |i| {
            samples[i] = pattern.PulseSample.init(
                try pattern.PulseInterval.init(@intCast(frequencies[i].integer)),
                try pattern.PulseIntensity.init(@intCast(intensities[i].integer)),
            );
        }
        return .{ .active = samples };
    }
    return error.Invalid;
}

fn toHex(buffer: []u8, input: []const u8) []const u8 {
    const table = "0123456789ABCDEF";
    for (input, 0..) |byte, index| {
        buffer[index * 2] = table[byte >> 4];
        buffer[index * 2 + 1] = table[byte & 0x0f];
    }
    return buffer[0 .. input.len * 2];
}

fn runCoyoteCases(comptime path: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const document = try readVector(arena.allocator(), path);
    const root = try std.json.parseFromSliceLeaky(Value, arena.allocator(), document, .{});
    const cases = (try field(root.object, "cases")).array.items;
    for (cases) |case| {
        const object = case.object;
        const id = (try field(object, "id")).string;
        const kind = (try field(object, "kind")).string;
        const input = try field(object, "input");
        const expect = try field(object, "expect");
        const expect_object = expect.object;

        if (std.mem.eql(u8, kind, "b0.encode")) {
            const command = chicken.B0Command{
                .sequence = try chicken.Sequence.init(@intCast((try field(input.object, "sequence")).integer)),
                .intensity = .{
                    .a = try parseIntensityOp(try field(input.object, "intensity_a")),
                    .b = try parseIntensityOp(try field(input.object, "intensity_b")),
                },
                .waveform = .{
                    .a = try parseWaveform(try field(input.object, "waveform_a")),
                    .b = try parseWaveform(try field(input.object, "waveform_b")),
                },
            };
            var buffer: [40]u8 = undefined;
            const encoded = command.encode();
            try std.testing.expectEqualStrings(
                (try field(expect_object, "hex")).string,
                toHex(&buffer, &encoded),
            );
        } else if (std.mem.eql(u8, kind, "b1.decode")) {
            const text = (try field(input.object, "hex")).string;
            var buffer: [64]u8 = undefined;
            const raw = std.fmt.hexToBytes(&buffer, text) catch {
                try std.testing.expect((try field(expect_object, "error")).bool);
                continue;
            };
            const message = chicken.B1Message.decode(raw) catch {
                try std.testing.expect((try field(expect_object, "error")).bool);
                continue;
            };
            try std.testing.expectEqual(@as(u8, @intCast((try field(expect_object, "sequence")).integer)), message.sequence.value());
            try std.testing.expectEqual(@as(u8, @intCast((try field(expect_object, "a")).integer)), message.intensity.a.value());
            try std.testing.expectEqual(@as(u8, @intCast((try field(expect_object, "b")).integer)), message.intensity.b.value());
        } else if (std.mem.eql(u8, kind, "bf.encode")) {
            const command = chicken.BfCommand{
                .soft_limit = .init(
                    try core.Intensity.init(@intCast((try field(input.object, "soft_limit_a")).integer)),
                    try core.Intensity.init(@intCast((try field(input.object, "soft_limit_b")).integer)),
                ),
                .frequency_balance = .init(
                    @intCast((try field(input.object, "frequency_balance_a")).integer),
                    @intCast((try field(input.object, "frequency_balance_b")).integer),
                ),
                .intensity_balance = .init(
                    @intCast((try field(input.object, "intensity_balance_a")).integer),
                    @intCast((try field(input.object, "intensity_balance_b")).integer),
                ),
            };
            var buffer: [40]u8 = undefined;
            const encoded = command.encode();
            try std.testing.expectEqualStrings(
                (try field(expect_object, "hex")).string,
                toHex(&buffer, &encoded),
            );
        } else if (std.mem.eql(u8, kind, "battery.decode")) {
            const text = (try field(input.object, "hex")).string;
            var buffer: [8]u8 = undefined;
            const raw = std.fmt.hexToBytes(&buffer, text) catch &.{};
            const level = chicken.battery.decodeBattery(raw) catch {
                try std.testing.expect((try field(expect_object, "error")).bool);
                continue;
            };
            try std.testing.expectEqual(@as(u8, @intCast((try field(expect_object, "level")).integer)), level.value());
        } else if (std.mem.eql(u8, kind, "frequency.encode")) {
            const interval = try pattern.PulseInterval.init(@intCast((try field(input.object, "interval_ms")).integer));
            try std.testing.expectEqual(@as(u8, @intCast((try field(expect_object, "wire")).integer)), chicken.frequency.encodeInterval(interval));
        } else if (std.mem.eql(u8, kind, "frequency.decode")) {
            const wire: u8 = @intCast((try field(input.object, "wire")).integer);
            const interval = chicken.frequency.decodeWireFrequency(wire) catch {
                try std.testing.expect((try field(expect_object, "error")).bool);
                continue;
            };
            try std.testing.expectEqual(@as(u16, @intCast((try field(expect_object, "interval_ms")).integer)), interval.value());
        } else {
            std.debug.print("unknown coyote vector kind: {s} ({s})\n", .{ kind, id });
            return error.UnknownCase;
        }
    }
}

test "coyote v3 vectors" {
    try runCoyoteCases("coyote-v3/b0.json");
    try runCoyoteCases("coyote-v3/b1.json");
    try runCoyoteCases("coyote-v3/bf.json");
    try runCoyoteCases("coyote-v3/battery.json");
    try runCoyoteCases("coyote-v3/frequency.json");
    try runCoyoteCases("coyote-v3/invalid.json");
}
