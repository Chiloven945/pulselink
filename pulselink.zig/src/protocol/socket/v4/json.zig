const std = @import("std");
const ProtocolError = @import("../../error.zig").ProtocolError;

pub const JsonError = ProtocolError || std.mem.Allocator.Error;

pub fn Parsed(comptime T: type) type {
    return struct {
        arena: *std.heap.ArenaAllocator,
        value: T,

        const Self = @This();

        pub fn deinit(self: *Self) void {
            const child = self.arena.child_allocator;
            self.arena.deinit();
            child.destroy(self.arena);
            self.* = undefined;
        }
    };
}

pub fn parseValue(
    comptime T: type,
    comptime from_value: fn (std.mem.Allocator, std.json.Value) JsonError!T,
    allocator: std.mem.Allocator,
    text: []const u8,
) JsonError!Parsed(T) {
    const arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = .init(allocator);
    errdefer {
        arena.deinit();
        allocator.destroy(arena);
    }

    const value = std.json.parseFromSliceLeaky(
        std.json.Value,
        arena.allocator(),
        text,
        .{},
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidJson,
    };

    const parsed = try from_value(arena.allocator(), value);
    return .{ .arena = arena, .value = parsed };
}

pub fn cloneValue(allocator: std.mem.Allocator, value: std.json.Value) std.mem.Allocator.Error!std.json.Value {
    return switch (value) {
        .null, .bool, .integer, .float => value,
        .number_string => |text| .{ .number_string = try allocator.dupe(u8, text) },
        .string => |text| .{ .string = try allocator.dupe(u8, text) },
        .array => |array| blk: {
            var out = std.json.Array.init(allocator);
            errdefer out.deinit();
            for (array.items) |item| {
                try out.append(try cloneValue(allocator, item));
            }
            break :blk .{ .array = out };
        },
        .object => |object| blk: {
            var out: std.json.ObjectMap = .empty;
            errdefer deinitObject(allocator, &out);
            var it = object.iterator();
            while (it.next()) |entry| {
                try out.put(
                    allocator,
                    try allocator.dupe(u8, entry.key_ptr.*),
                    try cloneValue(allocator, entry.value_ptr.*),
                );
            }
            break :blk .{ .object = out };
        },
    };
}

pub fn deinitObject(allocator: std.mem.Allocator, object: *std.json.ObjectMap) void {
    var it = object.iterator();
    while (it.next()) |entry| {
        allocator.free(entry.key_ptr.*);
    }
    object.deinit(allocator);
}

pub fn expectString(value: std.json.Value) JsonError![]const u8 {
    return switch (value) {
        .string => |text| text,
        else => error.InvalidJson,
    };
}

pub fn expectObject(value: std.json.Value) JsonError!std.json.ObjectMap {
    return switch (value) {
        .object => |object| object,
        else => error.InvalidJson,
    };
}

pub fn expectInt(value: std.json.Value) JsonError!i64 {
    return switch (value) {
        .integer => |number| number,
        else => error.InvalidJson,
    };
}

pub fn expectU8(value: std.json.Value) JsonError!u8 {
    const number = try expectInt(value);
    if (number < 0 or number > 255) return error.ValueOutOfRange;
    return @intCast(number);
}

pub fn expectU16(value: std.json.Value) JsonError!u16 {
    const number = try expectInt(value);
    if (number < 0 or number > 65535) return error.ValueOutOfRange;
    return @intCast(number);
}

pub fn expectU32(value: std.json.Value) JsonError!u32 {
    const number = try expectInt(value);
    if (number < 0 or number > std.math.maxInt(u32)) return error.ValueOutOfRange;
    return @intCast(number);
}

pub fn expectBool(value: std.json.Value) JsonError!bool {
    return switch (value) {
        .bool => |flag| flag,
        else => error.InvalidJson,
    };
}

pub fn optionalString(object: std.json.ObjectMap, key: []const u8, allocator: std.mem.Allocator) JsonError!?[]const u8 {
    if (object.get(key)) |value| {
        return try allocator.dupe(u8, try expectString(value));
    }
    return null;
}

pub fn optionalObject(allocator: std.mem.Allocator, object: std.json.ObjectMap, key: []const u8) JsonError!std.json.ObjectMap {
    if (object.get(key)) |value| {
        const cloned = try cloneValue(allocator, value);
        return switch (cloned) {
            .object => |out| out,
            else => error.InvalidJson,
        };
    }
    return .empty;
}

test "clone preserves nested values" {
    const text =
        \\{"name":"a","nested":{"n":1},"list":[1,true,"x"]}
    ;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const value = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), text, .{});
    const cloned = try cloneValue(arena.allocator(), value);
    try std.testing.expectEqualStrings("a", cloned.object.get("name").?.string);
}
