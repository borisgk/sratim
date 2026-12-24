const std = @import("std");

/// ITU-T H.264 Table 9-44: rangeTabLPS[pStateIdx][qCodIRangeIdx]
const RANGE_TAB_LPS = [64][4]u8{
    .{ 128, 176, 208, 240 }, .{ 128, 167, 197, 227 }, .{ 128, 158, 187, 216 }, .{ 123, 150, 178, 205 },
    .{ 116, 142, 169, 195 }, .{ 111, 135, 160, 185 }, .{ 105, 128, 152, 175 }, .{ 100, 122, 144, 166 },
    .{ 95,  116, 137, 158 }, .{ 90,  110, 130, 150 }, .{ 85,  104, 123, 142 }, .{ 81,  99,  117, 135 },
    .{ 77,  94,  111, 128 }, .{ 73,  89,  105, 122 }, .{ 69,  85,  100, 116 }, .{ 66,  80,  95,  110 },
    .{ 62,  76,  90,  104 }, .{ 59,  72,  86,  99 },  .{ 56,  69,  81,  94 },  .{ 53,  65,  77,  89 },
    .{ 51,  62,  73,  85 },  .{ 48,  59,  69,  80 },  .{ 46,  56,  66,  76 },  .{ 43,  53,  63,  72 },
    .{ 41,  50,  59,  69 },  .{ 39,  48,  56,  65 },  .{ 37,  45,  54,  62 },  .{ 35,  43,  51,  59 },
    .{ 33,  41,  48,  56 },  .{ 32,  39,  46,  53 },  .{ 30,  37,  43,  50 },  .{ 29,  35,  41,  48 },
    .{ 27,  33,  39,  45 },  .{ 26,  31,  37,  43 },  .{ 24,  30,  35,  41 },  .{ 23,  28,  33,  39 },
    .{ 22,  27,  32,  37 },  .{ 21,  26,  30,  35 },  .{ 20,  24,  29,  33 },  .{ 19,  23,  27,  31 },
    .{ 18,  22,  26,  30 },  .{ 17,  21,  25,  28 },  .{ 16,  20,  23,  27 },  .{ 15,  19,  22,  25 },
    .{ 14,  18,  21,  24 },  .{ 14,  17,  20,  23 },  .{ 13,  16,  19,  22 },  .{ 12,  15,  18,  21 },
    .{ 12,  14,  17,  20 },  .{ 11,  14,  16,  19 },  .{ 11,  13,  15,  18 },  .{ 10,  12,  15,  17 },
    .{ 10,  12,  14,  16 },  .{ 9,   11,  13,  15 },  .{ 9,   11,  12,  14 },  .{ 8,   10,  12,  14 },
    .{ 8,   9,   11,  13 },  .{ 7,   9,   11,  12 },  .{ 7,   9,   10,  12 },  .{ 7,   8,   10,  11 },
    .{ 6,   8,   9,   11 },  .{ 6,   7,   9,   10 },  .{ 6,   7,   8,   9 },   .{ 2,   2,   2,   2 },
};

/// ITU-T H.264 Table 9-45: transIdxLPS[pStateIdx]
const TRANS_IDX_LPS = [64]u8{
    0,  0,  1,  2,  2,  4,  4,  5,  6,  7,  8,  9,  9,  11, 11, 12,
    13, 13, 15, 15, 16, 16, 18, 18, 19, 19, 21, 21, 22, 22, 23, 24,
    24, 25, 26, 26, 27, 27, 28, 29, 29, 30, 30, 30, 31, 32, 32, 33,
    33, 33, 34, 34, 35, 35, 35, 36, 36, 36, 37, 37, 37, 38, 38, 63,
};

/// ITU-T H.264 Table 9-45: transIdxMPS[pStateIdx]
const TRANS_IDX_MPS = [64]u8{
    1,  2,  3,  4,  5,  6,  7,  8,  9,  10, 11, 12, 13, 14, 15, 16,
    17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32,
    33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48,
    49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 62, 63,
};

/// ITU-T H.264 Tables 9-12..9-23 & 9-33: CABAC context initialization (m, n) for I-slices.
/// Covers ctxIdx 0..459 (only I-slice-used indices need non-zero values; all are populated).
const MN = struct { m: i8, n: i8 };

const CTX_INIT_I: [460]MN = blk: {
    var t: [460]MN = @splat(.{ .m = 0, .n = 64 });
    // 0..10: mb_type (I-slice: 3..10, Table 9-12)
    t[0] = .{ .m = 20, .n = -15 };
    t[1] = .{ .m = 2, .n = 54 };
    t[2] = .{ .m = 3, .n = 74 };
    t[3] = .{ .m = 20, .n = -15 };
    t[4] = .{ .m = 2, .n = 54 };
    t[5] = .{ .m = 3, .n = 74 };
    t[6] = .{ .m = -28, .n = 127 };
    t[7] = .{ .m = -23, .n = 104 };
    t[8] = .{ .m = -6, .n = 53 };
    t[9] = .{ .m = -1, .n = 54 };
    t[10] = .{ .m = 7, .n = 51 };

    // 60..69: mb_qp_delta, intra_chroma_pred_mode, prev/rem_intra4x4_pred_mode
    t[60] = .{ .m = 0, .n = 41 };
    t[61] = .{ .m = 0, .n = 63 };
    t[62] = .{ .m = 0, .n = 63 };
    t[63] = .{ .m = 0, .n = 63 };
    t[64] = .{ .m = -9, .n = 83 };
    t[65] = .{ .m = 4, .n = 86 };
    t[66] = .{ .m = 0, .n = 97 };
    t[67] = .{ .m = -7, .n = 72 };
    t[68] = .{ .m = 13, .n = 41 };
    t[69] = .{ .m = 3, .n = 62 };

    // 70..104: mb_field_decoding_flag (70..72), coded_block_pattern (73..84), coded_block_flag (85..104)
    const cbp_cbf_mn = [_]MN{
        .{ .m = 0, .n = 11 },    .{ .m = 1, .n = 55 },    .{ .m = 0, .n = 69 },
        .{ .m = -17, .n = 127 }, .{ .m = -13, .n = 102 }, .{ .m = 0, .n = 82 },    .{ .m = -7, .n = 74 },
        .{ .m = -21, .n = 107 }, .{ .m = -27, .n = 127 }, .{ .m = -31, .n = 127 }, .{ .m = -24, .n = 127 },
        .{ .m = -18, .n = 95 },  .{ .m = -27, .n = 127 }, .{ .m = -21, .n = 114 }, .{ .m = -30, .n = 127 },
        .{ .m = -17, .n = 123 }, .{ .m = -12, .n = 115 }, .{ .m = -16, .n = 122 }, .{ .m = -11, .n = 115 },
        .{ .m = -12, .n = 63 },  .{ .m = -2, .n = 68 },   .{ .m = -15, .n = 84 },  .{ .m = -13, .n = 104 },
        .{ .m = -3, .n = 70 },   .{ .m = -8, .n = 93 },   .{ .m = -10, .n = 90 },  .{ .m = -30, .n = 127 },
        .{ .m = -1, .n = 74 },   .{ .m = -6, .n = 97 },   .{ .m = -7, .n = 91 },   .{ .m = -20, .n = 127 },
        .{ .m = -4, .n = 56 },   .{ .m = -5, .n = 82 },   .{ .m = -7, .n = 76 },   .{ .m = -22, .n = 125 },
    };
    for (cbp_cbf_mn, 0..) |v, i| t[70 + i] = v;

    // 105..165: significant_coeff_flag (frame)
    const sig_mn = [_]MN{
        .{ .m = -7, .n = 93 },   .{ .m = -11, .n = 87 },  .{ .m = -3, .n = 77 },   .{ .m = -5, .n = 71 },
        .{ .m = -4, .n = 63 },   .{ .m = -4, .n = 68 },   .{ .m = -12, .n = 84 },  .{ .m = -7, .n = 62 },
        .{ .m = -7, .n = 65 },   .{ .m = 8, .n = 61 },    .{ .m = 5, .n = 56 },    .{ .m = -2, .n = 66 },
        .{ .m = 1, .n = 64 },    .{ .m = 0, .n = 61 },    .{ .m = -2, .n = 78 },   .{ .m = 1, .n = 50 },
        .{ .m = 7, .n = 52 },    .{ .m = 10, .n = 35 },   .{ .m = 0, .n = 44 },    .{ .m = 11, .n = 38 },
        .{ .m = 1, .n = 45 },    .{ .m = 0, .n = 46 },    .{ .m = 5, .n = 44 },    .{ .m = 31, .n = 17 },
        .{ .m = 1, .n = 51 },    .{ .m = 7, .n = 50 },    .{ .m = 28, .n = 19 },   .{ .m = 16, .n = 33 },
        .{ .m = 14, .n = 62 },   .{ .m = -13, .n = 108 }, .{ .m = -15, .n = 100 }, .{ .m = -13, .n = 101 },
        .{ .m = -13, .n = 91 },  .{ .m = -12, .n = 94 },  .{ .m = -10, .n = 88 },  .{ .m = -16, .n = 84 },
        .{ .m = -10, .n = 86 },  .{ .m = -7, .n = 83 },   .{ .m = -13, .n = 87 },  .{ .m = -19, .n = 94 },
        .{ .m = 1, .n = 70 },    .{ .m = 0, .n = 72 },    .{ .m = -5, .n = 74 },   .{ .m = 18, .n = 59 },
        .{ .m = -8, .n = 102 },  .{ .m = -15, .n = 100 }, .{ .m = 0, .n = 95 },    .{ .m = -4, .n = 75 },
        .{ .m = 2, .n = 72 },    .{ .m = -11, .n = 75 },  .{ .m = -3, .n = 71 },   .{ .m = 15, .n = 46 },
        .{ .m = -13, .n = 69 },  .{ .m = 0, .n = 62 },    .{ .m = 0, .n = 65 },    .{ .m = 21, .n = 37 },
        .{ .m = -15, .n = 72 },  .{ .m = 9, .n = 57 },    .{ .m = 16, .n = 54 },   .{ .m = 0, .n = 62 },
        .{ .m = 12, .n = 72 },
    };
    for (sig_mn, 0..) |v, i| t[105 + i] = v;

    // 166..226: last_significant_coeff_flag (frame)
    const last_mn = [_]MN{
        .{ .m = 24, .n = 0 },   .{ .m = 15, .n = 9 },   .{ .m = 8, .n = 25 },   .{ .m = 13, .n = 18 },
        .{ .m = 15, .n = 9 },   .{ .m = 13, .n = 19 },  .{ .m = 10, .n = 37 },  .{ .m = 12, .n = 18 },
        .{ .m = 6, .n = 29 },   .{ .m = 20, .n = 33 },  .{ .m = 15, .n = 30 },  .{ .m = 4, .n = 45 },
        .{ .m = 1, .n = 58 },   .{ .m = 0, .n = 62 },   .{ .m = 7, .n = 61 },   .{ .m = 12, .n = 38 },
        .{ .m = 11, .n = 45 },  .{ .m = 15, .n = 39 },  .{ .m = 11, .n = 42 },  .{ .m = 13, .n = 44 },
        .{ .m = 16, .n = 45 },  .{ .m = 12, .n = 41 },  .{ .m = 10, .n = 49 },  .{ .m = 30, .n = 34 },
        .{ .m = 18, .n = 42 },  .{ .m = 10, .n = 55 },  .{ .m = 17, .n = 51 },  .{ .m = 17, .n = 46 },
        .{ .m = 0, .n = 89 },   .{ .m = 26, .n = -19 }, .{ .m = 22, .n = -17 }, .{ .m = 26, .n = -17 },
        .{ .m = 30, .n = -25 }, .{ .m = 28, .n = -20 }, .{ .m = 33, .n = -23 }, .{ .m = 37, .n = -27 },
        .{ .m = 33, .n = -23 }, .{ .m = 40, .n = -28 }, .{ .m = 38, .n = -17 }, .{ .m = 33, .n = -11 },
        .{ .m = 40, .n = -15 }, .{ .m = 41, .n = -6 },  .{ .m = 38, .n = 1 },   .{ .m = 41, .n = 17 },
        .{ .m = 30, .n = -6 },  .{ .m = 27, .n = 3 },   .{ .m = 26, .n = 22 },  .{ .m = 37, .n = -16 },
        .{ .m = 35, .n = -4 },  .{ .m = 38, .n = -8 },  .{ .m = 38, .n = -3 },  .{ .m = 37, .n = 3 },
        .{ .m = 38, .n = 5 },   .{ .m = 42, .n = 0 },   .{ .m = 35, .n = 16 },  .{ .m = 39, .n = 22 },
        .{ .m = 14, .n = 48 },  .{ .m = 27, .n = 37 },  .{ .m = 21, .n = 60 },  .{ .m = 12, .n = 68 },
        .{ .m = 2, .n = 97 },
    };
    for (last_mn, 0..) |v, i| t[166 + i] = v;

    // 227..275: coeff_abs_level_minus1
    const lvl_mn = [_]MN{
        .{ .m = -3, .n = 71 },  .{ .m = -6, .n = 42 },  .{ .m = -5, .n = 50 },  .{ .m = -3, .n = 54 },
        .{ .m = -2, .n = 62 },  .{ .m = 0, .n = 58 },   .{ .m = 1, .n = 63 },   .{ .m = -2, .n = 72 },
        .{ .m = -1, .n = 74 },  .{ .m = -9, .n = 91 },  .{ .m = -5, .n = 67 },  .{ .m = -5, .n = 27 },
        .{ .m = -3, .n = 39 },  .{ .m = -2, .n = 44 },  .{ .m = 0, .n = 46 },   .{ .m = -16, .n = 64 },
        .{ .m = -8, .n = 68 },  .{ .m = -10, .n = 78 }, .{ .m = -6, .n = 77 },  .{ .m = -10, .n = 86 },
        .{ .m = -12, .n = 92 }, .{ .m = -15, .n = 55 }, .{ .m = -10, .n = 60 }, .{ .m = -6, .n = 62 },
        .{ .m = -4, .n = 65 },  .{ .m = -12, .n = 73 }, .{ .m = -8, .n = 76 },  .{ .m = -7, .n = 80 },
        .{ .m = -9, .n = 88 },  .{ .m = -17, .n = 110 }, .{ .m = -11, .n = 97 }, .{ .m = -20, .n = 84 },
        .{ .m = -11, .n = 79 }, .{ .m = -6, .n = 73 },  .{ .m = -4, .n = 74 },  .{ .m = -13, .n = 86 },
        .{ .m = -13, .n = 96 }, .{ .m = -11, .n = 97 }, .{ .m = -19, .n = 117 }, .{ .m = -8, .n = 78 },
        .{ .m = -5, .n = 33 },  .{ .m = -4, .n = 48 },  .{ .m = -2, .n = 53 },  .{ .m = -3, .n = 62 },
        .{ .m = -13, .n = 71 }, .{ .m = -10, .n = 79 }, .{ .m = -12, .n = 86 }, .{ .m = -13, .n = 90 },
        .{ .m = -14, .n = 97 },
    };
    for (lvl_mn, 0..) |v, i| t[227 + i] = v;

    // 399..435: transform_size_8x8_flag (399..401), sig 8x8 (402..416), last 8x8 (417..425), level 8x8 (426..435)
    const ext8_mn = [_]MN{
        .{ .m = 31, .n = 21 },   .{ .m = 31, .n = 31 },   .{ .m = 25, .n = 50 },
        .{ .m = -17, .n = 120 }, .{ .m = -20, .n = 112 }, .{ .m = -18, .n = 114 }, .{ .m = -11, .n = 85 },
        .{ .m = -15, .n = 92 },  .{ .m = -14, .n = 89 },  .{ .m = -26, .n = 71 },  .{ .m = -15, .n = 81 },
        .{ .m = -14, .n = 80 },  .{ .m = 0, .n = 68 },    .{ .m = -14, .n = 70 },  .{ .m = -24, .n = 56 },
        .{ .m = -23, .n = 68 },  .{ .m = -24, .n = 50 },  .{ .m = -11, .n = 74 },  .{ .m = 23, .n = -13 },
        .{ .m = 26, .n = -13 },  .{ .m = 40, .n = -15 },  .{ .m = 49, .n = -14 },  .{ .m = 44, .n = 3 },
        .{ .m = 45, .n = 6 },    .{ .m = 44, .n = 34 },   .{ .m = 33, .n = 54 },   .{ .m = 19, .n = 82 },
        .{ .m = -3, .n = 75 },   .{ .m = -1, .n = 23 },   .{ .m = 1, .n = 34 },    .{ .m = 1, .n = 43 },
        .{ .m = 0, .n = 54 },    .{ .m = -2, .n = 55 },   .{ .m = 0, .n = 61 },    .{ .m = 1, .n = 64 },
        .{ .m = 0, .n = 68 },    .{ .m = -9, .n = 92 },
    };
    for (ext8_mn, 0..) |v, i| t[399 + i] = v;

    break :blk t;
};

/// ITU-T H.264 Table 9-43: ctxIdxInc for 8x8 significant_coeff_flag (frame).
pub const SIG_8X8_CTX_INC = [63]u8{
    0,  1,  2,  3,  4,  5,  5,  4,  4,  3,  3,  4,  4,  4,  5,  5,
    4,  4,  4,  4,  3,  3,  6,  7,  7,  7,  8,  9,  10, 9,  8,  7,
    7,  6,  11, 12, 13, 11, 6,  7,  8,  9,  14, 10, 9,  8,  6,  11,
    12, 13, 11, 6,  9,  14, 10, 9,  11, 12, 13, 11, 14, 10, 12,
};

/// ITU-T H.264 Table 9-43: ctxIdxInc for 8x8 last_significant_coeff_flag (frame).
pub const LAST_8X8_CTX_INC = [63]u8{
    0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
    3, 3, 3, 3, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 4,
    5, 5, 5, 5, 6, 6, 6, 6, 7, 7, 7, 7, 8, 8, 8,
};

pub const CabacDecoder = struct {
    data: []const u8,
    byte_pos: usize,
    bit_buf: u8 = 0,
    bits_left: u4 = 0,
    cod_range: u32 = 510,
    cod_offset: u32 = 0,
    p_state: [460]u8 = @splat(0),
    val_mps: [460]u1 = @splat(0),

    pub fn init(rbsp: []const u8, start_byte: usize, slice_qp: i32) !CabacDecoder {
        var dec = CabacDecoder{
            .data = rbsp,
            .byte_pos = start_byte,
        };
        const qp = std.math.clamp(slice_qp, 0, 51);
        for (0..460) |i| {
            const m: i32 = CTX_INIT_I[i].m;
            const n: i32 = CTX_INIT_I[i].n;
            const pre = std.math.clamp(((m * qp) >> 4) + n, 1, 126);
            if (pre <= 63) {
                dec.p_state[i] = @intCast(63 - pre);
                dec.val_mps[i] = 0;
            } else {
                dec.p_state[i] = @intCast(pre - 64);
                dec.val_mps[i] = 1;
            }
        }
        // Read initial 9 bits into codIOffset (ITU-T H.264 §9.3.1.2)
        dec.cod_range = 510;
        dec.cod_offset = 0;
        for (0..9) |_| {
            dec.cod_offset = (dec.cod_offset << 1) | dec.readRawBit();
        }
        return dec;
    }

    inline fn readRawBit(self: *CabacDecoder) u32 {
        if (self.bits_left == 0) {
            if (self.byte_pos < self.data.len) {
                self.bit_buf = self.data[self.byte_pos];
                self.byte_pos += 1;
            } else {
                self.bit_buf = 0;
            }
            self.bits_left = 8;
        }
        self.bits_left -= 1;
        return (self.bit_buf >> @intCast(self.bits_left)) & 1;
    }

    inline fn renorm(self: *CabacDecoder) void {
        while (self.cod_range < 256) {
            self.cod_range <<= 1;
            self.cod_offset = (self.cod_offset << 1) | self.readRawBit();
        }
    }

    pub fn decodeDecision(self: *CabacDecoder, ctx_idx: usize) u1 {
        const q_range_idx: usize = (self.cod_range >> 6) & 3;
        const state = self.p_state[ctx_idx];
        const range_lps: u32 = RANGE_TAB_LPS[state][q_range_idx];
        self.cod_range -= range_lps;

        var bin: u1 = undefined;
        if (self.cod_offset >= self.cod_range) {
            // LPS
            bin = 1 - self.val_mps[ctx_idx];
            self.cod_offset -= self.cod_range;
            self.cod_range = range_lps;
            if (state == 0) self.val_mps[ctx_idx] = 1 - self.val_mps[ctx_idx];
            self.p_state[ctx_idx] = TRANS_IDX_LPS[state];
        } else {
            // MPS
            bin = self.val_mps[ctx_idx];
            self.p_state[ctx_idx] = TRANS_IDX_MPS[state];
        }
        self.renorm();
        return bin;
    }

    pub fn decodeBypass(self: *CabacDecoder) u1 {
        self.cod_offset = (self.cod_offset << 1) | self.readRawBit();
        if (self.cod_offset >= self.cod_range) {
            self.cod_offset -= self.cod_range;
            return 1;
        }
        return 0;
    }

    pub fn decodeTerminate(self: *CabacDecoder) u1 {
        self.cod_range -= 2;
        if (self.cod_offset >= self.cod_range) {
            return 1;
        }
        self.renorm();
        return 0;
    }

    /// Re-initializes the arithmetic engine after an I_PCM macroblock (ITU-T H.264 §9.3.1.2).
    pub fn restartAtByte(self: *CabacDecoder, byte_pos: usize) void {
        self.byte_pos = byte_pos;
        self.bit_buf = 0;
        self.bits_left = 0;
        self.cod_range = 510;
        self.cod_offset = 0;
        for (0..9) |_| {
            self.cod_offset = (self.cod_offset << 1) | self.readRawBit();
        }
    }

    /// Current byte position aligned for I_PCM raw sample read (accounts for 9-bit lookahead).
    pub fn pcmBytePos(self: *const CabacDecoder) usize {
        // After decodeTerminate()==1, the stream is byte-aligned to the byte following the terminate bit.
        // We consumed 9 bits upfront + renorm bits; the remaining unconsumed bits in bit_buf are `bits_left`,
        // and the lookahead holds 9 bits, so the next aligned byte is:
        const total_bits_read = self.byte_pos * 8 - self.bits_left;
        // Subtract 7..9 lookahead bits (specifically 7 bits remain after byte alignment of terminate).
        const aligned_bytes = (total_bits_read - 7) / 8;
        return aligned_bytes;
    }

    /// Decodes I-slice mb_type (0 = I_NxN, 1..24 = I_16x16_*, 25 = I_PCM).
    pub fn decodeMbTypeI(self: *CabacDecoder, left_not_inxn: bool, top_not_inxn: bool) u8 {
        const inc: usize = @as(usize, @intFromBool(left_not_inxn)) + @as(usize, @intFromBool(top_not_inxn));
        if (self.decodeDecision(3 + inc) == 0) return 0; // I_NxN
        if (self.decodeTerminate() == 1) return 25; // I_PCM

        var mb_type: u8 = 1;
        if (self.decodeDecision(6) == 1) mb_type += 12; // cbp_luma == 15
        if (self.decodeDecision(7) == 1) {
            mb_type += 4;
            if (self.decodeDecision(8) == 1) mb_type += 4; // cbp_chroma == 2
        }
        if (self.decodeDecision(9) == 1) mb_type += 2;
        if (self.decodeDecision(10) == 1) mb_type += 1;
        return mb_type;
    }

    pub fn decodeTransform8x8Flag(self: *CabacDecoder, left_8x8: bool, top_8x8: bool) bool {
        const inc: usize = @as(usize, @intFromBool(left_8x8)) + @as(usize, @intFromBool(top_8x8));
        return self.decodeDecision(399 + inc) == 1;
    }

    pub fn decodeIntraPredMode(self: *CabacDecoder, predicted_mode: u8) u8 {
        if (self.decodeDecision(68) == 1) return predicted_mode;
        const b0: u8 = self.decodeDecision(69);
        const b1: u8 = self.decodeDecision(69);
        const b2: u8 = self.decodeDecision(69);
        const rem: u8 = b0 | (b1 << 1) | (b2 << 2);
        return if (rem < predicted_mode) rem else rem + 1;
    }

    pub fn decodeIntraChromaPredMode(self: *CabacDecoder, left_nonzero: bool, top_nonzero: bool) u8 {
        const inc: usize = @as(usize, @intFromBool(left_nonzero)) + @as(usize, @intFromBool(top_nonzero));
        if (self.decodeDecision(64 + inc) == 0) return 0;
        if (self.decodeDecision(67) == 0) return 1;
        if (self.decodeDecision(67) == 0) return 2;
        return 3;
    }

    pub fn decodeMbQpDelta(self: *CabacDecoder, prev_nonzero: bool) i32 {
        var ctx: usize = if (prev_nonzero) 61 else 60;
        if (self.decodeDecision(ctx) == 0) return 0;
        var val: u32 = 1;
        ctx = 62;
        while (self.decodeDecision(ctx) == 1) {
            val += 1;
            ctx = 63;
            if (val > 104) break;
        }
        const mag: i32 = @intCast((val + 1) >> 1);
        return if ((val & 1) == 1) mag else -mag;
    }

    /// Decodes a CABAC residual block into `out_scan[0..max_coeff]` (cat: 0=LumaDC, 1=LumaAC, 2=Luma4x4, 3=ChromaDC, 4=ChromaAC, 5=Luma8x8).
    /// Returns true if any non-zero coefficient was decoded.
    pub fn decodeResidualBlock(
        self: *CabacDecoder,
        cat: u8,
        out_scan: []i32,
        max_coeff: usize,
        cbf_left: bool,
        cbf_top: bool,
    ) bool {
        @memset(out_scan[0..max_coeff], 0);

        if (cat != 5) {
            const cbf_ctx: usize = 85 + @as(usize, cat) * 4 + @as(usize, @intFromBool(cbf_left)) + 2 * @as(usize, @intFromBool(cbf_top));
            if (self.decodeDecision(cbf_ctx) == 0) return false;
        }

        const sig_base: usize = switch (cat) {
            0 => 105,
            1 => 120,
            2 => 134,
            3 => 149,
            4 => 152,
            5 => 402,
            else => unreachable,
        };
        const last_base: usize = switch (cat) {
            0 => 166,
            1 => 181,
            2 => 195,
            3 => 210,
            4 => 213,
            5 => 417,
            else => unreachable,
        };
        const lvl_base: usize = switch (cat) {
            0 => 227,
            1 => 237,
            2 => 247,
            3 => 257,
            4 => 266,
            5 => 426,
            else => unreachable,
        };

        var sig_pos: [64]u8 = undefined;
        var sig_count: usize = 0;

        var i: usize = 0;
        while (i < max_coeff - 1) : (i += 1) {
            const sig_inc: usize = if (cat == 5) SIG_8X8_CTX_INC[i] else i;
            if (self.decodeDecision(sig_base + sig_inc) == 1) {
                sig_pos[sig_count] = @intCast(i);
                sig_count += 1;
                const last_inc: usize = if (cat == 5) LAST_8X8_CTX_INC[i] else i;
                if (self.decodeDecision(last_base + last_inc) == 1) break;
            }
        }
        if (i == max_coeff - 1) {
            sig_pos[sig_count] = @intCast(max_coeff - 1);
            sig_count += 1;
        }

        var num_dec_abs_eq1: usize = 0;
        var num_dec_abs_gt1: usize = 0;
        const max_gt1_inc: usize = if (cat == 3) 3 else 4;

        var k: usize = sig_count;
        while (k > 0) {
            k -= 1;
            const ctx1_inc: usize = if (num_dec_abs_gt1 != 0) 0 else @min(4, 1 + num_dec_abs_eq1);
            var abs_level: i32 = 1;
            if (self.decodeDecision(lvl_base + ctx1_inc) == 1) {
                const ctx2_inc: usize = 5 + @min(max_gt1_inc, num_dec_abs_gt1);
                var prefix: u32 = 1;
                while (prefix < 14 and self.decodeDecision(lvl_base + ctx2_inc) == 1) {
                    prefix += 1;
                }
                var suffix: u32 = 0;
                if (prefix == 14) {
                    // UEG0 bypass suffix (ITU-T H.264 §9.3.2.3)
                    var exp_k: u5 = 0;
                    while (self.decodeBypass() == 1) {
                        suffix += @as(u32, 1) << exp_k;
                        exp_k += 1;
                        if (exp_k >= 20) break;
                    }
                    var bits_val: u32 = 0;
                    var b: u5 = exp_k;
                    while (b > 0) {
                        b -= 1;
                        bits_val = (bits_val << 1) | self.decodeBypass();
                    }
                    suffix += bits_val;
                }
                abs_level = @intCast(1 + prefix + suffix);
                num_dec_abs_gt1 += 1;
            } else {
                num_dec_abs_eq1 += 1;
            }
            const sign = self.decodeBypass();
            out_scan[sig_pos[k]] = if (sign == 1) -abs_level else abs_level;
        }

        return sig_count > 0;
    }
};
