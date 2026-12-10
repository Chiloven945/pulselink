const std = @import("std");
const core = @import("pulselink_core");
const transport = @import("pulselink_transport");

pub const Options = struct {
    adapter_index: u16 = 0,
};

pub const Backend = struct {
    pub fn init(io: std.Io, allocator: std.mem.Allocator, options: Options) transport.Error!*Backend {
        _ = io;
        _ = allocator;
        _ = options;
        return error.Unsupported;
    }

    pub fn deinit(self: *Backend, io: std.Io) void {
        _ = self;
        _ = io;
    }

    pub fn central(self: *Backend) transport.Backend {
        _ = self;
        return .{ .ptr = undefined, .vtable = &vtable };
    }

    const vtable: transport.Backend.VTable = .{
        .scan = scan,
        .connect = connect,
        .reconnect = reconnect,
        .deinit = deinitBackend,
    };

    fn scan(
        _: *anyopaque,
        _: std.Io,
        _: std.mem.Allocator,
        _: transport.ScanFilter,
        _: std.Io.Duration,
    ) transport.Error![]transport.DiscoveredDevice {
        _ = core;
        return error.Unsupported;
    }

    fn connect(_: *anyopaque, _: std.Io, _: transport.DiscoveredDevice) transport.Error!transport.Link {
        return error.Unsupported;
    }

    fn reconnect(_: *anyopaque, _: std.Io, _: transport.ReconnectTarget) transport.Error!transport.Link {
        return error.Unsupported;
    }

    fn deinitBackend(_: *anyopaque, _: std.Io) void {}
};
