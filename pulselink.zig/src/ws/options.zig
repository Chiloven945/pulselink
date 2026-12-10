const std = @import("std");

pub const Options = struct {
    url: []const u8,
    connect_timeout_ms: u32 = 10_000,
    response_timeout_ms: u32 = 8_000,
    ping_interval_ms: ?u32 = null,
    max_message_size: usize = 8 * 1024 * 1024,
};

pub const SocketState = enum {
    connecting,
    waiting_for_peer,
    ready,
    closing,
    closed,
};

pub const EventId = struct {
    len: u8 = 0,
    bytes: [64]u8 = std.mem.zeroes([64]u8),

    pub fn init(value: []const u8) EventId {
        var out: EventId = .{};
        const length = @min(value.len, out.bytes.len);
        out.len = @intCast(length);
        @memcpy(out.bytes[0..length], value[0..length]);
        return out;
    }

    pub fn slice(self: EventId) []const u8 {
        return self.bytes[0..self.len];
    }
};

pub const SocketEvent = union(enum) {
    state_changed: SocketState,
    target_id: EventId,
    client_attached: EventId,
    client_disconnected: EventId,
    heartbeat,
    pong: ?i64,
    idle_timeout,
    error_name: []const u8,
    closed: struct {
        code: ?u16,
        reason: []const u8,
    },
};

pub const WsEvent = union(enum) {
    devices_snapshot: usize,
    devices_patch: struct {
        added: usize,
        removed: usize,
    },
    slots_patch,
    custom_action: u8,
    error_name: []const u8,
    disconnected,
};

test "options defaults" {
    const options = Options{ .url = "wss://relay.example/ws" };
    try std.testing.expectEqual(@as(u32, 10_000), options.connect_timeout_ms);
}
