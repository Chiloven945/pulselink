const std = @import("std");

const event = @import("event.zig");
const json = @import("json.zig");
const JsonError = json.JsonError;

pub const RpcRequest = struct {
    req_id: []const u8,
    method: []const u8,
    data: ?std.json.Value = null,

    pub fn fromValue(allocator: std.mem.Allocator, value: std.json.Value) JsonError!RpcRequest {
        const object = try json.expectObject(value);
        const req_id = object.get("reqId") orelse return error.InvalidJson;
        const method = object.get("m") orelse return error.InvalidJson;
        return .{
            .req_id = try allocator.dupe(u8, try json.expectString(req_id)),
            .method = try allocator.dupe(u8, try json.expectString(method)),
            .data = if (object.get("data")) |data| try json.cloneValue(allocator, data) else null,
        };
    }

    pub fn jsonStringify(self: RpcRequest, jw: anytype) !void {
        try jw.beginObject();
        try jw.objectField("reqId");
        try jw.write(self.req_id);
        try jw.objectField("m");
        try jw.write(self.method);
        if (self.data) |data| {
            try jw.objectField("data");
            try jw.write(data);
        }
        try jw.endObject();
    }
};

pub const RpcResponse = struct {
    req_id: []const u8,
    result: ?std.json.Value = null,
    error_message: ?[]const u8 = null,

    pub fn fromValue(allocator: std.mem.Allocator, value: std.json.Value) JsonError!RpcResponse {
        const object = try json.expectObject(value);
        const req_id = object.get("reqId") orelse return error.InvalidJson;
        return .{
            .req_id = try allocator.dupe(u8, try json.expectString(req_id)),
            .result = if (object.get("result")) |result| try json.cloneValue(allocator, result) else null,
            .error_message = if (object.get("error")) |text| try allocator.dupe(u8, try json.expectString(text)) else null,
        };
    }

    pub fn jsonStringify(self: RpcResponse, jw: anytype) !void {
        try jw.beginObject();
        try jw.objectField("reqId");
        try jw.write(self.req_id);
        if (self.result) |result| {
            try jw.objectField("result");
            try jw.write(result);
        }
        if (self.error_message) |text| {
            try jw.objectField("error");
            try jw.write(text);
        }
        try jw.endObject();
    }
};

pub const AppMessage = union(enum) {
    req: RpcRequest,
    resp: RpcResponse,
    ev: event.AppEvent,

    pub fn fromValue(allocator: std.mem.Allocator, value: std.json.Value) JsonError!AppMessage {
        const object = try json.expectObject(value);
        const tag_value = object.get("t") orelse return error.InvalidJson;
        const tag = try json.expectString(tag_value);
        if (std.mem.eql(u8, tag, "req")) return .{ .req = try RpcRequest.fromValue(allocator, value) };
        if (std.mem.eql(u8, tag, "resp")) return .{ .resp = try RpcResponse.fromValue(allocator, value) };
        if (std.mem.eql(u8, tag, "ev")) return .{ .ev = try event.AppEvent.fromValue(allocator, value) };
        return error.InvalidJson;
    }

    pub fn jsonStringify(self: AppMessage, jw: anytype) !void {
        switch (self) {
            .req => |request| {
                try jw.beginObject();
                try jw.objectField("t");
                try jw.write("req");
                try jw.objectField("reqId");
                try jw.write(request.req_id);
                try jw.objectField("m");
                try jw.write(request.method);
                if (request.data) |data| {
                    try jw.objectField("data");
                    try jw.write(data);
                }
                try jw.endObject();
            },
            .resp => |response| {
                try jw.beginObject();
                try jw.objectField("t");
                try jw.write("resp");
                try jw.objectField("reqId");
                try jw.write(response.req_id);
                if (response.result) |result| {
                    try jw.objectField("result");
                    try jw.write(result);
                }
                if (response.error_message) |text| {
                    try jw.objectField("error");
                    try jw.write(text);
                }
                try jw.endObject();
            },
            .ev => |app_event| {
                try jw.beginObject();
                try jw.objectField("t");
                try jw.write("ev");
                try app_event.writeFields(jw);
                try jw.endObject();
            },
        }
    }
};

test "parse request and response" {
    var request = try json.parseValue(AppMessage, AppMessage.fromValue, std.testing.allocator,
        \\{"t":"req","reqId":"req-1","m":"devices.get"}
    );
    defer request.deinit();
    try std.testing.expectEqualStrings("devices.get", request.value.req.method);

    var response = try json.parseValue(AppMessage, AppMessage.fromValue, std.testing.allocator,
        \\{"t":"resp","reqId":"req-2","error":"slot_not_found"}
    );
    defer response.deinit();
    try std.testing.expectEqualStrings("slot_not_found", response.value.resp.error_message.?);
}
