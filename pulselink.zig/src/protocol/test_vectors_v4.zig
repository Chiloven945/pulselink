const std = @import("std");
const v4 = @import("socket/v4/mod.zig");

const Value = std.json.Value;

fn field(object: std.json.ObjectMap, key: []const u8) !Value {
    return object.get(key) orelse error.MissingField;
}

fn readVector(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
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

fn relayVariant(frame: v4.RelayFrame) []const u8 {
    return switch (frame) {
        .hello => "hello",
        .client_attached => "client_attached",
        .client_disconnected => "client_disconnected",
        .controller_attached => "controller_attached",
        .controller_disconnected => "controller_disconnected",
        .heartbeat => "heartbeat",
        .ping => "ping",
        .pong => "pong",
        .message => "message",
        .idle_timeout => "idle_timeout",
        .error_frame => "error",
        .unknown => "unknown",
    };
}

fn messageVariant(message: v4.AppMessage) []const u8 {
    return switch (message) {
        .req => "req",
        .resp => "resp",
        .ev => "ev",
    };
}

fn eventVariant(event: v4.AppEvent) []const u8 {
    return switch (event) {
        .devices_snapshot => "devices_snapshot",
        .devices_patch => "devices_patch",
        .slots_patch => "slots_patch",
        .custom_action => "custom_action",
        .unknown => "unknown",
    };
}

fn actionName(action: v4.ActionType) []const u8 {
    return switch (action) {
        .append_pulse_data => "append_pulse_data",
        .add_intensity => "add_intensity",
        .set_temp_intensity => "set_temp_intensity",
        .set_intensity => "set_intensity",
    };
}

fn runCases(comptime path: []const u8) !void {
    var root_arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer root_arena.deinit();
    const document = try readVector(root_arena.allocator(), path);
    const root = try std.json.parseFromSliceLeaky(Value, root_arena.allocator(), document, .{});
    const cases = (try field(root.object, "cases")).array.items;
    for (cases) |case| {
        const object = case.object;
        const kind = (try field(object, "kind")).string;
        const input = try field(object, "input");
        const expect = try field(object, "expect");
        const expect_object = expect.object;
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();

        if (std.mem.eql(u8, kind, "relay_frame")) {
            const frame = try v4.RelayFrame.fromValue(arena.allocator(), input);
            try std.testing.expectEqualStrings((try field(expect_object, "variant")).string, relayVariant(frame));
        } else if (std.mem.eql(u8, kind, "app_message")) {
            const message = try v4.AppMessage.fromValue(arena.allocator(), input);
            try std.testing.expectEqualStrings((try field(expect_object, "variant")).string, messageVariant(message));
            if (expect_object.get("event")) |event_name| {
                try std.testing.expectEqualStrings(event_name.string, eventVariant(message.ev));
            }
        } else if (std.mem.eql(u8, kind, "app_event")) {
            const expected_valid = if (expect_object.get("valid")) |valid| valid.bool else true;
            if (expected_valid) {
                const app_event = try v4.AppEvent.fromValue(arena.allocator(), input);
                try std.testing.expectEqualStrings((try field(expect_object, "variant")).string, eventVariant(app_event));
            } else {
                _ = v4.AppEvent.fromValue(arena.allocator(), input) catch continue;
                return error.ExpectedError;
            }
        } else if (std.mem.eql(u8, kind, "device_operate")) {
            const operation = try v4.DeviceOperate.fromValue(arena.allocator(), input);
            const expected_valid = if (expect_object.get("valid")) |valid| valid.bool else true;
            if (expected_valid) {
                try operation.validate();
            } else {
                operation.validate() catch {
                    if (expect_object.get("action")) |action| {
                        try std.testing.expectEqualStrings(action.string, actionName(operation.action));
                    }
                    continue;
                };
                return error.ExpectedError;
            }
            try std.testing.expectEqualStrings((try field(expect_object, "action")).string, actionName(operation.action));
        } else if (std.mem.eql(u8, kind, "clear_operate")) {
            const clear = try v4.ClearOperate.fromValue(arena.allocator(), input);
            const expected_valid = if (expect_object.get("valid")) |valid| valid.bool else true;
            if (expected_valid) {
                try clear.validate();
            } else {
                clear.validate() catch continue;
                return error.ExpectedError;
            }
        } else if (std.mem.eql(u8, kind, "device_operate_result")) {
            const result = try v4.DeviceOperateResult.fromValue(arena.allocator(), input);
            try std.testing.expectEqualStrings((try field(expect_object, "action")).string, actionName(result.action));
            try std.testing.expectEqualStrings((try field(expect_object, "reason")).string, result.reason.toString());
        } else if (std.mem.eql(u8, kind, "relay_frame_invalid")) {
            _ = v4.RelayFrame.fromValue(arena.allocator(), input) catch continue;
            return error.ExpectedError;
        } else if (std.mem.eql(u8, kind, "app_message_invalid")) {
            _ = v4.AppMessage.fromValue(arena.allocator(), input) catch continue;
            return error.ExpectedError;
        } else if (std.mem.eql(u8, kind, "device_operate_invalid")) {
            _ = v4.DeviceOperate.fromValue(arena.allocator(), input) catch continue;
            return error.ExpectedError;
        } else return error.UnknownCase;
    }
}

test "websocket v4 vectors" {
    try runCases("websocket-v4/frames.json");
    try runCases("websocket-v4/rpc.json");
    try runCases("websocket-v4/device-op.json");
    try runCases("websocket-v4/events.json");
    try runCases("websocket-v4/invalid.json");
}
