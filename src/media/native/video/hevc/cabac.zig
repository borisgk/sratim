const std = @import("std");
const common = @import("../common.zig");

const RANGE_TAB_LPS = common.RANGE_TAB_LPS;
const TRANS_IDX_LPS = common.TRANS_IDX_LPS;
const TRANS_IDX_MPS = common.TRANS_IDX_MPS;

/// Context offsets for HEVC I-slice CABAC syntax elements.
pub const CTX_SAO_MERGE: usize = 0; // 1
pub const CTX_SAO_TYPE: usize = 1; // 1
pub const CTX_SPLIT_CU: usize = 2; // 3
pub const CTX_TRANSQUANT_BYPASS: usize = 5; // 1
pub const CTX_CU_QP_DELTA: usize = 6; // 3
pub const CTX_PART_MODE: usize = 9; // 1 (I-slice uses only bin 0)
pub const CTX_PREV_INTRA_LUMA: usize = 10; // 1
pub const CTX_INTRA_CHROMA: usize = 11; // 2 (bin 0 uses 11, bypass for rest)
pub const CTX_SPLIT_TRANSFORM: usize = 13; // 3
pub const CTX_CBF_LUMA: usize = 16; // 2
pub const CTX_CBF_CB_CR: usize = 18; // 5
pub const CTX_TRANSFORM_SKIP: usize = 23; // 2 (0=luma, 1=chroma)
pub const CTX_LAST_SIG_X: usize = 25; // 18
pub const CTX_LAST_SIG_Y: usize = 43; // 18
pub const CTX_SIG_CG: usize = 61; // 4
pub const CTX_SIG_COEFF: usize = 65; // 44
pub const CTX_GT1: usize = 109; // 24
pub const CTX_GT2: usize = 133; // 6
pub const NUM_CTX: usize = 139;

/// Exact ITU-T H.265 Table 9-4..9-36 `initValue` for I-slices (initType = 0).
const INIT_VALUES_I = [NUM_CTX]u8{
    // sao_merge_flag (0)
    153,
    // sao_type_idx (1)
    200,
    // split_cu_flag (2..4)
    139, 141, 157,
    // cu_transquant_bypass_flag (5)
    154,
    // cu_qp_delta_abs (6..8)
    154, 154, 154,
    // part_mode (9)
    184,
    // prev_intra_luma_pred_flag (10)
    184,
    // intra_chroma_pred_mode (11..12)
    63, 139,
    // split_transform_flag (13..15)
    153, 138, 138,
    // cbf_luma (16..17)
    111, 141,
    // cbf_cb / cbf_cr (18..22)
    94, 138, 182, 154, 154,
    // transform_skip_flag (23..24)
    139, 139,
    // last_sig_coeff_x_prefix (25..42)
    110, 110, 124, 125, 140, 153, 125, 127, 140, 109, 111, 143, 127, 111, 79, 108, 123, 63,
    // last_sig_coeff_y_prefix (43..60)
    110, 110, 124, 125, 140, 153, 125, 127, 140, 109, 111, 143, 127, 111, 79, 108, 123, 63,
    // coded_sub_block_flag (61..64)
    91, 171, 134, 141,
    // sig_coeff_flag (65..108)
    111, 111, 125, 110, 110, 94,  124, 108, 124, 107, 125, 141, 179, 153,
    125, 107, 125, 141, 179, 153, 125, 107, 125, 141, 179, 153, 125, 140,
    139, 182, 182, 152, 136, 152, 136, 153, 136, 139, 111, 136, 139, 111,
    141, 111,
    // coeff_abs_level_greater1_flag (109..132)
    140, 92,  137, 138, 140, 152, 138, 139, 153, 74,  149, 92,  139, 107,
    122, 152, 140, 179, 166, 182, 140, 227, 122, 197,
    // coeff_abs_level_greater2_flag (133..138)
    138, 153, 136, 167, 152, 152,
};

pub const CabacStateSnapshot = struct {
    p_state: [NUM_CTX]u8,
    val_mps: [NUM_CTX]u1,
};

pub const HevcCabac = struct {
    data: []const u8,
    byte_pos: usize,
    bit_buf: u8 = 0,
    bits_left: u4 = 0,
    ivl_curr_range: u32 = 510,
    ivl_offset: u32 = 0,
    p_state: [NUM_CTX]u8 = @splat(0),
    val_mps: [NUM_CTX]u1 = @splat(0),

    pub fn init(rbsp: []const u8, start_byte: usize, slice_qp: i32) HevcCabac {
        var dec = HevcCabac{
            .data = rbsp,
            .byte_pos = start_byte,
        };
        dec.initContexts(slice_qp);
        dec.resetEngineAtByte(start_byte);
        return dec;
    }

    pub fn initContexts(self: *HevcCabac, slice_qp: i32) void {
        const qp = std.math.clamp(slice_qp, 0, 51);
        for (0..NUM_CTX) |i| {
            const iv: i32 = INIT_VALUES_I[i];
            const slope: i32 = (iv >> 4) * 5 - 45;
            const offset: i32 = ((iv & 15) << 3) - 16;
            const pre = std.math.clamp(((slope * qp) >> 4) + offset, 1, 126);
            if (pre <= 63) {
                self.p_state[i] = @intCast(63 - pre);
                self.val_mps[i] = 0;
            } else {
                self.p_state[i] = @intCast(pre - 64);
                self.val_mps[i] = 1;
            }
        }
    }

    pub fn saveState(self: *const HevcCabac) CabacStateSnapshot {
        return .{ .p_state = self.p_state, .val_mps = self.val_mps };
    }

    pub fn restoreState(self: *HevcCabac, snap: CabacStateSnapshot) void {
        self.p_state = snap.p_state;
        self.val_mps = snap.val_mps;
    }

    pub fn resetEngineAtByte(self: *HevcCabac, byte_pos: usize) void {
        self.byte_pos = byte_pos;
        self.bit_buf = 0;
        self.bits_left = 0;
        self.ivl_curr_range = 510;
        self.ivl_offset = 0;
        for (0..9) |_| {
            self.ivl_offset = (self.ivl_offset << 1) | self.readRawBit();
        }
    }

    /// Byte-aligned position immediately after `decodeTerminate() == 1` (for tiles/WPP/PCM).
    pub fn alignedBytePosAfterTerminate(self: *const HevcCabac) usize {
        const total_bits_read = self.byte_pos * 8 - self.bits_left;
        // ivl_offset holds 9 bits: 7 flush bits + 1 low bit + 1 stop bit ending at total_bits_read.
        // Round up to the next byte boundary (equals self.byte_pos for bits_left in 0..7, including a lone 0x80 stop byte).
        return (total_bits_read + 7) >> 3;
    }

    inline fn readRawBit(self: *HevcCabac) u32 {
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

    inline fn renorm(self: *HevcCabac) void {
        while (self.ivl_curr_range < 256) {
            self.ivl_curr_range <<= 1;
            self.ivl_offset = (self.ivl_offset << 1) | self.readRawBit();
        }
    }

    pub fn decodeDecision(self: *HevcCabac, ctx_idx: usize) u1 {
        const q_range_idx: usize = (self.ivl_curr_range >> 6) & 3;
        const state = self.p_state[ctx_idx];
        const range_lps: u32 = RANGE_TAB_LPS[state][q_range_idx];
        self.ivl_curr_range -= range_lps;

        var bin: u1 = undefined;
        if (self.ivl_offset >= self.ivl_curr_range) {
            bin = 1 - self.val_mps[ctx_idx];
            self.ivl_offset -= self.ivl_curr_range;
            self.ivl_curr_range = range_lps;
            if (state == 0) self.val_mps[ctx_idx] = 1 - self.val_mps[ctx_idx];
            self.p_state[ctx_idx] = TRANS_IDX_LPS[state];
        } else {
            bin = self.val_mps[ctx_idx];
            self.p_state[ctx_idx] = TRANS_IDX_MPS[state];
        }
        self.renorm();
        return bin;
    }

    pub fn decodeBypass(self: *HevcCabac) u1 {
        self.ivl_offset = (self.ivl_offset << 1) | self.readRawBit();
        if (self.ivl_offset >= self.ivl_curr_range) {
            self.ivl_offset -= self.ivl_curr_range;
            return 1;
        }
        return 0;
    }

    pub fn decodeBypassBits(self: *HevcCabac, n: u5) u32 {
        var v: u32 = 0;
        for (0..n) |_| {
            v = (v << 1) | self.decodeBypass();
        }
        return v;
    }

    pub fn decodeTerminate(self: *HevcCabac) u1 {
        self.ivl_curr_range -= 2;
        if (self.ivl_offset >= self.ivl_curr_range) {
            return 1;
        }
        self.renorm();
        return 0;
    }

    /// Truncated unary bypass (for SAO offset abs).
    pub fn decodeBypassTU(self: *HevcCabac, c_max: u32) u32 {
        var v: u32 = 0;
        while (v < c_max and self.decodeBypass() == 1) : (v += 1) {}
        return v;
    }

    /// Decodes `cu_qp_delta_abs` + `cu_qp_delta_sign_flag` (ITU-T H.265 §9.3.3.9).
    pub fn decodeCuQpDelta(self: *HevcCabac) i32 {
        var prefix: u32 = 0;
        if (self.decodeDecision(CTX_CU_QP_DELTA + 0) == 1) {
            prefix = 1;
            while (prefix < 5 and self.decodeDecision(CTX_CU_QP_DELTA + 1) == 1) {
                prefix += 1;
            }
        }
        if (prefix == 0) return 0;

        var abs_val: u32 = prefix;
        if (prefix >= 5) {
            // EG0 bypass suffix
            var k: u5 = 0;
            while (self.decodeBypass() == 1) {
                abs_val += @as(u32, 1) << k;
                k += 1;
                if (k >= 16) break;
            }
            if (k > 0) abs_val += self.decodeBypassBits(k);
        }
        const sign = self.decodeBypass();
        return if (sign == 1) -@as(i32, @intCast(abs_val)) else @as(i32, @intCast(abs_val));
    }

    /// Decodes `last_sig_coeff_x/y_prefix` (ITU-T H.265 §9.3.3.10).
    pub fn decodeLastSigPrefix(self: *HevcCabac, is_y: bool, log2_tb_size: u5, c_idx: u8) usize {
        const ctx_base: usize = if (is_y) CTX_LAST_SIG_Y else CTX_LAST_SIG_X;
        const ctx_offset: usize = if (c_idx == 0)
            @as(usize, 3) * (log2_tb_size - 2) + ((log2_tb_size - 1) >> 2)
        else
            15;
        const ctx_shift: u5 = if (c_idx == 0) (log2_tb_size + 1) >> 2 else log2_tb_size - 2;
        const c_max: usize = (@as(usize, log2_tb_size) << 1) - 1;

        var prefix: usize = 0;
        while (prefix < c_max) : (prefix += 1) {
            const ctx_idx = ctx_base + ctx_offset + (prefix >> ctx_shift);
            if (self.decodeDecision(ctx_idx) == 0) break;
        }
        return prefix;
    }

    /// Decodes optional `last_sig_coeff_x/y_suffix` given its decoded prefix.
    pub fn decodeLastSigSuffix(self: *HevcCabac, prefix: usize) usize {
        if (prefix < 4) return prefix;
        const suffix_bits: u5 = @intCast((prefix - 2) >> 1);
        const suffix = self.decodeBypassBits(suffix_bits);
        return ((2 + (prefix & 1)) << suffix_bits) + suffix;
    }

    /// Decodes `coeff_abs_level_remaining` using Golomb-Rice + Exp-Golomb bypass (ITU-T H.265 §9.3.3.11).
    pub fn decodeCoeffAbsLevelRemaining(self: *HevcCabac, rice_param: u5) u32 {
        var prefix: u32 = 0;
        while (self.decodeBypass() == 1) {
            prefix += 1;
            if (prefix >= 28) break;
        }
        if (prefix <= 3) {
            const suffix = if (rice_param > 0) self.decodeBypassBits(rice_param) else 0;
            return (prefix << rice_param) + suffix;
        } else {
            const eg_bits: u5 = @intCast(prefix - 3 + rice_param);
            const suffix = self.decodeBypassBits(eg_bits);
            return (((@as(u32, 1) << @intCast(prefix - 3)) + 2) << rice_param) + suffix;
        }
    }
};

test "HevcCabac alignedBytePosAfterTerminate handles all 8 bit alignments including 0x80" {
    const dummy: [16]u8 = @splat(0);
    var bits_left: u4 = 0;
    while (bits_left < 8) : (bits_left += 1) {
        const cabac = HevcCabac{
            .data = &dummy,
            .byte_pos = 10,
            .bits_left = bits_left,
        };
        try std.testing.expectEqual(@as(usize, 10), cabac.alignedBytePosAfterTerminate());
    }
}
