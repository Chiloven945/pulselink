const std = @import("std");
const websocket = @import("websocket");

pub const Error = error{
    InvalidUrl,
    ConnectFailed,
    HandshakeFailed,
    Disconnected,
    MessageTooLarge,
    OutOfMemory,
};

pub const Options = struct {
    url: []const u8,
    connect_timeout_ms: u32 = 10_000,
    response_timeout_ms: u32 = 8_000,
    max_message_size: usize = 8 * 1024 * 1024,
};

pub const Client = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    client: websocket.Client,
    write_mutex: std.Io.Mutex = .init,

    pub fn connect(io: std.Io, allocator: std.mem.Allocator, options: Options) Error!Client {
        const uri = std.Uri.parse(options.url) catch return error.InvalidUrl;
        const scheme = uri.scheme;
        if (!std.mem.eql(u8, scheme, "ws") and !std.mem.eql(u8, scheme, "wss")) return error.InvalidUrl;
        const tls = std.mem.eql(u8, scheme, "wss");
        const port: u16 = uri.port orelse if (tls) 443 else 80;

        var component_arena = std.heap.ArenaAllocator.init(allocator);
        defer component_arena.deinit();
        const component_allocator = component_arena.allocator();
        const host = (uri.host orelse return error.InvalidUrl).toRawMaybeAlloc(component_allocator) catch return error.OutOfMemory;
        const path = uri.path.toRawMaybeAlloc(component_allocator) catch return error.OutOfMemory;
        const query = if (uri.query) |component| component.toRawMaybeAlloc(component_allocator) catch return error.OutOfMemory else null;

        var path_buffer: [2048]u8 = undefined;
        var path_writer: std.Io.Writer = .fixed(&path_buffer);
        path_writer.writeAll(if (path.len == 0) "/" else path) catch return error.InvalidUrl;
        if (query) |text| {
            path_writer.writeByte('?') catch return error.InvalidUrl;
            path_writer.writeAll(text) catch return error.InvalidUrl;
        }
        const path_text = path_writer.buffered();

        var host_buffer: [512]u8 = undefined;
        var host_writer: std.Io.Writer = .fixed(&host_buffer);
        host_writer.print("Host: {s}", .{host}) catch return error.InvalidUrl;
        if (uri.port) |explicit| {
            host_writer.print(":{d}", .{explicit}) catch return error.InvalidUrl;
        }
        const host_header = host_writer.buffered();

        var client = websocket.Client.init(io, allocator, .{
            .host = host,
            .port = port,
            .tls = tls,
            .max_size = options.max_message_size,
            .buffer_size = 4096,
            .connect_timeout_ms = options.connect_timeout_ms,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.ConnectFailed,
        };
        errdefer client.deinit();

        client.handshake(path_text, .{
            .timeout_ms = options.response_timeout_ms,
            .headers = host_header,
        }) catch return error.HandshakeFailed;

        return .{
            .allocator = allocator,
            .io = io,
            .client = client,
        };
    }

    pub fn deinit(self: *Client) void {
        self.client.deinit();
    }

    pub fn writeText(self: *Client, io: std.Io, text: []const u8) Error!void {
        const mutable = self.allocator.dupe(u8, text) catch return error.OutOfMemory;
        defer self.allocator.free(mutable);
        self.write_mutex.lockUncancelable(io);
        defer self.write_mutex.unlock(io);
        self.client.write(mutable) catch return error.Disconnected;
    }

    pub fn read(self: *Client, timeout_ms: u32) Error!?websocket.Message {
        self.client.readTimeout(timeout_ms) catch return error.Disconnected;
        return self.client.read() catch return error.Disconnected;
    }

    pub fn done(self: *Client, message: websocket.Message) void {
        self.client.done(message);
    }

    pub fn writePong(self: *Client, io: std.Io, data: []const u8) Error!void {
        const mutable = self.allocator.dupe(u8, data) catch return error.OutOfMemory;
        defer self.allocator.free(mutable);
        self.write_mutex.lockUncancelable(io);
        defer self.write_mutex.unlock(io);
        self.client.writePong(mutable) catch return error.Disconnected;
    }

    pub fn close(self: *Client, io: std.Io) void {
        self.write_mutex.lockUncancelable(io);
        defer self.write_mutex.unlock(io);
        self.client.close(.{ .code = 1000, .reason = "shutdown" }) catch {};
    }
};
