const std = @import("std");
const ble = @import("pulselink_ble");
const core = @import("pulselink_core");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const allocator = init.gpa;

    var backend = try ble.Backend.init(io, allocator, .{});
    defer backend.deinit(io);

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    std.debug.print("scanning for 3 seconds...\n", .{});
    const devices = try backend.central().scan(io, arena.allocator(), .{}, .fromSeconds(3));
    for (devices) |device| {
        var address_buffer: [17]u8 = undefined;
        std.debug.print("{s} rssi={?d} name={?s}\n", .{
            device.id.formatBuf(&address_buffer),
            device.rssi,
            device.name,
        });
    }
    _ = core;
}
