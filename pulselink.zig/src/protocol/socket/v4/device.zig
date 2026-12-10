const std = @import("std");
const json = @import("json.zig");
const JsonError = json.JsonError;

pub const RemoteDevice = struct {
    id: ?u32 = null,
    slot_id: []const u8,
    name: []const u8,
    device_type: []const u8,
    props: std.json.ObjectMap = .empty,
    slot_state: std.json.ObjectMap = .empty,

    pub fn fromValue(allocator: std.mem.Allocator, value: std.json.Value) JsonError!RemoteDevice {
        const object = try json.expectObject(value);
        const slot_id = object.get("slotId") orelse return error.InvalidJson;
        const name = object.get("name") orelse return error.InvalidJson;
        const device_type = object.get("type") orelse return error.InvalidJson;
        return .{
            .id = if (object.get("id")) |id| try json.expectU32(id) else null,
            .slot_id = try allocator.dupe(u8, try json.expectString(slot_id)),
            .name = try allocator.dupe(u8, try json.expectString(name)),
            .device_type = try allocator.dupe(u8, try json.expectString(device_type)),
            .props = try json.optionalObject(allocator, object, "props"),
            .slot_state = try json.optionalObject(allocator, object, "slotState"),
        };
    }

    pub fn jsonStringify(self: RemoteDevice, jw: anytype) !void {
        try jw.beginObject();
        if (self.id) |id| {
            try jw.objectField("id");
            try jw.write(id);
        }
        try jw.objectField("slotId");
        try jw.write(self.slot_id);
        try jw.objectField("name");
        try jw.write(self.name);
        try jw.objectField("type");
        try jw.write(self.device_type);
        try jw.objectField("props");
        try jw.write(std.json.Value{ .object = self.props });
        try jw.objectField("slotState");
        try jw.write(std.json.Value{ .object = self.slot_state });
        try jw.endObject();
    }
};

pub const DevicePatch = struct {
    added: []RemoteDevice = &.{},
    removed: [][]const u8 = &.{},

    pub fn fromValue(allocator: std.mem.Allocator, value: std.json.Value) JsonError!DevicePatch {
        const object = try json.expectObject(value);
        var added: std.ArrayList(RemoteDevice) = .empty;
        errdefer added.deinit(allocator);
        if (object.get("added")) |list_value| {
            const array = switch (list_value) {
                .array => |array| array,
                else => return error.InvalidJson,
            };
            for (array.items) |item| {
                try added.append(allocator, try RemoteDevice.fromValue(allocator, item));
            }
        }

        var removed: std.ArrayList([]const u8) = .empty;
        errdefer {
            for (removed.items) |text| allocator.free(text);
            removed.deinit(allocator);
        }
        if (object.get("removed")) |list_value| {
            const array = switch (list_value) {
                .array => |array| array,
                else => return error.InvalidJson,
            };
            for (array.items) |item| {
                try removed.append(allocator, try allocator.dupe(u8, try json.expectString(item)));
            }
        }

        return .{
            .added = try added.toOwnedSlice(allocator),
            .removed = try removed.toOwnedSlice(allocator),
        };
    }
};

pub const SlotPatchEntry = struct {
    slot_id: []const u8,
    props: std.json.ObjectMap = .empty,
    slot_state: std.json.ObjectMap = .empty,

    pub fn fromValue(allocator: std.mem.Allocator, value: std.json.Value) JsonError!SlotPatchEntry {
        const object = try json.expectObject(value);
        const slot_id = object.get("slotId") orelse return error.InvalidJson;
        return .{
            .slot_id = try allocator.dupe(u8, try json.expectString(slot_id)),
            .props = try json.optionalObject(allocator, object, "props"),
            .slot_state = try json.optionalObject(allocator, object, "slotState"),
        };
    }

    pub fn jsonStringify(self: SlotPatchEntry, jw: anytype) !void {
        try jw.beginObject();
        try jw.objectField("slotId");
        try jw.write(self.slot_id);
        try jw.objectField("props");
        try jw.write(std.json.Value{ .object = self.props });
        try jw.objectField("slotState");
        try jw.write(std.json.Value{ .object = self.slot_state });
        try jw.endObject();
    }
};

pub const SlotPatch = struct {
    slots: []SlotPatchEntry = &.{},

    pub fn fromValue(allocator: std.mem.Allocator, value: std.json.Value) JsonError!SlotPatch {
        const object = try json.expectObject(value);
        const list_value = object.get("slots") orelse return error.InvalidJson;
        const array = switch (list_value) {
            .array => |array| array,
            else => return error.InvalidJson,
        };
        var slots: std.ArrayList(SlotPatchEntry) = .empty;
        errdefer slots.deinit(allocator);
        for (array.items) |item| {
            try slots.append(allocator, try SlotPatchEntry.fromValue(allocator, item));
        }
        return .{ .slots = try slots.toOwnedSlice(allocator) };
    }
};

test "parse remote device and preserve unknown props" {
    const text =
        \\{"id":0,"slotId":"slot-a","name":"Device A","type":"COYOTE_030","props":{"futureField":{"nested":true}},"slotState":{"hasDevice":true}}
    ;
    var parsed = try json.parseValue(RemoteDevice, RemoteDevice.fromValue, std.testing.allocator, text);
    defer parsed.deinit();
    try std.testing.expectEqualStrings("slot-a", parsed.value.slot_id);
    try std.testing.expect(parsed.value.props.get("futureField") != null);
}
