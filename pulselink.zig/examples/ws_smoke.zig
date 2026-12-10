const std = @import("std");
const ws = @import("websocket");
const pulselink_ws = @import("pulselink_ws");
const protocol = @import("pulselink_protocol");

const App = struct {};

const Handler = struct {
    conn: *ws.Conn,

    pub fn init(_: *ws.Handshake, conn: *ws.Conn, _: *App) !Handler {
        return .{ .conn = conn };
    }

    pub fn afterInit(self: *Handler) !void {
        try self.conn.write("{\"type\":\"hello\",\"clientId\":\"controller-smoke\"}");
        try self.conn.write("{\"type\":\"client_attached\",\"clientId\":\"app-smoke\"}");
    }

    pub fn clientMessage(self: *Handler, data: []u8) !void {
        if (std.mem.indexOf(u8, data, "\"t\":\"req\"") == null) return error.InvalidRequest;
        const req_id = extract(data, "\"reqId\":\"") orelse return;
        const method = extract(data, "\"m\":\"") orelse return;

        if (std.mem.eql(u8, method, "devices.get")) {
            const payload = try std.fmt.allocPrint(
                std.heap.page_allocator,
                "{{\"type\":\"message\",\"clientId\":\"app-smoke\",\"data\":{{\"t\":\"resp\",\"reqId\":\"{s}\",\"result\":{{\"devices\":[{{\"id\":0,\"slotId\":\"slot-a\",\"name\":\"A\",\"type\":\"COYOTE_030\",\"props\":{{}},\"slotState\":{{}}}}]}}}}}}",
                .{req_id},
            );
            defer std.heap.page_allocator.free(payload);
            try self.conn.write(payload);
            return;
        }

        if (std.mem.eql(u8, method, "device.op")) {
            const payload = try std.fmt.allocPrint(
                std.heap.page_allocator,
                "{{\"type\":\"message\",\"clientId\":\"app-smoke\",\"data\":{{\"t\":\"resp\",\"reqId\":\"{s}\",\"result\":{{\"type\":7,\"reason\":\"completed\",\"slotId\":\"slot-a\",\"channel\":0}}}}}}",
                .{req_id},
            );
            defer std.heap.page_allocator.free(payload);
            try self.conn.write(payload);
            return;
        }

        if (std.mem.eql(u8, method, "device.op.clear")) {
            const payload = try std.fmt.allocPrint(
                std.heap.page_allocator,
                "{{\"type\":\"message\",\"clientId\":\"app-smoke\",\"data\":{{\"t\":\"resp\",\"reqId\":\"{s}\",\"result\":{{}}}}}}",
                .{req_id},
            );
            defer std.heap.page_allocator.free(payload);
            try self.conn.write(payload);
            return;
        }
    }
};

fn extract(data: []const u8, needle: []const u8) ?[]const u8 {
    const start = std.mem.indexOf(u8, data, needle) orelse return null;
    const value_start = start + needle.len;
    const value_end = std.mem.indexOfScalarPos(u8, data, value_start, '"') orelse return null;
    return data[value_start..value_end];
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const allocator = init.gpa;

    var server = try ws.Server(Handler).init(io, allocator, .{
        .address = "127.0.0.1",
        .port = 19090,
    });
    var app = App{};
    const thread = try server.listenInNewThread(&app);
    defer {
        server.stop();
        thread.join();
        server.deinit();
    }

    var socket = try pulselink_ws.Socket.connect(io, allocator, .{
        .url = "ws://127.0.0.1:19090/ws",
    });
    defer socket.deinit(io);

    const app_client = try socket.waitForClient(io, .fromSeconds(2));
    defer app_client.deinit(io);
    var devices = try app_client.requestDevices(io, allocator, .fromSeconds(2));
    defer devices.deinit();
    var cached = try app_client.devices(io, allocator);
    defer cached.deinit();
    std.debug.print("target={s} devices={d} cached={d}\n", .{ socket.targetId(), devices.items.len, cached.items.len });

    const operate = protocol.socket.v4.DeviceOperate{
        .slot_id = "slot-a",
        .action = .set_intensity,
        .channel = 0,
        .value = .{ .intensity = 0 },
    };
    var result = try app_client.submitOperate(io, allocator, operate, .fromSeconds(2));
    defer result.deinit();
    std.debug.print("operation reason={s}\n", .{result.value.reason.toString()});
    try socket.shutdown(io);
}
