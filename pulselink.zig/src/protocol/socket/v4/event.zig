const std = @import("std");
const json = @import("json.zig");
const device = @import("device.zig");
const JsonError = json.JsonError;

pub const AppEvent = union(enum) {
    devices_snapshot: struct {
        devices: []device.RemoteDevice,
    },
    devices_patch: device.DevicePatch,
    slots_patch: device.SlotPatch,
    custom_action: u8,
    unknown,

    pub fn fromValue(allocator: std.mem.Allocator, value: std.json.Value) JsonError!AppEvent {
        const object = try json.expectObject(value);
        const event_value = object.get("ev") orelse return error.InvalidJson;
        const event_name = try json.expectString(event_value);

        if (std.mem.eql(u8, event_name, "devices.snapshot")) {
            const list_value = object.get("devices") orelse return error.InvalidJson;
            const array = switch (list_value) {
                .array => |array| array,
                else => return error.InvalidJson,
            };
            var devices: std.ArrayList(device.RemoteDevice) = .empty;
            errdefer devices.deinit(allocator);
            for (array.items) |item| {
                try devices.append(allocator, try device.RemoteDevice.fromValue(allocator, item));
            }
            return .{ .devices_snapshot = .{ .devices = try devices.toOwnedSlice(allocator) } };
        }

        if (std.mem.eql(u8, event_name, "devices.patch")) {
            return .{ .devices_patch = try device.DevicePatch.fromValue(allocator, value) };
        }

        if (std.mem.eql(u8, event_name, "slots.patch")) {
            return .{ .slots_patch = try device.SlotPatch.fromValue(allocator, value) };
        }

        if (std.mem.eql(u8, event_name, "custom.action")) {
            const action_value = object.get("action") orelse return error.InvalidJson;
            const action = try json.expectU8(action_value);
            if (action > 9) return error.ValueOutOfRange;
            return .{ .custom_action = action };
        }

        return .unknown;
    }

    pub fn jsonStringify(self: AppEvent, jw: anytype) !void {
        try jw.beginObject();
        try self.writeFields(jw);
        try jw.endObject();
    }

    pub fn writeFields(self: AppEvent, jw: anytype) !void {
        switch (self) {
            .devices_snapshot => |snapshot| {
                try jw.objectField("ev");
                try jw.write("devices.snapshot");
                try jw.objectField("devices");
                try jw.write(snapshot.devices);
            },
            .devices_patch => |patch| {
                try jw.objectField("ev");
                try jw.write("devices.patch");
                try jw.objectField("added");
                try jw.write(patch.added);
                try jw.objectField("removed");
                try jw.write(patch.removed);
            },
            .slots_patch => |patch| {
                try jw.objectField("ev");
                try jw.write("slots.patch");
                try jw.objectField("slots");
                try jw.write(patch.slots);
            },
            .custom_action => |action| {
                try jw.objectField("ev");
                try jw.write("custom.action");
                try jw.objectField("action");
                try jw.write(action);
            },
            .unknown => {
                try jw.objectField("ev");
                try jw.write("unknown");
            },
        }
    }
};

test "unknown events are forward compatible" {
    var parsed = try json.parseValue(AppEvent, AppEvent.fromValue, std.testing.allocator,
        \\{"ev":"future.event","data":1}
    );
    defer parsed.deinit();
    try std.testing.expect(parsed.value == .unknown);
}
