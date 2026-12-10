const std = @import("std");
const json = @import("json.zig");
const JsonError = json.JsonError;

pub const ActionType = enum(u8) {
    append_pulse_data = 0,
    add_intensity = 3,
    set_temp_intensity = 4,
    set_intensity = 7,

    pub fn fromInt(value: u8) JsonError!ActionType {
        return switch (value) {
            0 => .append_pulse_data,
            3 => .add_intensity,
            4 => .set_temp_intensity,
            7 => .set_intensity,
            else => error.InvalidActionType,
        };
    }
};

pub const PulseFrameWire = union(enum) {
    hex: []const u8,
    numbers: []const u8,

    pub fn validate(self: PulseFrameWire, expected_bytes: usize) JsonError!void {
        switch (self) {
            .hex => |text| {
                if (text.len != expected_bytes * 2) return error.InvalidPulseFrame;
                for (text) |char| {
                    if (!std.ascii.isHex(char)) return error.InvalidPulseFrame;
                }
            },
            .numbers => |bytes| {
                if (bytes.len != expected_bytes) return error.InvalidPulseFrame;
            },
        }
    }

    pub fn jsonStringify(self: PulseFrameWire, jw: anytype) !void {
        switch (self) {
            .hex => |text| try jw.write(text),
            .numbers => |bytes| {
                try jw.beginArray();
                for (bytes) |byte| try jw.write(byte);
                try jw.endArray();
            },
        }
    }
};

pub const OperateValue = union(enum) {
    intensity: i32,
    pulse_frames: []PulseFrameWire,

    pub fn jsonStringify(self: OperateValue, jw: anytype) !void {
        switch (self) {
            .intensity => |value| try jw.write(value),
            .pulse_frames => |frames| try jw.write(frames),
        }
    }
};

pub const DeviceOperate = struct {
    slot_id: []const u8,
    action: ActionType,
    channel: u8,
    priority: ?u8 = null,
    duration_ms: ?u64 = null,
    value: OperateValue,
    immediate: ?bool = null,
    version: ?u8 = null,
    seq: ?u32 = null,

    pub fn fromValue(allocator: std.mem.Allocator, source: std.json.Value) JsonError!DeviceOperate {
        const object = try json.expectObject(source);
        const slot_value = object.get("s") orelse return error.InvalidJson;
        const action_value = object.get("t") orelse return error.InvalidJson;
        const channel_value = object.get("c") orelse return error.InvalidJson;
        const value_value = object.get("v") orelse return error.InvalidJson;

        const action = try ActionType.fromInt(try json.expectU8(action_value));
        const value: OperateValue = switch (value_value) {
            .integer => |number| OperateValue{ .intensity = std.math.cast(i32, number) orelse return error.ValueOutOfRange },
            .array => |array| blk: {
                var frames: std.ArrayList(PulseFrameWire) = .empty;
                errdefer frames.deinit(allocator);
                for (array.items) |item| {
                    const frame: PulseFrameWire = switch (item) {
                        .string => |text| .{ .hex = try allocator.dupe(u8, text) },
                        .array => |numbers| blk2: {
                            var bytes: std.ArrayList(u8) = .empty;
                            errdefer bytes.deinit(allocator);
                            for (numbers.items) |number| {
                                try bytes.append(allocator, try json.expectU8(number));
                            }
                            break :blk2 .{ .numbers = try bytes.toOwnedSlice(allocator) };
                        },
                        else => return error.InvalidPulseFrame,
                    };
                    try frames.append(allocator, frame);
                }
                break :blk .{ .pulse_frames = try frames.toOwnedSlice(allocator) };
            },
            else => return error.InvalidJson,
        };

        return .{
            .slot_id = try allocator.dupe(u8, try json.expectString(slot_value)),
            .action = action,
            .channel = try json.expectU8(channel_value),
            .priority = if (object.get("p")) |p| try json.expectU8(p) else null,
            .duration_ms = if (object.get("d")) |d| std.math.cast(u64, try json.expectInt(d)) orelse return error.ValueOutOfRange else null,
            .value = value,
            .immediate = if (object.get("im")) |im| try json.expectBool(im) else null,
            .version = if (object.get("ver")) |ver| try json.expectU8(ver) else null,
            .seq = if (object.get("seq")) |seq| try json.expectU32(seq) else null,
        };
    }

    pub fn validate(self: DeviceOperate) JsonError!void {
        if (self.slot_id.len == 0) return error.InvalidParameters;
        if (self.channel > 1) return error.ValueOutOfRange;
        if (self.priority) |priority| {
            if (priority > 2) return error.ValueOutOfRange;
        }

        switch (self.action) {
            .append_pulse_data => try self.validatePulseFrames(),
            .add_intensity => switch (self.value) {
                .intensity => |value| if (value < -200 or value > 200) return error.ValueOutOfRange,
                .pulse_frames => return error.InvalidParameters,
            },
            .set_temp_intensity => switch (self.value) {
                .intensity => |value| if (value < 0 or value > 200) return error.ValueOutOfRange,
                .pulse_frames => return error.InvalidParameters,
            },
            .set_intensity => switch (self.value) {
                .intensity => |value| if (value != 0) return error.InvalidParameters,
                .pulse_frames => return error.InvalidParameters,
            },
        }
    }

    fn validatePulseFrames(self: DeviceOperate) JsonError!void {
        const version = self.version orelse 3;
        const expected_bytes: usize = switch (version) {
            2 => 3,
            3 => 8,
            else => return error.UnsupportedVersion,
        };
        switch (self.value) {
            .pulse_frames => |frames| {
                if (frames.len == 0) return error.InvalidPulseFrame;
                for (frames) |frame| try frame.validate(expected_bytes);
            },
            .intensity => return error.InvalidParameters,
        }
    }

    pub fn jsonStringify(self: DeviceOperate, jw: anytype) !void {
        try jw.beginObject();
        try jw.objectField("s");
        try jw.write(self.slot_id);
        try jw.objectField("t");
        try jw.write(@backingInt(self.action));
        try jw.objectField("c");
        try jw.write(self.channel);
        if (self.priority) |priority| {
            try jw.objectField("p");
            try jw.write(priority);
        }
        if (self.duration_ms) |duration| {
            try jw.objectField("d");
            try jw.write(duration);
        }
        try jw.objectField("v");
        try jw.write(self.value);
        if (self.immediate) |immediate| {
            try jw.objectField("im");
            try jw.write(immediate);
        }
        if (self.version) |version| {
            try jw.objectField("ver");
            try jw.write(version);
        }
        if (self.seq) |seq| {
            try jw.objectField("seq");
            try jw.write(seq);
        }
        try jw.endObject();
    }
};

pub const ClearOperate = struct {
    slot_id: ?[]const u8 = null,
    channel: ?u8 = null,

    pub fn fromValue(allocator: std.mem.Allocator, source: std.json.Value) JsonError!ClearOperate {
        const object = try json.expectObject(source);
        return .{
            .slot_id = if (object.get("s")) |slot| try allocator.dupe(u8, try json.expectString(slot)) else null,
            .channel = if (object.get("c")) |channel| try json.expectU8(channel) else null,
        };
    }

    pub fn validate(self: ClearOperate) JsonError!void {
        if (self.channel) |channel| {
            if (self.slot_id == null) return error.InvalidParameters;
            if (channel > 1) return error.ValueOutOfRange;
        }
    }
};

pub const OperationEndReason = enum {
    completed,
    cleared,
    replaced,
    cancelled,

    pub fn fromString(value: []const u8) JsonError!OperationEndReason {
        if (std.mem.eql(u8, value, "completed")) return .completed;
        if (std.mem.eql(u8, value, "cleared")) return .cleared;
        if (std.mem.eql(u8, value, "replaced")) return .replaced;
        if (std.mem.eql(u8, value, "cancelled")) return .cancelled;
        return error.InvalidJson;
    }

    pub fn toString(self: OperationEndReason) []const u8 {
        return switch (self) {
            .completed => "completed",
            .cleared => "cleared",
            .replaced => "replaced",
            .cancelled => "cancelled",
        };
    }
};

pub const DeviceOperateResult = struct {
    action: ActionType,
    reason: OperationEndReason,
    slot_id: ?[]const u8 = null,
    channel: ?u8 = null,

    pub fn fromValue(allocator: std.mem.Allocator, source: std.json.Value) JsonError!DeviceOperateResult {
        const object = try json.expectObject(source);
        const action_value = object.get("type") orelse return error.InvalidJson;
        const reason_value = object.get("reason") orelse return error.InvalidJson;
        return .{
            .action = try ActionType.fromInt(try json.expectU8(action_value)),
            .reason = try OperationEndReason.fromString(try json.expectString(reason_value)),
            .slot_id = if (object.get("slotId")) |slot| try allocator.dupe(u8, try json.expectString(slot)) else null,
            .channel = if (object.get("channel")) |channel| try json.expectU8(channel) else null,
        };
    }
};

test "validate all operation types" {
    var append = try json.parseValue(DeviceOperate, DeviceOperate.fromValue, std.testing.allocator,
        \\{"s":"slot-a","t":0,"c":0,"v":["0A0A0A0A00000000"]}
    );
    defer append.deinit();
    try append.value.validate();

    var add = try json.parseValue(DeviceOperate, DeviceOperate.fromValue, std.testing.allocator,
        \\{"s":"slot-a","t":3,"c":0,"v":-7}
    );
    defer add.deinit();
    try add.value.validate();

    var reset = try json.parseValue(DeviceOperate, DeviceOperate.fromValue, std.testing.allocator,
        \\{"s":"slot-a","t":7,"c":1,"v":0}
    );
    defer reset.deinit();
    try reset.value.validate();
}

test "reject nonzero absolute intensity" {
    var operation = try json.parseValue(DeviceOperate, DeviceOperate.fromValue, std.testing.allocator,
        \\{"s":"slot-a","t":7,"c":0,"v":5}
    );
    defer operation.deinit();
    try std.testing.expectError(error.InvalidParameters, operation.value.validate());
}

test "numeric pulse frames serialize as arrays" {
    var frames = [_]PulseFrameWire{.{ .numbers = &.{ 1, 2, 3 } }};
    const operation = DeviceOperate{
        .slot_id = "slot-a",
        .action = .append_pulse_data,
        .channel = 0,
        .value = .{ .pulse_frames = &frames },
        .version = 2,
    };
    const text = try std.json.Stringify.valueAlloc(std.testing.allocator, operation, .{});
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "\"v\":[[1,2,3]]") != null);
}
