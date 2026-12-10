const std = @import("std");
const json = @import("json.zig");
const JsonError = json.JsonError;

pub const RelayFrame = union(enum) {
    hello: []const u8,
    client_attached: []const u8,
    client_disconnected: []const u8,
    controller_attached: []const u8,
    controller_disconnected: []const u8,
    heartbeat,
    ping,
    pong: ?i64,
    message: struct {
        client_id: ?[]const u8 = null,
        data: std.json.Value,
    },
    idle_timeout,
    error_frame: struct {
        code: ?[]const u8 = null,
        message: ?[]const u8 = null,
    },
    unknown,

    pub fn fromValue(allocator: std.mem.Allocator, value: std.json.Value) JsonError!RelayFrame {
        const object = try json.expectObject(value);
        const type_value = object.get("type") orelse return error.InvalidJson;
        const type_name = try json.expectString(type_value);

        if (std.mem.eql(u8, type_name, "hello")) return .{ .hello = try dupeField(allocator, object, "clientId") };
        if (std.mem.eql(u8, type_name, "client_attached")) return .{ .client_attached = try dupeField(allocator, object, "clientId") };
        if (std.mem.eql(u8, type_name, "client_disconnected")) return .{ .client_disconnected = try dupeField(allocator, object, "clientId") };
        if (std.mem.eql(u8, type_name, "controller_attached")) return .{ .controller_attached = try dupeField(allocator, object, "clientId") };
        if (std.mem.eql(u8, type_name, "controller_disconnected")) return .{ .controller_disconnected = try dupeField(allocator, object, "clientId") };
        if (std.mem.eql(u8, type_name, "heartbeat")) return .heartbeat;
        if (std.mem.eql(u8, type_name, "ping")) return .ping;
        if (std.mem.eql(u8, type_name, "pong")) {
            return .{ .pong = if (object.get("ts")) |ts| try json.expectInt(ts) else null };
        }
        if (std.mem.eql(u8, type_name, "message")) {
            const data_value = object.get("data") orelse return error.InvalidJson;
            return .{ .message = .{
                .client_id = if (object.get("clientId")) |id| try allocator.dupe(u8, try json.expectString(id)) else null,
                .data = try json.cloneValue(allocator, data_value),
            } };
        }
        if (std.mem.eql(u8, type_name, "idle_timeout")) return .idle_timeout;
        if (std.mem.eql(u8, type_name, "error")) {
            return .{ .error_frame = .{
                .code = if (object.get("code")) |code| try allocator.dupe(u8, try json.expectString(code)) else null,
                .message = if (object.get("message")) |message| try allocator.dupe(u8, try json.expectString(message)) else null,
            } };
        }
        return .unknown;
    }

    pub fn jsonStringify(self: RelayFrame, jw: anytype) !void {
        try jw.beginObject();
        switch (self) {
            .hello => |id| try writeClientFrame(jw, "hello", id),
            .client_attached => |id| try writeClientFrame(jw, "client_attached", id),
            .client_disconnected => |id| try writeClientFrame(jw, "client_disconnected", id),
            .controller_attached => |id| try writeClientFrame(jw, "controller_attached", id),
            .controller_disconnected => |id| try writeClientFrame(jw, "controller_disconnected", id),
            .heartbeat => try writeType(jw, "heartbeat"),
            .ping => try writeType(jw, "ping"),
            .pong => |ts| {
                try writeType(jw, "pong");
                if (ts) |value| {
                    try jw.objectField("ts");
                    try jw.write(value);
                }
            },
            .message => |message| {
                try writeType(jw, "message");
                if (message.client_id) |id| {
                    try jw.objectField("clientId");
                    try jw.write(id);
                }
                try jw.objectField("data");
                try jw.write(message.data);
            },
            .idle_timeout => try writeType(jw, "idle_timeout"),
            .error_frame => |err| {
                try writeType(jw, "error");
                if (err.code) |code| {
                    try jw.objectField("code");
                    try jw.write(code);
                }
                if (err.message) |message| {
                    try jw.objectField("message");
                    try jw.write(message);
                }
            },
            .unknown => try writeType(jw, "unknown"),
        }
        try jw.endObject();
    }
};

fn writeType(jw: anytype, name: []const u8) !void {
    try jw.objectField("type");
    try jw.write(name);
}

fn writeClientFrame(jw: anytype, name: []const u8, id: []const u8) !void {
    try writeType(jw, name);
    try jw.objectField("clientId");
    try jw.write(id);
}

fn dupeField(allocator: std.mem.Allocator, object: std.json.ObjectMap, key: []const u8) JsonError![]const u8 {
    const value = object.get(key) orelse return error.InvalidJson;
    return allocator.dupe(u8, try json.expectString(value));
}

test "parse relay frames" {
    var hello = try json.parseValue(RelayFrame, RelayFrame.fromValue, std.testing.allocator,
        \\{"type":"hello","clientId":"controller-1"}
    );
    defer hello.deinit();
    try std.testing.expectEqualStrings("controller-1", hello.value.hello);

    var unknown = try json.parseValue(RelayFrame, RelayFrame.fromValue, std.testing.allocator,
        \\{"type":"future_frame","x":1}
    );
    defer unknown.deinit();
    try std.testing.expect(unknown.value == .unknown);
}
