const std = @import("std");
const core = @import("pulselink_core");
const types = @import("types.zig");

pub const Error = types.Error;
pub const WriteMode = types.WriteMode;

/// A stream of characteristic notifications.
///
/// `data` returned by `next` is borrowed and remains valid until the next call
/// to `next` or `deinit`. A `null` result means the link ended.
pub const NotificationStream = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        next: *const fn (*anyopaque, std.Io) Error!?[]const u8,
        deinit: *const fn (*anyopaque, std.Io) void,
    };

    pub fn next(self: *NotificationStream, io: std.Io) Error!?[]const u8 {
        return self.vtable.next(self.ptr, io);
    }

    pub fn deinit(self: *NotificationStream, io: std.Io) void {
        self.vtable.deinit(self.ptr, io);
    }
};

/// A bidirectional local-device link.
pub const Link = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        deviceId: *const fn (*anyopaque) core.BleAddress,
        isConnected: *const fn (*anyopaque) bool,
        mtu: *const fn (*anyopaque) ?u16,
        write: *const fn (*anyopaque, std.Io, core.Uuid, []const u8, WriteMode) Error!void,
        read: *const fn (*anyopaque, std.Io, core.Uuid, []u8) Error!usize,
        subscribe: *const fn (*anyopaque, std.Io, core.Uuid) Error!NotificationStream,
        disconnect: *const fn (*anyopaque, std.Io) Error!void,
        deinit: *const fn (*anyopaque, std.Io) void,
    };

    pub fn deviceId(self: Link) core.BleAddress {
        return self.vtable.deviceId(self.ptr);
    }

    pub fn isConnected(self: Link) bool {
        return self.vtable.isConnected(self.ptr);
    }

    pub fn mtu(self: Link) ?u16 {
        return self.vtable.mtu(self.ptr);
    }

    pub fn write(self: Link, io: std.Io, characteristic: core.Uuid, data: []const u8, mode: WriteMode) Error!void {
        return self.vtable.write(self.ptr, io, characteristic, data, mode);
    }

    pub fn read(self: Link, io: std.Io, characteristic: core.Uuid, buffer: []u8) Error!usize {
        return self.vtable.read(self.ptr, io, characteristic, buffer);
    }

    pub fn subscribe(self: Link, io: std.Io, characteristic: core.Uuid) Error!NotificationStream {
        return self.vtable.subscribe(self.ptr, io, characteristic);
    }

    pub fn disconnect(self: Link, io: std.Io) Error!void {
        return self.vtable.disconnect(self.ptr, io);
    }

    pub fn deinit(self: Link, io: std.Io) void {
        self.vtable.deinit(self.ptr, io);
    }
};
