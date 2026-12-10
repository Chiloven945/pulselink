const std = @import("std");
const CoreError = @import("error.zig").CoreError;

/// A 128-bit UUID in network byte order.
pub const Uuid = struct {
    bytes: [16]u8,

    pub const nil: Uuid = .{ .bytes = @splat(0) };

    pub fn fromBytes(bytes: [16]u8) Uuid {
        return .{ .bytes = bytes };
    }

    /// Builds the Bluetooth SIG base UUID for a 16-bit assigned number.
    pub fn from16(value: u16) Uuid {
        const hi: u8 = @intCast(value >> 8);
        const lo: u8 = @intCast(value & 0xff);
        return .{ .bytes = .{
            0x00, 0x00, hi,   lo,   0x00, 0x00, 0x10, 0x00,
            0x80, 0x00, 0x00, 0x80, 0x5f, 0x9b, 0x34, 0xfb,
        } };
    }

    pub fn parse(text: []const u8) CoreError!Uuid {
        var out: [16]u8 = undefined;
        if (text.len == 36) {
            var byte_index: usize = 0;
            var i: usize = 0;
            while (i < text.len) {
                if (i == 8 or i == 13 or i == 18 or i == 23) {
                    if (text[i] != '-') return error.InvalidUuid;
                    i += 1;
                    continue;
                }
                if (i + 1 >= text.len) return error.InvalidUuid;
                out[byte_index] = parseByte(text[i], text[i + 1]) orelse return error.InvalidUuid;
                byte_index += 1;
                i += 2;
            }
            if (byte_index != out.len) return error.InvalidUuid;
            return .{ .bytes = out };
        }

        if (text.len == 32) {
            var i: usize = 0;
            while (i < 16) : (i += 1) {
                out[i] = parseByte(text[i * 2], text[i * 2 + 1]) orelse return error.InvalidUuid;
            }
            return .{ .bytes = out };
        }

        return error.InvalidUuid;
    }

    pub fn is16(self: Uuid) bool {
        return self.bytes[0] == 0 and
            self.bytes[1] == 0 and
            self.bytes[4] == 0 and
            self.bytes[5] == 0 and
            self.bytes[6] == 0x10 and
            self.bytes[7] == 0 and
            self.bytes[8] == 0x80 and
            self.bytes[9] == 0 and
            self.bytes[10] == 0 and
            self.bytes[11] == 0x80 and
            self.bytes[12] == 0x5f and
            self.bytes[13] == 0x9b and
            self.bytes[14] == 0x34 and
            self.bytes[15] == 0xfb;
    }

    pub fn as16(self: Uuid) ?u16 {
        if (!self.is16()) return null;
        return (@as(u16, self.bytes[2]) << 8) | self.bytes[3];
    }

    pub fn eql(a: Uuid, b: Uuid) bool {
        return std.mem.eql(u8, &a.bytes, &b.bytes);
    }

    pub fn hash(self: Uuid) u64 {
        return std.hash.Wyhash.hash(0, &self.bytes);
    }

    /// Writes the canonical lower-case form into `buf`.
    pub fn formatBuf(self: Uuid, buf: *[36]u8) []const u8 {
        const hex = "0123456789abcdef";
        var out: usize = 0;
        for (self.bytes, 0..) |byte, index| {
            if (index == 4 or index == 6 or index == 8 or index == 10) {
                buf[out] = '-';
                out += 1;
            }
            buf[out] = hex[byte >> 4];
            buf[out + 1] = hex[byte & 0x0f];
            out += 2;
        }
        return buf[0..out];
    }

    pub fn format(self: Uuid, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        var buf: [36]u8 = undefined;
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

test "from16 produces the Bluetooth base UUID" {
    const uuid = Uuid.from16(0x180c);
    var buf: [36]u8 = undefined;
    try std.testing.expectEqualStrings("0000180c-0000-1000-8000-00805f9b34fb", uuid.formatBuf(&buf));
    try std.testing.expectEqual(@as(?u16, 0x180c), uuid.as16());
}

test "parse accepts canonical and compact forms" {
    const a = try Uuid.parse("0000180c-0000-1000-8000-00805f9b34fb");
    const b = try Uuid.parse("0000180c00001000800000805f9b34fb");
    try std.testing.expect(a.eql(b));
    try std.testing.expectError(error.InvalidUuid, Uuid.parse("not-a-uuid"));
}
