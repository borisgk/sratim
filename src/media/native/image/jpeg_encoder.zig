const std = @import("std");
const yuv = @import("../video/yuv.zig");
const dsp = @import("../audio/dsp.zig");
const RgbImage = yuv.RgbImage;

// Standard ITU-T T.81 Annex K luminance & chrominance quantization tables (zigzag order)
const STD_LUMA_QUANT = [64]u8{
    16, 11, 10, 16, 24,  40,  51,  61,
    12, 12, 14, 19, 26,  58,  60,  55,
    14, 13, 16, 24, 40,  57,  69,  56,
    14, 17, 22, 29, 51,  87,  80,  62,
    18, 22, 37, 56, 68,  109, 103, 77,
    24, 35, 55, 64, 81,  104, 113, 92,
    49, 64, 78, 87, 103, 121, 120, 101,
    72, 92, 95, 98, 112, 100, 103, 99,
};

const STD_CHROMA_QUANT = [64]u8{
    17, 18, 24, 47, 99, 99, 99, 99,
    18, 21, 26, 66, 99, 99, 99, 99,
    24, 26, 56, 99, 99, 99, 99, 99,
    47, 66, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
};

const ZIGZAG = [64]u8{
    0,  1,  8,  16, 9,  2,  3,  10,
    17, 24, 32, 25, 18, 11, 4,  5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
};

// Transposed zigzag index map for reading from transposed 2D DCT output directly.
const ZIGZAG_T: [64]u8 = blk: {
    var zt: [64]u8 = undefined;
    for (0..64) |i| {
        const idx = ZIGZAG[i];
        zt[i] = ((idx & 7) << 3) | (idx >> 3);
    }
    break :blk zt;
};

// Standard ITU-T T.81 Annex K Huffman specifications
const DC_LUMA_BITS = [16]u8{ 0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0 };
const DC_LUMA_VALS = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 };

const DC_CHROMA_BITS = [16]u8{ 0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0 };
const DC_CHROMA_VALS = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 };

const AC_LUMA_BITS = [16]u8{ 0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125 };
const AC_LUMA_VALS = [_]u8{
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
    0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0,
    0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28,
    0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
    0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
    0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
    0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7,
    0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5,
    0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
    0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
    0xf9, 0xfa,
};

const AC_CHROMA_BITS = [16]u8{ 0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119 };
const AC_CHROMA_VALS = [_]u8{
    0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71,
    0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0,
    0x15, 0x62, 0x72, 0xd1, 0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26,
    0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
    0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68,
    0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
    0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5,
    0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
    0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
    0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
    0xf9, 0xfa,
};

const HuffCode = struct {
    code: u16 = 0,
    len: u5 = 0,
};

fn buildHuffTable(comptime bits: [16]u8, comptime vals: []const u8) [256]HuffCode {
    @setEvalBranchQuota(10000);
    var table: [256]HuffCode = @splat(.{});
    var code: u16 = 0;
    var val_idx: usize = 0;
    for (0..16) |len_idx| {
        const count = bits[len_idx];
        const bit_len: u5 = @intCast(len_idx + 1);
        for (0..count) |_| {
            table[vals[val_idx]] = .{ .code = code, .len = bit_len };
            val_idx += 1;
            code += 1;
        }
        code <<= 1;
    }
    return table;
}

const DC_LUMA_TBL = buildHuffTable(DC_LUMA_BITS, &DC_LUMA_VALS);
const DC_CHROMA_TBL = buildHuffTable(DC_CHROMA_BITS, &DC_CHROMA_VALS);
const AC_LUMA_TBL = buildHuffTable(AC_LUMA_BITS, &AC_LUMA_VALS);
const AC_CHROMA_TBL = buildHuffTable(AC_CHROMA_BITS, &AC_CHROMA_VALS);

// Precomputed 8x8 DCT basis matrix: cos((2x + 1) * u * pi / 16) * alpha(u)
const DCT_COS: [8][8]f32 = blk: {
    @setEvalBranchQuota(10000);
    var m: [8][8]f32 = undefined;
    for (0..8) |u| {
        const alpha: f32 = if (u == 0) 0.35355339059327373 else 0.5;
        for (0..8) |x| {
            const angle = @as(f64, @floatFromInt((2 * x + 1) * u)) * std.math.pi / 16.0;
            m[u][x] = alpha * @as(f32, @floatCast(@cos(angle)));
        }
    }
    break :blk m;
};

const JpegBitWriter = struct {
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    bit_buf: u64 = 0,
    bit_cnt: u6 = 0,

    fn putBits(self: *JpegBitWriter, code: u32, len: u6) !void {
        if (len == 0) return;
        const masked: u64 = @as(u64, code) & ((@as(u64, 1) << len) - 1);
        self.bit_buf = (self.bit_buf << len) | masked;
        var total: usize = @as(usize, self.bit_cnt) + @as(usize, len);
        while (total >= 8) {
            total -= 8;
            const byte: u8 = @intCast((self.bit_buf >> @intCast(total)) & 0xFF);
            try self.out.append(self.allocator, byte);
            if (byte == 0xFF) {
                try self.out.append(self.allocator, 0x00); // JPEG byte stuffing
            }
        }
        self.bit_cnt = @intCast(total);
        if (self.bit_cnt == 0) {
            self.bit_buf = 0;
        } else {
            self.bit_buf &= (@as(u64, 1) << self.bit_cnt) - 1;
        }
    }

    fn flush(self: *JpegBitWriter) !void {
        if (self.bit_cnt > 0) {
            const pad: u6 = @intCast(8 - @as(usize, self.bit_cnt));
            try self.putBits(@intCast((@as(u64, 1) << pad) - 1), pad);
        }
    }
};

fn scaleQuantTable(base: [64]u8, quality: u8) [64]u8 {
    const q = std.math.clamp(quality, 1, 100);
    const scale: u32 = if (q < 50) 5000 / @as(u32, q) else 200 - 2 * @as(u32, q);
    var out: [64]u8 = undefined;
    for (0..64) |i| {
        const val = (@as(u32, base[i]) * scale + 50) / 100;
        out[i] = @intCast(std.math.clamp(val, 1, 255));
    }
    return out;
}

const Vec8f = @Vector(8, f32);

/// Vectorized 8-point orthonormal 1D DCT-II butterfly applied simultaneously across 8 columns.
inline fn fdct8ColVec(rows: [8]Vec8f) [8]Vec8f {
    const s0 = rows[0] + rows[7];
    const s1 = rows[1] + rows[6];
    const s2 = rows[2] + rows[5];
    const s3 = rows[3] + rows[4];
    const s4 = rows[3] - rows[4];
    const s5 = rows[2] - rows[5];
    const s6 = rows[1] - rows[6];
    const s7 = rows[0] - rows[7];

    const e0 = s0 + s3;
    const e1 = s1 + s2;
    const e2 = s1 - s2;
    const e3 = s0 - s3;

    const c0: Vec8f = @splat(0.35355339059327373);
    const e_c2: Vec8f = @splat(0.46193976625564337);
    const e_c6: Vec8f = @splat(0.19134171618254492);
    const o_c1: Vec8f = @splat(0.49039264020161522);
    const o_c3: Vec8f = @splat(0.41573480615127262);
    const o_c5: Vec8f = @splat(0.27778511650980114);
    const o_c7: Vec8f = @splat(0.09754516100806417);

    var out: [8]Vec8f = undefined;
    out[0] = (e0 + e1) * c0;
    out[4] = (e0 - e1) * c0;
    out[2] = dsp.mulAdd(Vec8f, e3, e_c2, e2 * e_c6);
    out[6] = dsp.mulAdd(Vec8f, e3, e_c6, -e2 * e_c2);

    out[1] = dsp.mulAdd(Vec8f, s7, o_c1, dsp.mulAdd(Vec8f, s6, o_c3, dsp.mulAdd(Vec8f, s5, o_c5, s4 * o_c7)));
    out[3] = dsp.mulAdd(Vec8f, s7, o_c3, dsp.mulAdd(Vec8f, s6, -o_c7, dsp.mulAdd(Vec8f, s5, -o_c1, -s4 * o_c5)));
    out[5] = dsp.mulAdd(Vec8f, s7, o_c5, dsp.mulAdd(Vec8f, s6, -o_c1, dsp.mulAdd(Vec8f, s5, o_c7, s4 * o_c3)));
    out[7] = dsp.mulAdd(Vec8f, s7, o_c7, dsp.mulAdd(Vec8f, s6, -o_c5, dsp.mulAdd(Vec8f, s5, o_c3, -s4 * o_c1)));
    return out;
}

/// Computes the transposed 2D 8x8 FDCT (`out[u * 8 + v] = dct[v * 8 + u]`), avoiding a second transpose.
fn fdct8x8Transposed(block: *const [64]f32) [64]f32 {
    var rows: [8]Vec8f = undefined;
    inline for (0..8) |r| {
        rows[r] = block[r * 8 ..][0..8].*;
    }
    const pass1 = fdct8ColVec(rows);

    var p1_arr: [8][8]f32 = undefined;
    inline for (0..8) |r| {
        p1_arr[r] = pass1[r];
    }
    var cols: [8]Vec8f = undefined;
    inline for (0..8) |c| {
        var col: [8]f32 = undefined;
        inline for (0..8) |r| {
            col[r] = p1_arr[r][c];
        }
        cols[c] = col;
    }
    const pass2 = fdct8ColVec(cols);

    var out: [64]f32 = undefined;
    inline for (0..8) |u| {
        out[u * 8 ..][0..8].* = pass2[u];
    }
    return out;
}

fn fdct8x8(block: *const [64]f32) [64]f32 {
    const t = fdct8x8Transposed(block);
    var out: [64]f32 = undefined;
    for (0..8) |v| {
        for (0..8) |u| {
            out[v * 8 + u] = t[u * 8 + v];
        }
    }
    return out;
}

fn categoryAndBits(val: i32) struct { cat: u8, bits: u32 } {
    if (val == 0) return .{ .cat = 0, .bits = 0 };
    const abs_v: u32 = @intCast(@abs(val));
    const cat: u8 = @intCast(std.math.log2_int(u32, abs_v) + 1);
    const bits: u32 = if (val > 0) abs_v else (@as(u32, 1) << @intCast(cat)) - 1 - abs_v;
    return .{ .cat = cat, .bits = bits };
}

fn encodeBlock(
    bw: *JpegBitWriter,
    block: *const [64]f32,
    inv_quant_zz: *const [64]f32,
    dc_tbl: *const [256]HuffCode,
    ac_tbl: *const [256]HuffCode,
    prev_dc: *i32,
) !void {
    const dct_t = fdct8x8Transposed(block);
    var zz: [64]i32 = undefined;
    for (0..64) |i| {
        zz[i] = @intFromFloat(@round(dct_t[ZIGZAG_T[i]] * inv_quant_zz[i]));
    }

    // DC coefficient (differential)
    const dc_diff = zz[0] - prev_dc.*;
    prev_dc.* = zz[0];
    const dc_cb = categoryAndBits(dc_diff);
    const dc_h = dc_tbl[dc_cb.cat];
    try bw.putBits(dc_h.code, dc_h.len);
    if (dc_cb.cat > 0) {
        try bw.putBits(dc_cb.bits, @intCast(dc_cb.cat));
    }

    // AC coefficients (run-length encoded)
    var last_nz: usize = 63;
    while (last_nz > 0 and zz[last_nz] == 0) : (last_nz -= 1) {}
    if (last_nz == 0) {
        const eob = ac_tbl[0x00];
        try bw.putBits(eob.code, eob.len);
        return;
    }

    var idx: usize = 1;
    while (idx <= last_nz) : (idx += 1) {
        var zero_run: usize = 0;
        while (idx <= last_nz and zz[idx] == 0) : (idx += 1) {
            zero_run += 1;
            if (zero_run == 16) {
                const zrl = ac_tbl[0xF0];
                try bw.putBits(zrl.code, zrl.len);
                zero_run = 0;
            }
        }
        const cb = categoryAndBits(zz[idx]);
        const sym: u8 = @intCast((zero_run << 4) | cb.cat);
        const ac_h = ac_tbl[sym];
        try bw.putBits(ac_h.code, ac_h.len);
        try bw.putBits(cb.bits, @intCast(cb.cat));
    }

    if (last_nz < 63) {
        const eob = ac_tbl[0x00];
        try bw.putBits(eob.code, eob.len);
    }
}

fn writeMarker(out: *std.ArrayList(u8), allocator: std.mem.Allocator, marker: u8) !void {
    try out.append(allocator, 0xFF);
    try out.append(allocator, marker);
}

fn writeU16Be(out: *std.ArrayList(u8), allocator: std.mem.Allocator, val: u16) !void {
    try out.append(allocator, @intCast((val >> 8) & 0xFF));
    try out.append(allocator, @intCast(val & 0xFF));
}

fn writeDht(out: *std.ArrayList(u8), allocator: std.mem.Allocator, tc_th: u8, bits: [16]u8, vals: []const u8) !void {
    try writeMarker(out, allocator, 0xC4);
    try writeU16Be(out, allocator, @intCast(2 + 1 + 16 + vals.len));
    try out.append(allocator, tc_th);
    try out.appendSlice(allocator, &bits);
    try out.appendSlice(allocator, vals);
}

/// Encodes an RGB24 image into a standard Baseline JFIF JPEG (4:2:0 chroma subsampling).
pub fn encodeBaselineJpeg(allocator: std.mem.Allocator, img: *const RgbImage, quality: u8) ![]u8 {
    if (img.width == 0 or img.height == 0 or img.width > 65535 or img.height > 65535) {
        return error.InvalidDimensions;
    }

    const luma_q = scaleQuantTable(STD_LUMA_QUANT, quality);
    const chroma_q = scaleQuantTable(STD_CHROMA_QUANT, quality);

    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, (img.width * img.height) / 4 + 4096);

    // SOI
    try writeMarker(&out, allocator, 0xD8);

    // APP0 (JFIF 1.01)
    try writeMarker(&out, allocator, 0xE0);
    try writeU16Be(&out, allocator, 16);
    try out.appendSlice(allocator, "JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00");

    // DQT (table 0 = luma, table 1 = chroma, in zigzag order)
    try writeMarker(&out, allocator, 0xDB);
    try writeU16Be(&out, allocator, 67);
    try out.append(allocator, 0x00);
    for (0..64) |i| try out.append(allocator, luma_q[ZIGZAG[i]]);

    try writeMarker(&out, allocator, 0xDB);
    try writeU16Be(&out, allocator, 67);
    try out.append(allocator, 0x01);
    for (0..64) |i| try out.append(allocator, chroma_q[ZIGZAG[i]]);

    // SOF0 (Baseline DCT, 8-bit, 3 components, 4:2:0)
    try writeMarker(&out, allocator, 0xC0);
    try writeU16Be(&out, allocator, 17);
    try out.append(allocator, 8);
    try writeU16Be(&out, allocator, @intCast(img.height));
    try writeU16Be(&out, allocator, @intCast(img.width));
    try out.append(allocator, 3);
    // Component 1: Y, 2x2 sampling, quant table 0
    try out.appendSlice(allocator, &[_]u8{ 1, 0x22, 0 });
    // Component 2: Cb, 1x1 sampling, quant table 1
    try out.appendSlice(allocator, &[_]u8{ 2, 0x11, 1 });
    // Component 3: Cr, 1x1 sampling, quant table 1
    try out.appendSlice(allocator, &[_]u8{ 3, 0x11, 1 });

    // DHT (DC0, AC0, DC1, AC1)
    try writeDht(&out, allocator, 0x00, DC_LUMA_BITS, &DC_LUMA_VALS);
    try writeDht(&out, allocator, 0x10, AC_LUMA_BITS, &AC_LUMA_VALS);
    try writeDht(&out, allocator, 0x01, DC_CHROMA_BITS, &DC_CHROMA_VALS);
    try writeDht(&out, allocator, 0x11, AC_CHROMA_BITS, &AC_CHROMA_VALS);

    // SOS
    try writeMarker(&out, allocator, 0xDA);
    try writeU16Be(&out, allocator, 12);
    try out.append(allocator, 3);
    try out.appendSlice(allocator, &[_]u8{ 1, 0x00, 2, 0x11, 3, 0x11, 0, 63, 0 });

    // Prepare zigzag-indexed reciprocal quant tables for encodeBlock
    var luma_inv_q_zz: [64]f32 = undefined;
    var chroma_inv_q_zz: [64]f32 = undefined;
    for (0..64) |i| {
        luma_inv_q_zz[i] = 1.0 / @as(f32, @floatFromInt(luma_q[ZIGZAG[i]]));
        chroma_inv_q_zz[i] = 1.0 / @as(f32, @floatFromInt(chroma_q[ZIGZAG[i]]));
    }

    var bw = JpegBitWriter{ .out = &out, .allocator = allocator };
    var prev_dc_y: i32 = 0;
    var prev_dc_cb: i32 = 0;
    var prev_dc_cr: i32 = 0;

    // Encode 16x16 MCUs (4 Y blocks + 1 Cb block + 1 Cr block)
    var mcu_y: usize = 0;
    while (mcu_y < img.height) : (mcu_y += 16) {
        const y_interior = mcu_y + 16 <= img.height;
        var mcu_x: usize = 0;
        while (mcu_x < img.width) : (mcu_x += 16) {
            var y_blocks: [4][64]f32 = undefined;
            var cb_block: [64]f32 = @splat(0.0);
            var cr_block: [64]f32 = @splat(0.0);

            if (y_interior and mcu_x + 16 <= img.width) {
                for (0..16) |dy| {
                    const row_off = (mcu_y + dy) * img.width * 3 + mcu_x * 3;
                    const y_blk_base = (dy >> 3) << 1;
                    const y_row_off = (dy & 7) * 8;
                    const c_row_off = (dy >> 1) * 8;
                    for (0..16) |dx| {
                        const px = row_off + dx * 3;
                        const r: f32 = @floatFromInt(img.pixels[px + 0]);
                        const g: f32 = @floatFromInt(img.pixels[px + 1]);
                        const b: f32 = @floatFromInt(img.pixels[px + 2]);

                        const y_val = 0.299 * r + 0.587 * g + 0.114 * b - 128.0;
                        const cb_val = -0.168736 * r - 0.331264 * g + 0.5 * b;
                        const cr_val = 0.5 * r - 0.418688 * g - 0.081312 * b;

                        y_blocks[y_blk_base | (dx >> 3)][y_row_off + (dx & 7)] = y_val;

                        const c_idx = c_row_off + (dx >> 1);
                        cb_block[c_idx] += cb_val * 0.25;
                        cr_block[c_idx] += cr_val * 0.25;
                    }
                }
            } else {
                for (0..16) |dy| {
                    const sy = @min(img.height - 1, mcu_y + dy);
                    const row_off = sy * img.width * 3;
                    for (0..16) |dx| {
                        const sx = @min(img.width - 1, mcu_x + dx);
                        const r: f32 = @floatFromInt(img.pixels[row_off + sx * 3 + 0]);
                        const g: f32 = @floatFromInt(img.pixels[row_off + sx * 3 + 1]);
                        const b: f32 = @floatFromInt(img.pixels[row_off + sx * 3 + 2]);

                        const y_val = 0.299 * r + 0.587 * g + 0.114 * b - 128.0;
                        const cb_val = -0.168736 * r - 0.331264 * g + 0.5 * b;
                        const cr_val = 0.5 * r - 0.418688 * g - 0.081312 * b;

                        const blk_idx = ((dy >> 3) << 1) | (dx >> 3);
                        y_blocks[blk_idx][(dy & 7) * 8 + (dx & 7)] = y_val;

                        const c_idx = (dy >> 1) * 8 + (dx >> 1);
                        cb_block[c_idx] += cb_val * 0.25;
                        cr_block[c_idx] += cr_val * 0.25;
                    }
                }
            }

            for (0..4) |b| {
                try encodeBlock(&bw, &y_blocks[b], &luma_inv_q_zz, &DC_LUMA_TBL, &AC_LUMA_TBL, &prev_dc_y);
            }
            try encodeBlock(&bw, &cb_block, &chroma_inv_q_zz, &DC_CHROMA_TBL, &AC_CHROMA_TBL, &prev_dc_cb);
            try encodeBlock(&bw, &cr_block, &chroma_inv_q_zz, &DC_CHROMA_TBL, &AC_CHROMA_TBL, &prev_dc_cr);
        }
    }

    try bw.flush();
    // EOI
    try writeMarker(&out, allocator, 0xD9);

    return try out.toOwnedSlice(allocator);
}

test "fdct8x8 butterfly matches naive DCT_COS reference" {
    var block: [64]f32 = undefined;
    for (0..64) |i| {
        const x: f32 = @floatFromInt(@as(i32, @intCast((i * 37 + 13) % 256)) - 128);
        block[i] = x;
    }

    var tmp: [64]f32 = undefined;
    for (0..8) |row| {
        for (0..8) |u| {
            var sum: f32 = 0.0;
            for (0..8) |x| sum += block[row * 8 + x] * DCT_COS[u][x];
            tmp[row * 8 + u] = sum;
        }
    }
    var ref: [64]f32 = undefined;
    for (0..8) |col| {
        for (0..8) |v| {
            var sum: f32 = 0.0;
            for (0..8) |y| sum += tmp[y * 8 + col] * DCT_COS[v][y];
            ref[v * 8 + col] = sum;
        }
    }

    const got = fdct8x8(&block);
    for (0..64) |i| {
        try std.testing.expect(@abs(got[i] - ref[i]) < 1e-3);
    }
}

test "encodeBaselineJpeg produces valid JFIF SOI/EOI stream" {
    const allocator = std.testing.allocator;
    const pixels = try allocator.alloc(u8, 64 * 48 * 3);
    defer allocator.free(pixels);
    for (0..48) |y| {
        for (0..64) |x| {
            const idx = (y * 64 + x) * 3;
            pixels[idx + 0] = @intCast((x * 4) & 255);
            pixels[idx + 1] = @intCast((y * 5) & 255);
            pixels[idx + 2] = @intCast(((x + y) * 3) & 255);
        }
    }
    const img = RgbImage{ .width = 64, .height = 48, .pixels = pixels };
    const jpeg = try encodeBaselineJpeg(allocator, &img, 82);
    defer allocator.free(jpeg);

    try std.testing.expect(jpeg.len > 200);
    try std.testing.expectEqual(@as(u8, 0xFF), jpeg[0]);
    try std.testing.expectEqual(@as(u8, 0xD8), jpeg[1]);
    try std.testing.expectEqual(@as(u8, 0xFF), jpeg[jpeg.len - 2]);
    try std.testing.expectEqual(@as(u8, 0xD9), jpeg[jpeg.len - 1]);
}
