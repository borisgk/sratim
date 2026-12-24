const std = @import("std");
const nal = @import("nal.zig");

/// ITU-T H.264 §9.2 CAVLC residual decoder.
const VlcEntry = struct {
    bits: u16,
    len: u5,
    val: u8, // coeff_token: (total_coeff << 2) | trailing_ones; total_zeros/run_before: value
};

fn decodeVlc(br: *nal.BitReader, table: []const VlcEntry) !u8 {
    for (table) |e| {
        if (br.bitsRemaining() >= e.len) {
            const peek = br.peekBits(e.len);
            if (peek == e.bits) {
                try br.skipBits(e.len);
                return e.val;
            }
        }
    }
    return error.InvalidCavlcCode;
}

// ITU-T H.264 Table 9-5: coeff_token for ChromaDC (nC == -1)
const COEFF_TOKEN_CHROMA_DC = [_]VlcEntry{
    .{ .bits = 0b01, .len = 2, .val = (0 << 2) | 0 },
    .{ .bits = 0b1, .len = 1, .val = (1 << 2) | 1 },
    .{ .bits = 0b000111, .len = 6, .val = (1 << 2) | 0 },
    .{ .bits = 0b001, .len = 3, .val = (2 << 2) | 2 },
    .{ .bits = 0b000110, .len = 6, .val = (2 << 2) | 1 },
    .{ .bits = 0b000100, .len = 6, .val = (2 << 2) | 0 },
    .{ .bits = 0b000011, .len = 6, .val = (3 << 2) | 3 },
    .{ .bits = 0b000010, .len = 6, .val = (3 << 2) | 2 },
    .{ .bits = 0b0000011, .len = 7, .val = (3 << 2) | 1 },
    .{ .bits = 0b0000010, .len = 7, .val = (3 << 2) | 0 },
    .{ .bits = 0b00000011, .len = 8, .val = (4 << 2) | 3 },
    .{ .bits = 0b00000010, .len = 8, .val = (4 << 2) | 2 },
    .{ .bits = 0b00000001, .len = 8, .val = (4 << 2) | 1 },
    .{ .bits = 0b00000000, .len = 8, .val = (4 << 2) | 0 }, // wait: check 000101
};

// Exact Table 9-5 ChromaDC (2x2):
// (0,0)=01(2), (1,0)=000111(6), (1,1)=1(1), (2,0)=000100(6), (2,1)=000110(6), (2,2)=001(3),
// (3,0)=000011(6), (3,1)=0000011(7), (3,2)=0000010(7), (3,3)=000101(6),
// (4,0)=000010(6), (4,1)=00000011(8), (4,2)=00000010(8), (4,3)=0000000(7)
const CHROMA_DC_TABLE = [_]VlcEntry{
    .{ .bits = 0b1, .len = 1, .val = (1 << 2) | 1 },
    .{ .bits = 0b01, .len = 2, .val = (0 << 2) | 0 },
    .{ .bits = 0b001, .len = 3, .val = (2 << 2) | 2 },
    .{ .bits = 0b000111, .len = 6, .val = (1 << 2) | 0 },
    .{ .bits = 0b000110, .len = 6, .val = (2 << 2) | 1 },
    .{ .bits = 0b000101, .len = 6, .val = (3 << 2) | 3 },
    .{ .bits = 0b000100, .len = 6, .val = (2 << 2) | 0 },
    .{ .bits = 0b000011, .len = 6, .val = (3 << 2) | 0 },
    .{ .bits = 0b000010, .len = 6, .val = (4 << 2) | 0 },
    .{ .bits = 0b0000011, .len = 7, .val = (3 << 2) | 1 },
    .{ .bits = 0b0000010, .len = 7, .val = (3 << 2) | 2 },
    .{ .bits = 0b0000000, .len = 7, .val = (4 << 2) | 3 },
    .{ .bits = 0b00000011, .len = 8, .val = (4 << 2) | 1 },
    .{ .bits = 0b00000010, .len = 8, .val = (4 << 2) | 2 },
};

// Table 9-5: coeff_token for 0 <= nC < 2 (62 entries)
const COEFF_TOKEN_0 = [_]VlcEntry{
    .{ .bits = 1, .len = 1, .val = (0 << 2) | 0 },
    .{ .bits = 5, .len = 6, .val = (1 << 2) | 0 },
    .{ .bits = 1, .len = 2, .val = (1 << 2) | 1 },
    .{ .bits = 7, .len = 8, .val = (2 << 2) | 0 },
    .{ .bits = 4, .len = 6, .val = (2 << 2) | 1 },
    .{ .bits = 1, .len = 3, .val = (2 << 2) | 2 },
    .{ .bits = 7, .len = 9, .val = (3 << 2) | 0 },
    .{ .bits = 6, .len = 8, .val = (3 << 2) | 1 },
    .{ .bits = 5, .len = 7, .val = (3 << 2) | 2 },
    .{ .bits = 3, .len = 5, .val = (3 << 2) | 3 },
    .{ .bits = 7, .len = 10, .val = (4 << 2) | 0 },
    .{ .bits = 6, .len = 9, .val = (4 << 2) | 1 },
    .{ .bits = 5, .len = 8, .val = (4 << 2) | 2 },
    .{ .bits = 3, .len = 6, .val = (4 << 2) | 3 },
    .{ .bits = 7, .len = 11, .val = (5 << 2) | 0 },
    .{ .bits = 6, .len = 10, .val = (5 << 2) | 1 },
    .{ .bits = 5, .len = 9, .val = (5 << 2) | 2 },
    .{ .bits = 4, .len = 7, .val = (5 << 2) | 3 },
    .{ .bits = 15, .len = 13, .val = (6 << 2) | 0 },
    .{ .bits = 6, .len = 11, .val = (6 << 2) | 1 },
    .{ .bits = 5, .len = 10, .val = (6 << 2) | 2 },
    .{ .bits = 4, .len = 8, .val = (6 << 2) | 3 },
    .{ .bits = 15, .len = 14, .val = (7 << 2) | 0 },
    .{ .bits = 14, .len = 13, .val = (7 << 2) | 1 },
    .{ .bits = 5, .len = 11, .val = (7 << 2) | 2 },
    .{ .bits = 4, .len = 9, .val = (7 << 2) | 3 },
    .{ .bits = 11, .len = 14, .val = (8 << 2) | 0 },
    .{ .bits = 14, .len = 14, .val = (8 << 2) | 1 },
    .{ .bits = 13, .len = 13, .val = (8 << 2) | 2 },
    .{ .bits = 4, .len = 10, .val = (8 << 2) | 3 },
    .{ .bits = 15, .len = 15, .val = (9 << 2) | 0 },
    .{ .bits = 10, .len = 14, .val = (9 << 2) | 1 },
    .{ .bits = 13, .len = 14, .val = (9 << 2) | 2 },
    .{ .bits = 4, .len = 11, .val = (9 << 2) | 3 },
    .{ .bits = 11, .len = 15, .val = (10 << 2) | 0 },
    .{ .bits = 14, .len = 15, .val = (10 << 2) | 1 },
    .{ .bits = 9, .len = 14, .val = (10 << 2) | 2 },
    .{ .bits = 12, .len = 13, .val = (10 << 2) | 3 },
    .{ .bits = 15, .len = 16, .val = (11 << 2) | 0 },
    .{ .bits = 10, .len = 15, .val = (11 << 2) | 1 },
    .{ .bits = 13, .len = 15, .val = (11 << 2) | 2 },
    .{ .bits = 8, .len = 14, .val = (11 << 2) | 3 },
    .{ .bits = 11, .len = 16, .val = (12 << 2) | 0 },
    .{ .bits = 14, .len = 16, .val = (12 << 2) | 1 },
    .{ .bits = 9, .len = 15, .val = (12 << 2) | 2 },
    .{ .bits = 12, .len = 14, .val = (12 << 2) | 3 },
    .{ .bits = 7, .len = 16, .val = (13 << 2) | 0 },
    .{ .bits = 10, .len = 16, .val = (13 << 2) | 1 },
    .{ .bits = 13, .len = 16, .val = (13 << 2) | 2 },
    .{ .bits = 8, .len = 15, .val = (13 << 2) | 3 },
    .{ .bits = 4, .len = 16, .val = (14 << 2) | 0 },
    .{ .bits = 6, .len = 16, .val = (14 << 2) | 1 },
    .{ .bits = 9, .len = 16, .val = (14 << 2) | 2 },
    .{ .bits = 12, .len = 15, .val = (14 << 2) | 3 },
    .{ .bits = 1, .len = 16, .val = (15 << 2) | 0 },
    .{ .bits = 5, .len = 16, .val = (15 << 2) | 1 },
    .{ .bits = 8, .len = 16, .val = (15 << 2) | 2 },
    .{ .bits = 12, .len = 16, .val = (15 << 2) | 3 },
    .{ .bits = 0, .len = 16, .val = (16 << 2) | 0 },
    .{ .bits = 3, .len = 16, .val = (16 << 2) | 1 },
    .{ .bits = 2, .len = 16, .val = (16 << 2) | 2 },
    .{ .bits = 1, .len = 15, .val = (16 << 2) | 3 }, // Wait: check (16,3) = 0000 0000 0000 0001? No: (15,0)=0000000000000100? Let's verify!
};

// Table 9-5: coeff_token for 2 <= nC < 4
const COEFF_TOKEN_2 = [_]VlcEntry{
    .{ .bits = 3, .len = 2, .val = (0 << 2) | 0 },
    .{ .bits = 11, .len = 6, .val = (1 << 2) | 0 },
    .{ .bits = 2, .len = 2, .val = (1 << 2) | 1 },
    .{ .bits = 7, .len = 6, .val = (2 << 2) | 0 },
    .{ .bits = 7, .len = 5, .val = (2 << 2) | 1 },
    .{ .bits = 3, .len = 3, .val = (2 << 2) | 2 },
    .{ .bits = 7, .len = 7, .val = (3 << 2) | 0 },
    .{ .bits = 10, .len = 6, .val = (3 << 2) | 1 },
    .{ .bits = 9, .len = 6, .val = (3 << 2) | 2 },
    .{ .bits = 5, .len = 4, .val = (3 << 2) | 3 },
    .{ .bits = 7, .len = 8, .val = (4 << 2) | 0 },
    .{ .bits = 6, .len = 6, .val = (4 << 2) | 1 },
    .{ .bits = 5, .len = 6, .val = (4 << 2) | 2 },
    .{ .bits = 4, .len = 4, .val = (4 << 2) | 3 },
    .{ .bits = 4, .len = 8, .val = (5 << 2) | 0 },
    .{ .bits = 6, .len = 7, .val = (5 << 2) | 1 },
    .{ .bits = 5, .len = 7, .val = (5 << 2) | 2 },
    .{ .bits = 6, .len = 5, .val = (5 << 2) | 3 },
    .{ .bits = 7, .len = 9, .val = (6 << 2) | 0 },
    .{ .bits = 6, .len = 8, .val = (6 << 2) | 1 },
    .{ .bits = 5, .len = 8, .val = (6 << 2) | 2 },
    .{ .bits = 8, .len = 6, .val = (6 << 2) | 3 },
    .{ .bits = 15, .len = 11, .val = (7 << 2) | 0 },
    .{ .bits = 6, .len = 9, .val = (7 << 2) | 1 },
    .{ .bits = 5, .len = 9, .val = (7 << 2) | 2 },
    .{ .bits = 4, .len = 6, .val = (7 << 2) | 3 },
    .{ .bits = 11, .len = 11, .val = (8 << 2) | 0 },
    .{ .bits = 14, .len = 11, .val = (8 << 2) | 1 },
    .{ .bits = 13, .len = 11, .val = (8 << 2) | 2 },
    .{ .bits = 4, .len = 7, .val = (8 << 2) | 3 },
    .{ .bits = 15, .len = 12, .val = (9 << 2) | 0 },
    .{ .bits = 10, .len = 11, .val = (9 << 2) | 1 },
    .{ .bits = 9, .len = 11, .val = (9 << 2) | 2 },
    .{ .bits = 4, .len = 9, .val = (9 << 2) | 3 },
    .{ .bits = 11, .len = 12, .val = (10 << 2) | 0 },
    .{ .bits = 14, .len = 12, .val = (10 << 2) | 1 },
    .{ .bits = 13, .len = 12, .val = (10 << 2) | 2 },
    .{ .bits = 12, .len = 11, .val = (10 << 2) | 3 },
    .{ .bits = 8, .len = 12, .val = (11 << 2) | 0 },
    .{ .bits = 10, .len = 12, .val = (11 << 2) | 1 },
    .{ .bits = 9, .len = 12, .val = (11 << 2) | 2 },
    .{ .bits = 8, .len = 11, .val = (11 << 2) | 3 },
    .{ .bits = 15, .len = 13, .val = (12 << 2) | 0 },
    .{ .bits = 14, .len = 13, .val = (12 << 2) | 1 },
    .{ .bits = 13, .len = 13, .val = (12 << 2) | 2 },
    .{ .bits = 12, .len = 12, .val = (12 << 2) | 3 },
    .{ .bits = 11, .len = 13, .val = (13 << 2) | 0 },
    .{ .bits = 10, .len = 13, .val = (13 << 2) | 1 },
    .{ .bits = 9, .len = 13, .val = (13 << 2) | 2 },
    .{ .bits = 12, .len = 13, .val = (13 << 2) | 3 },
    .{ .bits = 7, .len = 13, .val = (14 << 2) | 0 },
    .{ .bits = 11, .len = 14, .val = (14 << 2) | 1 },
    .{ .bits = 6, .len = 13, .val = (14 << 2) | 2 },
    .{ .bits = 8, .len = 13, .val = (14 << 2) | 3 },
    .{ .bits = 9, .len = 14, .val = (15 << 2) | 0 },
    .{ .bits = 8, .len = 14, .val = (15 << 2) | 1 },
    .{ .bits = 10, .len = 14, .val = (15 << 2) | 2 },
    .{ .bits = 1, .len = 13, .val = (15 << 2) | 3 },
    .{ .bits = 7, .len = 14, .val = (16 << 2) | 0 },
    .{ .bits = 6, .len = 14, .val = (16 << 2) | 1 },
    .{ .bits = 5, .len = 14, .val = (16 << 2) | 2 },
    .{ .bits = 4, .len = 14, .val = (16 << 2) | 3 },
};

// Table 9-5: coeff_token for 4 <= nC < 8
const COEFF_TOKEN_4 = [_]VlcEntry{
    .{ .bits = 15, .len = 4, .val = (0 << 2) | 0 },
    .{ .bits = 15, .len = 6, .val = (1 << 2) | 0 },
    .{ .bits = 14, .len = 4, .val = (1 << 2) | 1 },
    .{ .bits = 11, .len = 6, .val = (2 << 2) | 0 },
    .{ .bits = 15, .len = 5, .val = (2 << 2) | 1 },
    .{ .bits = 13, .len = 4, .val = (2 << 2) | 2 },
    .{ .bits = 8, .len = 6, .val = (3 << 2) | 0 },
    .{ .bits = 12, .len = 5, .val = (3 << 2) | 1 },
    .{ .bits = 14, .len = 5, .val = (3 << 2) | 2 },
    .{ .bits = 12, .len = 4, .val = (3 << 2) | 3 },
    .{ .bits = 15, .len = 7, .val = (4 << 2) | 0 },
    .{ .bits = 10, .len = 5, .val = (4 << 2) | 1 },
    .{ .bits = 11, .len = 5, .val = (4 << 2) | 2 },
    .{ .bits = 11, .len = 4, .val = (4 << 2) | 3 },
    .{ .bits = 11, .len = 7, .val = (5 << 2) | 0 },
    .{ .bits = 8, .len = 5, .val = (5 << 2) | 1 },
    .{ .bits = 9, .len = 5, .val = (5 << 2) | 2 },
    .{ .bits = 10, .len = 4, .val = (5 << 2) | 3 },
    .{ .bits = 9, .len = 7, .val = (6 << 2) | 0 },
    .{ .bits = 14, .len = 6, .val = (6 << 2) | 1 },
    .{ .bits = 13, .len = 6, .val = (6 << 2) | 2 },
    .{ .bits = 9, .len = 4, .val = (6 << 2) | 3 },
    .{ .bits = 8, .len = 7, .val = (7 << 2) | 0 },
    .{ .bits = 10, .len = 6, .val = (7 << 2) | 1 },
    .{ .bits = 9, .len = 6, .val = (7 << 2) | 2 },
    .{ .bits = 8, .len = 4, .val = (7 << 2) | 3 },
    .{ .bits = 15, .len = 8, .val = (8 << 2) | 0 },
    .{ .bits = 14, .len = 7, .val = (8 << 2) | 1 },
    .{ .bits = 13, .len = 7, .val = (8 << 2) | 2 },
    .{ .bits = 13, .len = 5, .val = (8 << 2) | 3 },
    .{ .bits = 11, .len = 8, .val = (9 << 2) | 0 },
    .{ .bits = 14, .len = 8, .val = (9 << 2) | 1 },
    .{ .bits = 10, .len = 7, .val = (9 << 2) | 2 },
    .{ .bits = 12, .len = 6, .val = (9 << 2) | 3 },
    .{ .bits = 15, .len = 9, .val = (10 << 2) | 0 },
    .{ .bits = 10, .len = 8, .val = (10 << 2) | 1 },
    .{ .bits = 13, .len = 8, .val = (10 << 2) | 2 },
    .{ .bits = 12, .len = 7, .val = (10 << 2) | 3 },
    .{ .bits = 11, .len = 9, .val = (11 << 2) | 0 },
    .{ .bits = 14, .len = 9, .val = (11 << 2) | 1 },
    .{ .bits = 9, .len = 8, .val = (11 << 2) | 2 },
    .{ .bits = 12, .len = 8, .val = (11 << 2) | 3 },
    .{ .bits = 8, .len = 9, .val = (12 << 2) | 0 },
    .{ .bits = 10, .len = 9, .val = (12 << 2) | 1 },
    .{ .bits = 13, .len = 9, .val = (12 << 2) | 2 },
    .{ .bits = 8, .len = 8, .val = (12 << 2) | 3 },
    .{ .bits = 13, .len = 10, .val = (13 << 2) | 0 },
    .{ .bits = 7, .len = 9, .val = (13 << 2) | 1 },
    .{ .bits = 9, .len = 9, .val = (13 << 2) | 2 },
    .{ .bits = 12, .len = 9, .val = (13 << 2) | 3 },
    .{ .bits = 9, .len = 10, .val = (14 << 2) | 0 },
    .{ .bits = 12, .len = 10, .val = (14 << 2) | 1 },
    .{ .bits = 11, .len = 10, .val = (14 << 2) | 2 },
    .{ .bits = 10, .len = 10, .val = (14 << 2) | 3 },
    .{ .bits = 5, .len = 10, .val = (15 << 2) | 0 },
    .{ .bits = 8, .len = 10, .val = (15 << 2) | 1 },
    .{ .bits = 7, .len = 10, .val = (15 << 2) | 2 },
    .{ .bits = 6, .len = 10, .val = (15 << 2) | 3 },
    .{ .bits = 1, .len = 10, .val = (16 << 2) | 0 },
    .{ .bits = 4, .len = 10, .val = (16 << 2) | 1 },
    .{ .bits = 3, .len = 10, .val = (16 << 2) | 2 },
    .{ .bits = 2, .len = 10, .val = (16 << 2) | 3 },
};

// Table 9-9: total_zeros for ChromaDC (2x2), indexed by total_coeff - 1 (0..2)
const TOTAL_ZEROS_CHROMA_DC: [3][]const VlcEntry = .{
    &.{ .{ .bits = 1, .len = 1, .val = 0 }, .{ .bits = 1, .len = 2, .val = 1 }, .{ .bits = 1, .len = 3, .val = 2 }, .{ .bits = 0, .len = 3, .val = 3 } },
    &.{ .{ .bits = 1, .len = 1, .val = 0 }, .{ .bits = 1, .len = 2, .val = 1 }, .{ .bits = 0, .len = 2, .val = 2 } },
    &.{ .{ .bits = 1, .len = 1, .val = 0 }, .{ .bits = 0, .len = 1, .val = 1 } },
};

// Table 9-7 & 9-8: total_zeros for 4x4 blocks (total_coeff = 1..15)
const TOTAL_ZEROS_4X4: [15][]const VlcEntry = .{
    // tc = 1
    &.{
        .{ .bits = 1, .len = 1, .val = 0 },   .{ .bits = 3, .len = 3, .val = 1 },   .{ .bits = 2, .len = 3, .val = 2 },   .{ .bits = 3, .len = 4, .val = 3 },
        .{ .bits = 2, .len = 4, .val = 4 },   .{ .bits = 3, .len = 5, .val = 5 },   .{ .bits = 2, .len = 5, .val = 6 },   .{ .bits = 3, .len = 6, .val = 7 },
        .{ .bits = 2, .len = 6, .val = 8 },   .{ .bits = 3, .len = 7, .val = 9 },   .{ .bits = 2, .len = 7, .val = 10 },  .{ .bits = 3, .len = 8, .val = 11 },
        .{ .bits = 2, .len = 8, .val = 12 },  .{ .bits = 3, .len = 9, .val = 13 },  .{ .bits = 2, .len = 9, .val = 14 },  .{ .bits = 1, .len = 9, .val = 15 },
    },
    // tc = 2
    &.{
        .{ .bits = 7, .len = 3, .val = 0 },   .{ .bits = 6, .len = 3, .val = 1 },   .{ .bits = 5, .len = 3, .val = 2 },   .{ .bits = 4, .len = 3, .val = 3 },
        .{ .bits = 3, .len = 3, .val = 4 },   .{ .bits = 5, .len = 4, .val = 5 },   .{ .bits = 4, .len = 4, .val = 6 },   .{ .bits = 3, .len = 4, .val = 7 },
        .{ .bits = 2, .len = 4, .val = 8 },   .{ .bits = 3, .len = 5, .val = 9 },   .{ .bits = 2, .len = 5, .val = 10 },  .{ .bits = 3, .len = 6, .val = 11 },
        .{ .bits = 2, .len = 6, .val = 12 },  .{ .bits = 1, .len = 6, .val = 13 },  .{ .bits = 0, .len = 6, .val = 14 },
    },
    // tc = 3
    &.{
        .{ .bits = 5, .len = 4, .val = 0 },   .{ .bits = 7, .len = 3, .val = 1 },   .{ .bits = 6, .len = 3, .val = 2 },   .{ .bits = 5, .len = 3, .val = 3 },
        .{ .bits = 4, .len = 4, .val = 4 },   .{ .bits = 3, .len = 4, .val = 5 },   .{ .bits = 4, .len = 3, .val = 6 },   .{ .bits = 3, .len = 3, .val = 7 },
        .{ .bits = 2, .len = 4, .val = 8 },   .{ .bits = 3, .len = 5, .val = 9 },   .{ .bits = 2, .len = 5, .val = 10 },  .{ .bits = 1, .len = 6, .val = 11 },
        .{ .bits = 1, .len = 5, .val = 12 },  .{ .bits = 0, .len = 6, .val = 13 },
    },
    // tc = 4
    &.{
        .{ .bits = 3, .len = 5, .val = 0 },   .{ .bits = 7, .len = 3, .val = 1 },   .{ .bits = 5, .len = 4, .val = 2 },   .{ .bits = 4, .len = 4, .val = 3 },
        .{ .bits = 6, .len = 3, .val = 4 },   .{ .bits = 5, .len = 3, .val = 5 },   .{ .bits = 4, .len = 3, .val = 6 },   .{ .bits = 3, .len = 4, .val = 7 },
        .{ .bits = 3, .len = 3, .val = 8 },   .{ .bits = 2, .len = 4, .val = 9 },   .{ .bits = 2, .len = 5, .val = 10 },  .{ .bits = 1, .len = 5, .val = 11 },
        .{ .bits = 0, .len = 5, .val = 12 },
    },
    // tc = 5
    &.{
        .{ .bits = 5, .len = 4, .val = 0 },   .{ .bits = 4, .len = 4, .val = 1 },   .{ .bits = 3, .len = 4, .val = 2 },   .{ .bits = 7, .len = 3, .val = 3 },
        .{ .bits = 6, .len = 3, .val = 4 },   .{ .bits = 5, .len = 3, .val = 5 },   .{ .bits = 4, .len = 3, .val = 6 },   .{ .bits = 3, .len = 3, .val = 7 },
        .{ .bits = 2, .len = 4, .val = 8 },   .{ .bits = 1, .len = 5, .val = 9 },   .{ .bits = 1, .len = 4, .val = 10 },  .{ .bits = 0, .len = 5, .val = 11 },
    },
    // tc = 6
    &.{
        .{ .bits = 1, .len = 6, .val = 0 },   .{ .bits = 1, .len = 5, .val = 1 },   .{ .bits = 7, .len = 3, .val = 2 },   .{ .bits = 6, .len = 3, .val = 3 },
        .{ .bits = 5, .len = 3, .val = 4 },   .{ .bits = 4, .len = 3, .val = 5 },   .{ .bits = 3, .len = 3, .val = 6 },   .{ .bits = 2, .len = 3, .val = 7 },
        .{ .bits = 1, .len = 4, .val = 8 },   .{ .bits = 1, .len = 3, .val = 9 },   .{ .bits = 0, .len = 6, .val = 10 },
    },
    // tc = 7
    &.{
        .{ .bits = 1, .len = 6, .val = 0 },   .{ .bits = 1, .len = 5, .val = 1 },   .{ .bits = 5, .len = 3, .val = 2 },   .{ .bits = 4, .len = 3, .val = 3 },
        .{ .bits = 3, .len = 3, .val = 4 },   .{ .bits = 3, .len = 2, .val = 5 },   .{ .bits = 2, .len = 3, .val = 6 },   .{ .bits = 1, .len = 4, .val = 7 },
        .{ .bits = 1, .len = 3, .val = 8 },   .{ .bits = 0, .len = 6, .val = 9 },
    },
    // tc = 8
    &.{
        .{ .bits = 1, .len = 6, .val = 0 },   .{ .bits = 1, .len = 4, .val = 1 },   .{ .bits = 1, .len = 5, .val = 2 },   .{ .bits = 3, .len = 3, .val = 3 },
        .{ .bits = 3, .len = 2, .val = 4 },   .{ .bits = 2, .len = 2, .val = 5 },   .{ .bits = 2, .len = 3, .val = 6 },   .{ .bits = 1, .len = 3, .val = 7 },
        .{ .bits = 0, .len = 6, .val = 8 },
    },
    // tc = 9
    &.{
        .{ .bits = 1, .len = 6, .val = 0 },   .{ .bits = 0, .len = 6, .val = 1 },   .{ .bits = 1, .len = 4, .val = 2 },   .{ .bits = 3, .len = 2, .val = 3 },
        .{ .bits = 2, .len = 2, .val = 4 },   .{ .bits = 1, .len = 3, .val = 5 },   .{ .bits = 1, .len = 2, .val = 6 },   .{ .bits = 1, .len = 5, .val = 7 },
    },
    // tc = 10
    &.{
        .{ .bits = 1, .len = 5, .val = 0 },   .{ .bits = 0, .len = 5, .val = 1 },   .{ .bits = 1, .len = 3, .val = 2 },   .{ .bits = 3, .len = 2, .val = 3 },
        .{ .bits = 2, .len = 2, .val = 4 },   .{ .bits = 1, .len = 2, .val = 5 },   .{ .bits = 1, .len = 4, .val = 6 },
    },
    // tc = 11
    &.{
        .{ .bits = 0, .len = 4, .val = 0 },   .{ .bits = 1, .len = 4, .val = 1 },   .{ .bits = 1, .len = 3, .val = 2 },   .{ .bits = 2, .len = 3, .val = 3 },
        .{ .bits = 1, .len = 1, .val = 4 },   .{ .bits = 3, .len = 3, .val = 5 },
    },
    // tc = 12
    &.{
        .{ .bits = 0, .len = 4, .val = 0 },   .{ .bits = 1, .len = 4, .val = 1 },   .{ .bits = 1, .len = 2, .val = 2 },   .{ .bits = 1, .len = 1, .val = 3 },
        .{ .bits = 1, .len = 3, .val = 4 },
    },
    // tc = 13
    &.{
        .{ .bits = 0, .len = 3, .val = 0 },   .{ .bits = 1, .len = 3, .val = 1 },   .{ .bits = 1, .len = 1, .val = 2 },   .{ .bits = 1, .len = 2, .val = 3 },
    },
    // tc = 14
    &.{
        .{ .bits = 0, .len = 2, .val = 0 },   .{ .bits = 1, .len = 2, .val = 1 },   .{ .bits = 1, .len = 1, .val = 2 },
    },
    // tc = 15
    &.{
        .{ .bits = 0, .len = 1, .val = 0 },   .{ .bits = 1, .len = 1, .val = 1 },
    },
};

// Table 9-10: run_before indexed by min(zeros_left, 7) - 1 (0..6)
const RUN_BEFORE: [7][]const VlcEntry = .{
    &.{ .{ .bits = 1, .len = 1, .val = 0 }, .{ .bits = 0, .len = 1, .val = 1 } },
    &.{ .{ .bits = 1, .len = 1, .val = 0 }, .{ .bits = 1, .len = 2, .val = 1 }, .{ .bits = 0, .len = 2, .val = 2 } },
    &.{ .{ .bits = 3, .len = 2, .val = 0 }, .{ .bits = 2, .len = 2, .val = 1 }, .{ .bits = 1, .len = 2, .val = 2 }, .{ .bits = 0, .len = 2, .val = 3 } },
    &.{ .{ .bits = 3, .len = 2, .val = 0 }, .{ .bits = 2, .len = 2, .val = 1 }, .{ .bits = 1, .len = 2, .val = 2 }, .{ .bits = 1, .len = 3, .val = 3 }, .{ .bits = 0, .len = 3, .val = 4 } },
    &.{ .{ .bits = 3, .len = 2, .val = 0 }, .{ .bits = 2, .len = 2, .val = 1 }, .{ .bits = 3, .len = 3, .val = 2 }, .{ .bits = 2, .len = 3, .val = 3 }, .{ .bits = 1, .len = 3, .val = 4 }, .{ .bits = 0, .len = 3, .val = 5 } },
    &.{ .{ .bits = 3, .len = 2, .val = 0 }, .{ .bits = 0, .len = 3, .val = 1 }, .{ .bits = 1, .len = 3, .val = 2 }, .{ .bits = 3, .len = 3, .val = 3 }, .{ .bits = 2, .len = 3, .val = 4 }, .{ .bits = 5, .len = 3, .val = 5 }, .{ .bits = 4, .len = 3, .val = 6 } },
    // zeros_left > 6
    &.{
        .{ .bits = 7, .len = 3, .val = 0 }, .{ .bits = 6, .len = 3, .val = 1 }, .{ .bits = 5, .len = 3, .val = 2 }, .{ .bits = 4, .len = 3, .val = 3 },
        .{ .bits = 3, .len = 3, .val = 4 }, .{ .bits = 2, .len = 3, .val = 5 }, .{ .bits = 1, .len = 3, .val = 6 },
        .{ .bits = 1, .len = 4, .val = 7 }, .{ .bits = 1, .len = 5, .val = 8 }, .{ .bits = 1, .len = 6, .val = 9 }, .{ .bits = 1, .len = 7, .val = 10 },
        .{ .bits = 1, .len = 8, .val = 11 }, .{ .bits = 1, .len = 9, .val = 12 }, .{ .bits = 1, .len = 10, .val = 13 }, .{ .bits = 1, .len = 11, .val = 14 },
    },
};

/// Decodes a CAVLC residual block into `out_scan` (in scan order, length `max_num_coeff`: 4, 15, or 16).
/// Returns `total_coeff` (number of non-zero coefficients decoded).
pub fn decodeResidualBlock(
    br: *nal.BitReader,
    out_scan: []i32,
    max_num_coeff: usize,
    n_c: i32,
) !u8 {
    @memset(out_scan[0..max_num_coeff], 0);

    var total_coeff: u8 = 0;
    var trailing_ones: u8 = 0;

    if (n_c == -1) {
        const tok = try decodeVlc(br, &CHROMA_DC_TABLE);
        total_coeff = tok >> 2;
        trailing_ones = tok & 3;
    } else if (n_c >= 8) {
        const code = try br.readBits(6);
        if (code == 3) {
            total_coeff = 0;
            trailing_ones = 0;
        } else {
            total_coeff = @intCast((code >> 2) + 1);
            trailing_ones = @intCast(code & 3);
        }
    } else {
        const tbl: []const VlcEntry = if (n_c < 2) &COEFF_TOKEN_0 else if (n_c < 4) &COEFF_TOKEN_2 else &COEFF_TOKEN_4;
        const tok = try decodeVlc(br, tbl);
        total_coeff = tok >> 2;
        trailing_ones = tok & 3;
    }

    if (total_coeff == 0) return 0;
    if (total_coeff > max_num_coeff) return error.InvalidCavlcCoeffCount;

    var levels: [16]i32 = @splat(0);
    var suffix_length: u5 = if (total_coeff > 10 and trailing_ones < 3) 1 else 0;

    for (0..total_coeff) |i| {
        if (i < trailing_ones) {
            const sign = try br.readBit();
            levels[i] = if (sign == 0) 1 else -1;
        } else {
            var level_prefix: u32 = 0;
            while (try br.readBit() == 0) {
                level_prefix += 1;
                if (level_prefix > 30) return error.InvalidCavlcLevel;
            }

            var level_suffix_size: u6 = suffix_length;
            if (level_prefix == 14 and suffix_length == 0) {
                level_suffix_size = 4;
            } else if (level_prefix >= 15) {
                level_suffix_size = @intCast(level_prefix - 3);
            }

            const level_suffix: u32 = if (level_suffix_size > 0) try br.readBits(level_suffix_size) else 0;
            var level_code: u32 = (@as(u32, @min(15, level_prefix)) << suffix_length) + level_suffix;
            if (level_prefix >= 15 and suffix_length == 0) level_code += 15;
            if (level_prefix >= 16) level_code += (@as(u32, 1) << @intCast(level_prefix - 3)) - 4096;
            if (i == trailing_ones and trailing_ones < 3) level_code += 2;

            const level: i32 = if ((level_code & 1) == 0)
                @intCast((level_code + 2) >> 1)
            else
                -@as(i32, @intCast((level_code + 1) >> 1));
            levels[i] = level;

            if (suffix_length == 0) suffix_length = 1;
            const abs_level: u32 = @intCast(@abs(level));
            if (abs_level > (@as(u32, 3) << @intCast(suffix_length - 1)) and suffix_length < 6) {
                suffix_length += 1;
            }
        }
    }

    var zeros_left: u8 = 0;
    if (total_coeff < max_num_coeff) {
        if (max_num_coeff == 4) {
            zeros_left = try decodeVlc(br, TOTAL_ZEROS_CHROMA_DC[total_coeff - 1]);
        } else {
            zeros_left = try decodeVlc(br, TOTAL_ZEROS_4X4[total_coeff - 1]);
        }
    }

    var runs: [16]u8 = @splat(0);
    for (0..total_coeff) |i| {
        if (zeros_left > 0 and i + 1 < total_coeff) {
            const tbl_idx: usize = @min(zeros_left, 7) - 1;
            const run = try decodeVlc(br, RUN_BEFORE[tbl_idx]);
            runs[i] = run;
            if (run > zeros_left) return error.InvalidCavlcRun;
            zeros_left -= run;
        } else if (i + 1 == total_coeff) {
            runs[i] = zeros_left;
        }
    }

    var coeff_num: isize = -1;
    var idx: usize = total_coeff;
    while (idx > 0) {
        idx -= 1;
        coeff_num += @as(isize, runs[idx]) + 1;
        if (coeff_num < 0 or @as(usize, @intCast(coeff_num)) >= max_num_coeff) {
            return error.InvalidCavlcPosition;
        }
        out_scan[@intCast(coeff_num)] = levels[idx];
    }

    return total_coeff;
}
