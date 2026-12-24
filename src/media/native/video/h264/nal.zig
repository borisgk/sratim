const std = @import("std");

/// MSB-first bitstream reader over H.264 RBSP bytes, with Exp-Golomb support.
pub const BitReader = struct {
    data: []const u8,
    bit_pos: usize = 0,

    pub fn init(data: []const u8) BitReader {
        return .{ .data = data, .bit_pos = 0 };
    }

    pub fn bitsRemaining(self: *const BitReader) usize {
        const total = self.data.len * 8;
        if (self.bit_pos >= total) return 0;
        return total - self.bit_pos;
    }

    pub fn readBit(self: *BitReader) !u1 {
        if (self.bit_pos >= self.data.len * 8) return error.EndOfBitstream;
        const byte = self.data[self.bit_pos >> 3];
        const shift: u3 = @intCast(7 - (self.bit_pos & 7));
        self.bit_pos += 1;
        return @intCast((byte >> shift) & 1);
    }

    pub fn readBits(self: *BitReader, n: u6) !u32 {
        if (n == 0) return 0;
        if (n > 32) return error.InvalidBitCount;
        if (self.bit_pos + n > self.data.len * 8) return error.EndOfBitstream;

        var val: u32 = 0;
        var rem: usize = n;
        while (rem > 0) {
            const byte_idx = self.bit_pos >> 3;
            const bit_in_byte = self.bit_pos & 7;
            const avail = 8 - bit_in_byte;
            const take = @min(rem, avail);
            const shift: u3 = @intCast(avail - take);
            const mask: u8 = if (take == 8) 0xFF else (@as(u8, 1) << @intCast(take)) - 1;
            const chunk: u32 = (self.data[byte_idx] >> shift) & mask;
            val = (val << @intCast(take)) | chunk;
            self.bit_pos += take;
            rem -= take;
        }
        return val;
    }

    pub fn peekBits(self: *const BitReader, n: u6) u32 {
        var copy = self.*;
        return copy.readBits(n) catch 0;
    }

    pub fn skipBits(self: *BitReader, n: usize) !void {
        if (self.bit_pos + n > self.data.len * 8) return error.EndOfBitstream;
        self.bit_pos += n;
    }

    /// Unsigned Exp-Golomb ue(v) per ITU-T H.264 §9.1.
    pub fn readUe(self: *BitReader) !u32 {
        var leading_zeros: u6 = 0;
        while (true) {
            const b = try self.readBit();
            if (b == 1) break;
            leading_zeros += 1;
            if (leading_zeros >= 32) return error.InvalidExpGolomb;
        }
        if (leading_zeros == 0) return 0;
        const suffix = try self.readBits(leading_zeros);
        return ((@as(u32, 1) << @intCast(leading_zeros)) - 1) + suffix;
    }

    /// Signed Exp-Golomb se(v) per ITU-T H.264 §9.1.1.
    pub fn readSe(self: *BitReader) !i32 {
        const code_num = try self.readUe();
        if (code_num == 0) return 0;
        const mag: i32 = @intCast((code_num + 1) >> 1);
        return if ((code_num & 1) == 1) mag else -mag;
    }

    pub fn byteAlign(self: *BitReader) void {
        const rem = self.bit_pos & 7;
        if (rem != 0) self.bit_pos += 8 - rem;
    }

    pub fn byteOffset(self: *const BitReader) usize {
        return self.bit_pos >> 3;
    }

    /// Returns true if there is more RBSP payload before the trailing stop bit (ITU-T H.264 §7.2).
    pub fn moreRbspData(self: *const BitReader) bool {
        if (self.bit_pos >= self.data.len * 8) return false;
        // Find the last non-zero byte in data
        var last_byte = self.data.len;
        while (last_byte > 0 and self.data[last_byte - 1] == 0) : (last_byte -= 1) {}
        if (last_byte == 0) return false;
        const b = self.data[last_byte - 1];
        // Trailing stop bit is the lowest set bit in `b`
        const tz: usize = @ctz(b);
        const stop_bit_pos = (last_byte - 1) * 8 + (7 - tz);
        return self.bit_pos < stop_bit_pos;
    }
};

/// Removes H.264/HEVC emulation prevention bytes (`0x00 0x00 0x03` -> `0x00 0x00`).
pub fn rbspFromEbsp(allocator: std.mem.Allocator, ebsp: []const u8) ![]u8 {
    var out = try allocator.alloc(u8, ebsp.len);
    errdefer allocator.free(out);

    var out_len: usize = 0;
    var zeros: usize = 0;
    for (ebsp) |b| {
        if (zeros >= 2 and b == 0x03) {
            zeros = 0;
            continue;
        }
        out[out_len] = b;
        out_len += 1;
        if (b == 0x00) {
            zeros += 1;
        } else {
            zeros = 0;
        }
    }
    if (out_len == out.len) return out;
    return allocator.realloc(out, out_len);
}

pub const NalUnit = struct {
    nal_ref_idc: u2,
    nal_unit_type: u5,
    ebsp: []const u8, // Payload after the 1-byte NAL header
};

/// Splits an AVCC length-prefixed packet into NAL units.
pub fn splitAvccNals(allocator: std.mem.Allocator, packet: []const u8, nal_length_size: u8) ![]NalUnit {
    if (nal_length_size != 1 and nal_length_size != 2 and nal_length_size != 4) {
        return error.InvalidNalLengthSize;
    }
    var list = std.ArrayList(NalUnit).empty;
    errdefer list.deinit(allocator);

    var pos: usize = 0;
    while (pos + nal_length_size <= packet.len) {
        const nal_len: usize = switch (nal_length_size) {
            1 => packet[pos],
            2 => std.mem.readInt(u16, packet[pos..][0..2], .big),
            4 => std.mem.readInt(u32, packet[pos..][0..4], .big),
            else => unreachable,
        };
        pos += nal_length_size;
        if (nal_len == 0) continue;
        if (pos + nal_len > packet.len) break;

        const hdr = packet[pos];
        try list.append(allocator, .{
            .nal_ref_idc = @intCast((hdr >> 5) & 0x03),
            .nal_unit_type = @intCast(hdr & 0x1F),
            .ebsp = packet[pos + 1 .. pos + nal_len],
        });
        pos += nal_len;
    }
    return list.toOwnedSlice(allocator);
}

test "BitReader Exp-Golomb and RBSP emulation removal" {
    const allocator = std.testing.allocator;
    // ue(0)=1, ue(1)=010, ue(2)=011, ue(3)=00100 => 1_010_011_00100_0000 = 0b10100110, 0b01000000
    const bits = [_]u8{ 0b10100110, 0b01000000 };
    var br = BitReader.init(&bits);
    try std.testing.expectEqual(@as(u32, 0), try br.readUe());
    try std.testing.expectEqual(@as(u32, 1), try br.readUe());
    try std.testing.expectEqual(@as(u32, 2), try br.readUe());
    try std.testing.expectEqual(@as(u32, 3), try br.readUe());

    const ebsp = [_]u8{ 0x00, 0x00, 0x03, 0x01, 0x00, 0x00, 0x03, 0x00, 0x42 };
    const rbsp = try rbspFromEbsp(allocator, &ebsp);
    defer allocator.free(rbsp);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x42 }, rbsp);
}
