const std = @import("std");
const types = @import("types.zig");
const link = @import("link.zig");

pub const Error = types.Error;
pub const DiscoveredDevice = types.DiscoveredDevice;
pub const ScanFilter = types.ScanFilter;
pub const ReconnectTarget = types.ReconnectTarget;
pub const Link = link.Link;

/// A source of local devices and links.
pub const Backend = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        scan: *const fn (*anyopaque, std.Io, std.mem.Allocator, ScanFilter, std.Io.Duration) Error![]DiscoveredDevice,
        connect: *const fn (*anyopaque, std.Io, DiscoveredDevice) Error!Link,
        reconnect: *const fn (*anyopaque, std.Io, ReconnectTarget) Error!Link,
        deinit: *const fn (*anyopaque, std.Io) void,
    };

    pub fn scan(
        self: Backend,
        io: std.Io,
        allocator: std.mem.Allocator,
        filter: ScanFilter,
        timeout: std.Io.Duration,
    ) Error![]DiscoveredDevice {
        return self.vtable.scan(self.ptr, io, allocator, filter, timeout);
    }

    pub fn connect(self: Backend, io: std.Io, device: DiscoveredDevice) Error!Link {
        return self.vtable.connect(self.ptr, io, device);
    }

    pub fn reconnect(self: Backend, io: std.Io, target: ReconnectTarget) Error!Link {
        return self.vtable.reconnect(self.ptr, io, target);
    }

    pub fn deinit(self: Backend, io: std.Io) void {
        self.vtable.deinit(self.ptr, io);
    }
};
