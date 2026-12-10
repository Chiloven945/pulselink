const std = @import("std");
const CoreError = @import("error.zig").CoreError;

/// A 48-bit Bluetooth device address.
pub const BleAddress = struct {
    bytes: [6]u8,

    pub fn fromBytes(bytes: [6]u8) BleAddress {
        return .{ .bytes = bytes };
    }

    pub fn parse(text: []const u8) CoreError!BleAddress {
        var out: [6]u8 = undefined;
        if (text.len == 17) {
            var byte_index: usize = 0;
            var i: usize = 0;
            while (i < text.len) {
                if (i != 0) {
                    if (text[i] != ':') return error.InvalidAddress;
                    i += 1;
                }
                if (i + 1 >= text.len) return error.InvalidAddress;
                out[byte_index] = parseByte(text[i], text[i + 1]) orelse return error.InvalidAddress;
                byte_index += 1;
                i += 2;
            }
            if (byte_index != out.len) return error.InvalidAddress;
            return .{ .bytes = out };
        }

        if (text.len == 12) {
            var i: usize = 0;
            while (i < 6) : (i += 1) {
                out[i] = parseByte(text[i * 2], text[i * 2 + 1]) orelse return error.InvalidAddress;
            }
            return .{ .bytes = out };
        }

        return error.InvalidAddress;
    }

    pub fn eql(a: BleAddress, b: BleAddress) bool {
        return std.mem.eql(u8, &a.bytes, &b.bytes);
    }

    pub fn hash(self: BleAddress) u64 {
        return std.hash.Wyhash.hash(0, &self.bytes);
    }

    /// Writes the canonical lower-case `aa:bb:cc:dd:ee:ff` form.
    pub fn formatBuf(self: BleAddress, buf: *[17]u8) []const u8 {
        const hex = "0123456789abcdef";
        var out: usize = 0;
        for (self.bytes, 0..) |byte, index| {
            if (index != 0) {
                buf[out] = ':';
                out += 1;
            }
            buf[out] = hex[byte >> 4];
            buf[out + 1] = hex[byte & 0x0f];
            out += 2;
        }
        return buf[0..out];
    }

    pub fn format(self: BleAddress, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        var buf: [17]u8 = undefined;
        try writer.writeAll(self.formatBuf(&buf));
    }
};

fn parseByte(hi: u8, lo: u8) ?u8 {
    const h = hexDigit(hi) orelse return null;
    const l = hexDigit(lo) orelse return null;
    return (h << 4) | l;
}

fn hexDigit(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

test "parse and format" {
    const address = try BleAddress.parse("AA:BB:CC:DD:EE:FF");
    var buf: [17]u8 = undefined;
    try std.testing.expectEqualStrings("aa:bb:cc:dd:ee:ff", address.formatBuf(&buf));
    try std.testing.expect(address.eql(try BleAddress.parse("aabbccddeeff")));
    try std.testing.expectError(error.InvalidAddress, BleAddress.parse("bad"));
}
