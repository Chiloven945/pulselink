const std = @import("std");
const protocol = @import("root.zig");

test "fuzz B1 and relay frame decoders" {
    try std.testing.fuzz({}, fuzzDecoders, .{});
}

fn fuzzDecoders(_: void, smith: *std.testing.Smith) !void {
    var buffer: [128]u8 = undefined;
    const len = smith.slice(&buffer);
    _ = protocol.coyote.v3.B1Message.decode(buffer[0..len]) catch {};

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    _ = protocol.socket.v4.json.parseValue(
        protocol.socket.v4.RelayFrame,
        protocol.socket.v4.RelayFrame.fromValue,
        arena.allocator(),
        buffer[0..len],
    ) catch {};
}
