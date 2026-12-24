const std = @import("std");

/// ITU-T H.264 Table 8-15: Specification of QPc as a function of qPI.
pub const CHROMA_QP_TABLE = [52]u8{
    0,  1,  2,  3,  4,  5,  6,  7,  8,  9,  10, 11, 12,
    13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25,
    26, 27, 28, 29, 29, 30, 31, 32, 32, 33, 34, 34, 35,
    35, 36, 36, 37, 37, 37, 38, 38, 38, 39, 39, 39, 39,
};

pub fn chromaQp(luma_qp: i32, offset: i32) i32 {
    const qpi = std.math.clamp(luma_qp + offset, 0, 51);
    return CHROMA_QP_TABLE[@intCast(qpi)];
}

/// ITU-T H.264 Table 8-14: v(m, i, j) for 4x4 dequantization.
/// Index: [qp % 6][0 = (even,even), 1 = (odd,odd), 2 = (even,odd)|(odd,even)]
const LEVEL_SCALE_4X4_V = [6][3]i32{
    .{ 10, 16, 13 },
    .{ 11, 18, 14 },
    .{ 13, 20, 16 },
    .{ 14, 23, 18 },
    .{ 16, 25, 20 },
    .{ 18, 29, 23 },
};

/// ITU-T H.264 Section 8.5.10: v8x8(m, i, j) for 8x8 dequantization.
const LEVEL_SCALE_8X8_V = [6][6]i32{
    .{ 20, 18, 32, 19, 25, 24 },
    .{ 22, 19, 35, 21, 28, 26 },
    .{ 26, 23, 42, 24, 33, 31 },
    .{ 28, 25, 45, 26, 35, 33 },
    .{ 32, 28, 51, 30, 40, 38 },
    .{ 36, 32, 58, 34, 46, 43 },
};

fn v4x4(rem6: usize, r: usize, c: usize) i32 {
    if ((r & 1) == 0 and (c & 1) == 0) return LEVEL_SCALE_4X4_V[rem6][0];
    if ((r & 1) == 1 and (c & 1) == 1) return LEVEL_SCALE_4X4_V[rem6][1];
    return LEVEL_SCALE_4X4_V[rem6][2];
}

fn v8x8(rem6: usize, r: usize, c: usize) i32 {
    const rm = r & 3;
    const cm = c & 3;
    if ((rm == 0 or rm == 2) and (cm == 0 or cm == 2)) return LEVEL_SCALE_8X8_V[rem6][0];
    if ((rm == 1 or rm == 3) and (cm == 1 or cm == 3)) return LEVEL_SCALE_8X8_V[rem6][1];
    if ((rm == 2 and cm == 2)) return LEVEL_SCALE_8X8_V[rem6][0];
    // Exact Table 8-14 / 8.5.10 mapping:
    const r_mod = r % 4;
    const c_mod = c % 4;
    if ((r_mod == 0) and (c_mod == 0)) return LEVEL_SCALE_8X8_V[rem6][0];
    if ((r_mod == 1 or r_mod == 3) and (c_mod == 1 or c_mod == 3)) return LEVEL_SCALE_8X8_V[rem6][1];
    if (r_mod == 2 and c_mod == 2) return LEVEL_SCALE_8X8_V[rem6][2];
    if ((r_mod == 0 and (c_mod == 1 or c_mod == 3)) or ((r_mod == 1 or r_mod == 3) and c_mod == 0)) return LEVEL_SCALE_8X8_V[rem6][3];
    if ((r_mod == 0 and c_mod == 2) or (r_mod == 2 and c_mod == 0)) return LEVEL_SCALE_8X8_V[rem6][4];
    return LEVEL_SCALE_8X8_V[rem6][5];
}

fn v8x8Exact(rem6: usize, r: usize, c: usize) i32 {
    const r4 = r & 3;
    const c4 = c & 3;
    if (r4 == 0 and c4 == 0) return LEVEL_SCALE_8X8_V[rem6][0];
    if ((r4 == 1 or r4 == 3) and (c4 == 1 or c4 == 3)) return LEVEL_SCALE_8X8_V[rem6][1];
    if (r4 == 2 and c4 == 2) return LEVEL_SCALE_8X8_V[rem6][2];
    if ((r4 == 0 and (c4 == 1 or c4 == 3)) or ((r4 == 1 or r4 == 3) and c4 == 0)) return LEVEL_SCALE_8X8_V[rem6][3];
    if ((r4 == 0 and c4 == 2) or (r4 == 2 and c4 == 0)) return LEVEL_SCALE_8X8_V[rem6][4];
    return LEVEL_SCALE_8X8_V[rem6][5];
}

inline fn clipU8(v: i32) u8 {
    return @intCast(std.math.clamp(v, 0, 255));
}

/// 4x4 Hadamard inverse transform + dequantization for Intra_16x16 luma DC (ITU-T H.264 §8.5.10).
pub fn invHadamard4x4Dequant(dc: *[16]i32, qp: i32, weight_scale_0: u8) void {
    var tmp: [16]i32 = undefined;
    // Horizontal butterfly
    for (0..4) |r| {
        const i = r * 4;
        const s0 = dc[i + 0] + dc[i + 2];
        const s1 = dc[i + 0] - dc[i + 2];
        const s2 = dc[i + 1] - dc[i + 3];
        const s3 = dc[i + 1] + dc[i + 3];
        tmp[i + 0] = s0 + s3;
        tmp[i + 1] = s1 + s2;
        tmp[i + 2] = s1 - s2;
        tmp[i + 3] = s0 - s3;
    }
    // Vertical butterfly
    var out: [16]i32 = undefined;
    for (0..4) |c| {
        const s0 = tmp[0 * 4 + c] + tmp[2 * 4 + c];
        const s1 = tmp[0 * 4 + c] - tmp[2 * 4 + c];
        const s2 = tmp[1 * 4 + c] - tmp[3 * 4 + c];
        const s3 = tmp[1 * 4 + c] + tmp[3 * 4 + c];
        out[0 * 4 + c] = s0 + s3;
        out[1 * 4 + c] = s1 + s2;
        out[2 * 4 + c] = s1 - s2;
        out[3 * 4 + c] = s0 - s3;
    }

    const q_div6: i32 = @divFloor(qp, 6);
    const q_rem6: usize = @intCast(@mod(qp, 6));
    const scale = @as(i32, weight_scale_0) * LEVEL_SCALE_4X4_V[q_rem6][0];

    for (0..16) |k| {
        if (qp >= 36) {
            const shift: u5 = @intCast(q_div6 - 6);
            dc[k] = (out[k] * scale) << shift;
        } else {
            const shift: u5 = @intCast(6 - q_div6);
            const round: i32 = @as(i32, 1) << (shift - 1);
            dc[k] = (out[k] * scale + round) >> shift;
        }
    }
}

/// 2x2 Hadamard inverse transform + dequantization for 4:2:0 chroma DC (ITU-T H.264 §8.5.11).
pub fn invHadamard2x2Dequant(dc: *[4]i32, qpc: i32, weight_scale_0: u8) void {
    const a = dc[0] + dc[1] + dc[2] + dc[3];
    const b = dc[0] - dc[1] + dc[2] - dc[3];
    const c = dc[0] + dc[1] - dc[2] - dc[3];
    const d = dc[0] - dc[1] - dc[2] + dc[3];
    const vals = [4]i32{ a, b, c, d };

    const q_div6: i32 = @divFloor(qpc, 6);
    const q_rem6: usize = @intCast(@mod(qpc, 6));
    const scale = @as(i32, weight_scale_0) * LEVEL_SCALE_4X4_V[q_rem6][0];

    for (0..4) |k| {
        if (qpc >= 30) {
            const shift: u5 = @intCast(q_div6 - 5);
            dc[k] = (vals[k] * scale) << shift;
        } else {
            const shift: u5 = @intCast(5 - q_div6);
            dc[k] = (vals[k] * scale) >> shift;
        }
    }
}

/// Dequantizes a 4x4 block (optionally preserving pre-scaled DC at index 0), runs the
/// H.264 4x4 integer IDCT, and adds the residual to `plane` at (x, y).
pub fn dequantAndInvDct4x4Add(
    coeffs: *const [16]i32,
    dc_override: ?i32,
    qp: i32,
    scaling_list: *const [16]u8,
    plane: []u8,
    stride: usize,
    x: usize,
    y: usize,
) void {
    const q_div6: i32 = @divFloor(qp, 6);
    const q_rem6: usize = @intCast(@mod(qp, 6));

    var d: [16]i32 = undefined;
    for (0..4) |r| {
        for (0..4) |c| {
            const idx = r * 4 + c;
            if (idx == 0 and dc_override != null) {
                d[0] = dc_override.?;
            } else {
                const level = coeffs[idx];
                if (level == 0) {
                    d[idx] = 0;
                } else {
                    const ls = @as(i32, scaling_list[idx]) * v4x4(q_rem6, r, c);
                    if (qp >= 24) {
                        const shift: u5 = @intCast(q_div6 - 4);
                        d[idx] = (level * ls) << shift;
                    } else {
                        const shift: u5 = @intCast(4 - q_div6);
                        const round: i32 = @as(i32, 1) << (shift - 1);
                        d[idx] = (level * ls + round) >> shift;
                    }
                }
            }
        }
    }

    // Horizontal 4x4 IDCT
    var e: [16]i32 = undefined;
    for (0..4) |r| {
        const i = r * 4;
        const e0 = d[i + 0] + d[i + 2];
        const e1 = d[i + 0] - d[i + 2];
        const e2 = (d[i + 1] >> 1) - d[i + 3];
        const e3 = d[i + 1] + (d[i + 3] >> 1);
        e[i + 0] = e0 + e3;
        e[i + 1] = e1 + e2;
        e[i + 2] = e1 - e2;
        e[i + 3] = e0 - e3;
    }

    // Vertical 4x4 IDCT + add to prediction
    for (0..4) |c| {
        const g0 = e[0 * 4 + c] + e[2 * 4 + c];
        const g1 = e[0 * 4 + c] - e[2 * 4 + c];
        const g2 = (e[1 * 4 + c] >> 1) - e[3 * 4 + c];
        const g3 = e[1 * 4 + c] + (e[3 * 4 + c] >> 1);
        const res = [4]i32{
            (g0 + g3 + 32) >> 6,
            (g1 + g2 + 32) >> 6,
            (g1 - g2 + 32) >> 6,
            (g0 - g3 + 32) >> 6,
        };
        for (0..4) |r| {
            const p_idx = (y + r) * stride + (x + c);
            plane[p_idx] = clipU8(@as(i32, plane[p_idx]) + res[r]);
        }
    }
}

/// Dequantizes an 8x8 block, runs the H.264 8x8 integer IDCT (ITU-T H.264 §8.5.12),
/// and adds the residual to `plane` at (x, y).
pub fn dequantAndInvDct8x8Add(
    coeffs: *const [64]i32,
    qp: i32,
    scaling_list: *const [64]u8,
    plane: []u8,
    stride: usize,
    x: usize,
    y: usize,
) void {
    const q_div6: i32 = @divFloor(qp, 6);
    const q_rem6: usize = @intCast(@mod(qp, 6));

    var d: [64]i32 = undefined;
    for (0..8) |r| {
        for (0..8) |c| {
            const idx = r * 8 + c;
            const level = coeffs[idx];
            if (level == 0) {
                d[idx] = 0;
            } else {
                const ls = @as(i32, scaling_list[idx]) * v8x8Exact(q_rem6, r, c);
                if (qp >= 36) {
                    const shift: u5 = @intCast(q_div6 - 6);
                    d[idx] = (level * ls) << shift;
                } else {
                    const shift: u5 = @intCast(6 - q_div6);
                    const round: i32 = @as(i32, 1) << (shift - 1);
                    d[idx] = (level * ls + round) >> shift;
                }
            }
        }
    }

    // Horizontal 8-point IDCT
    var h: [64]i32 = undefined;
    for (0..8) |r| {
        const i = r * 8;
        const e0 = d[i + 0] + d[i + 4];
        const e2 = d[i + 0] - d[i + 4];
        const e4 = (d[i + 2] >> 1) - d[i + 6];
        const e6 = d[i + 2] + (d[i + 6] >> 1);

        const g0 = e0 + e6;
        const g2 = e2 + e4;
        const g4 = e2 - e4;
        const g6 = e0 - e6;

        const a1 = d[i + 5] - d[i + 3] - d[i + 7] - (d[i + 7] >> 1);
        const a3 = d[i + 1] + d[i + 7] - d[i + 3] - (d[i + 3] >> 1);
        const a5 = -d[i + 1] + d[i + 7] + d[i + 5] + (d[i + 5] >> 1);
        const a7 = d[i + 3] + d[i + 5] + d[i + 1] + (d[i + 1] >> 1);

        const b1 = a7 - (a1 >> 2);
        const b3 = (a3 >> 2) - a5;
        const b5 = a3 + (a5 >> 2);
        const b7 = a1 + (a7 >> 2);

        h[i + 0] = g0 + b1;
        h[i + 1] = g2 + b3;
        h[i + 2] = g4 + b5;
        h[i + 3] = g6 + b7;
        h[i + 4] = g6 - b7;
        h[i + 5] = g4 - b5;
        h[i + 6] = g2 - b3;
        h[i + 7] = g0 - b1;
    }

    // Vertical 8-point IDCT + add to prediction
    for (0..8) |c| {
        const e0 = h[0 * 8 + c] + h[4 * 8 + c];
        const e2 = h[0 * 8 + c] - h[4 * 8 + c];
        const e4 = (h[2 * 8 + c] >> 1) - h[6 * 8 + c];
        const e6 = h[2 * 8 + c] + (h[6 * 8 + c] >> 1);

        const g0 = e0 + e6;
        const g2 = e2 + e4;
        const g4 = e2 - e4;
        const g6 = e0 - e6;

        const a1 = h[5 * 8 + c] - h[3 * 8 + c] - h[7 * 8 + c] - (h[7 * 8 + c] >> 1);
        const a3 = h[1 * 8 + c] + h[7 * 8 + c] - h[3 * 8 + c] - (h[3 * 8 + c] >> 1);
        const a5 = -h[1 * 8 + c] + h[7 * 8 + c] + h[5 * 8 + c] + (h[5 * 8 + c] >> 1);
        const a7 = h[3 * 8 + c] + h[5 * 8 + c] + h[1 * 8 + c] + (h[1 * 8 + c] >> 1);

        const b1 = a7 - (a1 >> 2);
        const b3 = (a3 >> 2) - a5;
        const b5 = a3 + (a5 >> 2);
        const b7 = a1 + (a7 >> 2);

        const res = [8]i32{
            (g0 + b1 + 32) >> 6,
            (g2 + b3 + 32) >> 6,
            (g4 + b5 + 32) >> 6,
            (g6 + b7 + 32) >> 6,
            (g6 - b7 + 32) >> 6,
            (g4 - b5 + 32) >> 6,
            (g2 - b3 + 32) >> 6,
            (g0 - b1 + 32) >> 6,
        };
        for (0..8) |r| {
            const p_idx = (y + r) * stride + (x + c);
            plane[p_idx] = clipU8(@as(i32, plane[p_idx]) + res[r]);
        }
    }
}

/// ITU-T H.264 §8.3.1.2: Intra_4x4 sample prediction (all 9 modes).
pub fn predictIntra4x4(
    plane: []u8,
    stride: usize,
    x: usize,
    y: usize,
    mode: u8,
    avail_left: bool,
    avail_top: bool,
    avail_top_right: bool,
    avail_top_left: bool,
) void {
    var t: [8]i32 = @splat(128);
    var l: [4]i32 = @splat(128);
    var tl: i32 = 128;

    if (avail_top) {
        for (0..4) |i| t[i] = plane[(y - 1) * stride + x + i];
        if (avail_top_right) {
            for (0..4) |i| t[4 + i] = plane[(y - 1) * stride + x + 4 + i];
        } else {
            for (4..8) |i| t[i] = t[3];
        }
    }
    if (avail_left) {
        for (0..4) |i| l[i] = plane[(y + i) * stride + (x - 1)];
    }
    if (avail_top_left) {
        tl = plane[(y - 1) * stride + (x - 1)];
    } else if (avail_top) {
        tl = t[0];
    } else if (avail_left) {
        tl = l[0];
    }

    var pred: [4][4]u8 = undefined;
    switch (mode) {
        0 => { // Vertical
            for (0..4) |r| {
                for (0..4) |c| pred[r][c] = @intCast(t[c]);
            }
        },
        1 => { // Horizontal
            for (0..4) |r| {
                for (0..4) |c| pred[r][c] = @intCast(l[r]);
            }
        },
        2 => { // DC
            const dc: u8 = blk: {
                if (avail_top and avail_left) {
                    const sum = t[0] + t[1] + t[2] + t[3] + l[0] + l[1] + l[2] + l[3] + 4;
                    break :blk @intCast(sum >> 3);
                } else if (avail_top) {
                    const sum = t[0] + t[1] + t[2] + t[3] + 2;
                    break :blk @intCast(sum >> 2);
                } else if (avail_left) {
                    const sum = l[0] + l[1] + l[2] + l[3] + 2;
                    break :blk @intCast(sum >> 2);
                } else {
                    break :blk 128;
                }
            };
            for (0..4) |r| {
                for (0..4) |c| pred[r][c] = dc;
            }
        },
        3 => { // Diagonal Down-Left
            for (0..4) |r| {
                for (0..4) |c| {
                    if (r == 3 and c == 3) {
                        pred[r][c] = @intCast((t[6] + 3 * t[7] + 2) >> 2);
                    } else {
                        const i = r + c;
                        pred[r][c] = @intCast((t[i] + 2 * t[i + 1] + t[i + 2] + 2) >> 2);
                    }
                }
            }
        },
        4 => { // Diagonal Down-Right
            // Build contiguous array p[0..8]: l[3], l[2], l[1], l[0], tl, t[0], t[1], t[2], t[3]
            const p = [9]i32{ l[3], l[2], l[1], l[0], tl, t[0], t[1], t[2], t[3] };
            for (0..4) |r| {
                for (0..4) |c| {
                    const idx: usize = @intCast(4 + @as(isize, @intCast(c)) - @as(isize, @intCast(r)));
                    pred[r][c] = @intCast((p[idx - 1] + 2 * p[idx] + p[idx + 1] + 2) >> 2);
                }
            }
        },
        5 => { // Vertical-Right
            const p = [9]i32{ l[3], l[2], l[1], l[0], tl, t[0], t[1], t[2], t[3] };
            for (0..4) |r| {
                for (0..4) |c| {
                    const zvr: isize = 2 * @as(isize, @intCast(c)) - @as(isize, @intCast(r));
                    if (zvr == 0 or zvr == 2 or zvr == 4 or zvr == 6) {
                        const i: usize = @intCast(4 + @divFloor(zvr, 2));
                        pred[r][c] = @intCast((p[i] + p[i + 1] + 1) >> 1);
                    } else if (zvr == 1 or zvr == 3 or zvr == 5) {
                        const i: usize = @intCast(5 + @divFloor(zvr - 1, 2));
                        pred[r][c] = @intCast((p[i - 1] + 2 * p[i] + p[i + 1] + 2) >> 2);
                    } else if (zvr == -1) {
                        pred[r][c] = @intCast((l[0] + 2 * tl + t[0] + 2) >> 2);
                    } else { // -2, -3
                        const i: usize = @intCast(5 + zvr); // -2 -> 3 (l[0]), -3 -> 2 (l[1])
                        pred[r][c] = @intCast((p[i - 1] + 2 * p[i] + p[i + 1] + 2) >> 2);
                    }
                }
            }
        },
        6 => { // Horizontal-Down
            const p = [9]i32{ l[3], l[2], l[1], l[0], tl, t[0], t[1], t[2], t[3] };
            for (0..4) |r| {
                for (0..4) |c| {
                    const zhd: isize = 2 * @as(isize, @intCast(r)) - @as(isize, @intCast(c));
                    if (zhd == 0 or zhd == 2 or zhd == 4 or zhd == 6) {
                        const i: usize = @intCast(4 - @divFloor(zhd, 2));
                        pred[r][c] = @intCast((p[i] + p[i - 1] + 1) >> 1);
                    } else if (zhd == 1 or zhd == 3 or zhd == 5) {
                        const i: usize = @intCast(3 - @divFloor(zhd - 1, 2));
                        pred[r][c] = @intCast((p[i + 1] + 2 * p[i] + p[i - 1] + 2) >> 2);
                    } else if (zhd == -1) {
                        pred[r][c] = @intCast((l[0] + 2 * tl + t[0] + 2) >> 2);
                    } else { // -2, -3
                        const i: usize = @intCast(3 - zhd); // -2 -> 5 (t[0]), -3 -> 6 (t[1])
                        pred[r][c] = @intCast((p[i - 1] + 2 * p[i] + p[i + 1] + 2) >> 2);
                    }
                }
            }
        },
        7 => { // Vertical-Left
            for (0..4) |r| {
                for (0..4) |c| {
                    const i = c + (r >> 1);
                    if ((r & 1) == 0) {
                        pred[r][c] = @intCast((t[i] + t[i + 1] + 1) >> 1);
                    } else {
                        pred[r][c] = @intCast((t[i] + 2 * t[i + 1] + t[i + 2] + 2) >> 2);
                    }
                }
            }
        },
        8 => { // Horizontal-Up
            for (0..4) |r| {
                for (0..4) |c| {
                    const zhu = c + 2 * r;
                    if (zhu == 0 or zhu == 2 or zhu == 4) {
                        const i = zhu >> 1;
                        pred[r][c] = @intCast((l[i] + l[i + 1] + 1) >> 1);
                    } else if (zhu == 1 or zhu == 3) {
                        const i = zhu >> 1;
                        pred[r][c] = @intCast((l[i] + 2 * l[i + 1] + l[i + 2] + 2) >> 2);
                    } else if (zhu == 5) {
                        pred[r][c] = @intCast((l[2] + 3 * l[3] + 2) >> 2);
                    } else {
                        pred[r][c] = @intCast(l[3]);
                    }
                }
            }
        },
        else => {
            for (0..4) |r| {
                for (0..4) |c| pred[r][c] = 128;
            }
        },
    }

    for (0..4) |r| {
        @memcpy(plane[(y + r) * stride + x ..][0..4], &pred[r]);
    }
}

/// ITU-T H.264 §8.3.2.2: Intra_8x8 sample prediction (all 9 modes + reference filtering).
pub fn predictIntra8x8(
    plane: []u8,
    stride: usize,
    x: usize,
    y: usize,
    mode: u8,
    avail_left: bool,
    avail_top: bool,
    avail_top_right: bool,
    avail_top_left: bool,
) void {
    var raw_t: [16]i32 = @splat(128);
    var raw_l: [8]i32 = @splat(128);
    var raw_tl: i32 = 128;

    if (avail_top) {
        for (0..8) |i| raw_t[i] = plane[(y - 1) * stride + x + i];
        if (avail_top_right) {
            for (0..8) |i| raw_t[8 + i] = plane[(y - 1) * stride + x + 8 + i];
        } else {
            for (8..16) |i| raw_t[i] = raw_t[7];
        }
    }
    if (avail_left) {
        for (0..8) |i| raw_l[i] = plane[(y + i) * stride + (x - 1)];
    }
    if (avail_top_left) {
        raw_tl = plane[(y - 1) * stride + (x - 1)];
    } else if (avail_top) {
        raw_tl = raw_t[0];
    } else if (avail_left) {
        raw_tl = raw_l[0];
    }

    // §8.3.2.2.1 Reference sample low-pass filtering
    var t: [16]i32 = raw_t;
    var l: [8]i32 = raw_l;
    var tl: i32 = raw_tl;

    if (avail_top) {
        if (avail_top_left) {
            t[0] = (raw_tl + 2 * raw_t[0] + raw_t[1] + 2) >> 2;
        } else {
            t[0] = (3 * raw_t[0] + raw_t[1] + 2) >> 2;
        }
        for (1..15) |i| {
            t[i] = (raw_t[i - 1] + 2 * raw_t[i] + raw_t[i + 1] + 2) >> 2;
        }
        t[15] = (raw_t[14] + 3 * raw_t[15] + 2) >> 2;
    }
    if (avail_top_left) {
        if (avail_top and avail_left) {
            tl = (raw_l[0] + 2 * raw_tl + raw_t[0] + 2) >> 2;
        } else if (avail_top) {
            tl = (3 * raw_tl + raw_t[0] + 2) >> 2;
        } else if (avail_left) {
            tl = (3 * raw_tl + raw_l[0] + 2) >> 2;
        }
    }
    if (avail_left) {
        if (avail_top_left) {
            l[0] = (raw_tl + 2 * raw_l[0] + raw_l[1] + 2) >> 2;
        } else {
            l[0] = (3 * raw_l[0] + raw_l[1] + 2) >> 2;
        }
        for (1..7) |i| {
            l[i] = (raw_l[i - 1] + 2 * raw_l[i] + raw_l[i + 1] + 2) >> 2;
        }
        l[7] = (raw_l[6] + 3 * raw_l[7] + 2) >> 2;
    }

    // Contiguous array p[0..17]: l[7]..l[0], tl, t[0]..t[7] (index 8 = tl)
    var p: [17]i32 = undefined;
    for (0..8) |i| p[7 - i] = l[i];
    p[8] = tl;
    for (0..8) |i| p[9 + i] = t[i];

    var pred: [8][8]u8 = undefined;
    switch (mode) {
        0 => { // Vertical
            for (0..8) |r| {
                for (0..8) |c| pred[r][c] = @intCast(t[c]);
            }
        },
        1 => { // Horizontal
            for (0..8) |r| {
                for (0..8) |c| pred[r][c] = @intCast(l[r]);
            }
        },
        2 => { // DC
            const dc: u8 = blk: {
                var sum: i32 = 0;
                if (avail_top and avail_left) {
                    for (0..8) |i| sum += t[i] + l[i];
                    break :blk @intCast((sum + 8) >> 4);
                } else if (avail_top) {
                    for (0..8) |i| sum += t[i];
                    break :blk @intCast((sum + 4) >> 3);
                } else if (avail_left) {
                    for (0..8) |i| sum += l[i];
                    break :blk @intCast((sum + 4) >> 3);
                } else {
                    break :blk 128;
                }
            };
            for (0..8) |r| {
                for (0..8) |c| pred[r][c] = dc;
            }
        },
        3 => { // Diagonal Down-Left
            for (0..8) |r| {
                for (0..8) |c| {
                    if (r == 7 and c == 7) {
                        pred[r][c] = @intCast((t[14] + 3 * t[15] + 2) >> 2);
                    } else {
                        const i = r + c;
                        pred[r][c] = @intCast((t[i] + 2 * t[i + 1] + t[i + 2] + 2) >> 2);
                    }
                }
            }
        },
        4 => { // Diagonal Down-Right
            for (0..8) |r| {
                for (0..8) |c| {
                    const idx: usize = @intCast(8 + @as(isize, @intCast(c)) - @as(isize, @intCast(r)));
                    pred[r][c] = @intCast((p[idx - 1] + 2 * p[idx] + p[idx + 1] + 2) >> 2);
                }
            }
        },
        5 => { // Vertical-Right
            for (0..8) |r| {
                for (0..8) |c| {
                    const zvr: isize = 2 * @as(isize, @intCast(c)) - @as(isize, @intCast(r));
                    if (zvr >= 0) {
                        if ((@mod(zvr, 2)) == 0) {
                            const i: usize = @intCast(8 + @divFloor(zvr, 2));
                            pred[r][c] = @intCast((p[i] + p[i + 1] + 1) >> 1);
                        } else {
                            const i: usize = @intCast(9 + @divFloor(zvr - 1, 2));
                            pred[r][c] = @intCast((p[i - 1] + 2 * p[i] + p[i + 1] + 2) >> 2);
                        }
                    } else if (zvr == -1) {
                        pred[r][c] = @intCast((l[0] + 2 * tl + t[0] + 2) >> 2);
                    } else {
                        const i: usize = @intCast(9 + zvr);
                        pred[r][c] = @intCast((p[i - 1] + 2 * p[i] + p[i + 1] + 2) >> 2);
                    }
                }
            }
        },
        6 => { // Horizontal-Down
            for (0..8) |r| {
                for (0..8) |c| {
                    const zhd: isize = 2 * @as(isize, @intCast(r)) - @as(isize, @intCast(c));
                    if (zhd >= 0) {
                        if ((@mod(zhd, 2)) == 0) {
                            const i: usize = @intCast(8 - @divFloor(zhd, 2));
                            pred[r][c] = @intCast((p[i] + p[i - 1] + 1) >> 1);
                        } else {
                            const i: usize = @intCast(7 - @divFloor(zhd - 1, 2));
                            pred[r][c] = @intCast((p[i + 1] + 2 * p[i] + p[i - 1] + 2) >> 2);
                        }
                    } else if (zhd == -1) {
                        pred[r][c] = @intCast((l[0] + 2 * tl + t[0] + 2) >> 2);
                    } else {
                        const i: usize = @intCast(7 - zhd);
                        pred[r][c] = @intCast((p[i - 1] + 2 * p[i] + p[i + 1] + 2) >> 2);
                    }
                }
            }
        },
        7 => { // Vertical-Left
            for (0..8) |r| {
                for (0..8) |c| {
                    const i = c + (r >> 1);
                    if ((r & 1) == 0) {
                        pred[r][c] = @intCast((t[i] + t[i + 1] + 1) >> 1);
                    } else {
                        pred[r][c] = @intCast((t[i] + 2 * t[i + 1] + t[i + 2] + 2) >> 2);
                    }
                }
            }
        },
        8 => { // Horizontal-Up
            for (0..8) |r| {
                for (0..8) |c| {
                    const zhu = c + 2 * r;
                    if (zhu <= 12) {
                        const i = zhu >> 1;
                        if ((zhu & 1) == 0) {
                            pred[r][c] = @intCast((l[i] + l[i + 1] + 1) >> 1);
                        } else {
                            pred[r][c] = @intCast((l[i] + 2 * l[i + 1] + l[i + 2] + 2) >> 2);
                        }
                    } else if (zhu == 13) {
                        pred[r][c] = @intCast((l[6] + 3 * l[7] + 2) >> 2);
                    } else {
                        pred[r][c] = @intCast(l[7]);
                    }
                }
            }
        },
        else => {
            for (0..8) |r| {
                for (0..8) |c| pred[r][c] = 128;
            }
        },
    }

    for (0..8) |r| {
        @memcpy(plane[(y + r) * stride + x ..][0..8], &pred[r]);
    }
}

/// ITU-T H.264 §8.3.3: Intra_16x16 luma prediction (0=Vert, 1=Horiz, 2=DC, 3=Plane).
pub fn predictIntra16x16(
    plane: []u8,
    stride: usize,
    x: usize,
    y: usize,
    mode: u8,
    avail_left: bool,
    avail_top: bool,
    avail_top_left: bool,
) void {
    switch (mode) {
        0 => { // Vertical
            if (avail_top) {
                const top_row = plane[(y - 1) * stride + x ..][0..16];
                for (0..16) |r| @memcpy(plane[(y + r) * stride + x ..][0..16], top_row);
            } else {
                for (0..16) |r| @memset(plane[(y + r) * stride + x ..][0..16], 128);
            }
        },
        1 => { // Horizontal
            for (0..16) |r| {
                const v = if (avail_left) plane[(y + r) * stride + (x - 1)] else 128;
                @memset(plane[(y + r) * stride + x ..][0..16], v);
            }
        },
        2 => { // DC
            var sum: i32 = 0;
            const dc: u8 = if (avail_top and avail_left) blk: {
                for (0..16) |i| {
                    sum += plane[(y - 1) * stride + x + i];
                    sum += plane[(y + i) * stride + (x - 1)];
                }
                break :blk @intCast((sum + 16) >> 5);
            } else if (avail_top) blk: {
                for (0..16) |i| sum += plane[(y - 1) * stride + x + i];
                break :blk @intCast((sum + 8) >> 4);
            } else if (avail_left) blk: {
                for (0..16) |i| sum += plane[(y + i) * stride + (x - 1)];
                break :blk @intCast((sum + 8) >> 4);
            } else 128;

            for (0..16) |r| {
                @memset(plane[(y + r) * stride + x ..][0..16], dc);
            }
        },
        3 => { // Plane
            if (!avail_top or !avail_left) {
                for (0..16) |r| @memset(plane[(y + r) * stride + x ..][0..16], 128);
                return;
            }
            var h_sum: i32 = 0;
            var v_sum: i32 = 0;
            const tl: i32 = if (avail_top_left) plane[(y - 1) * stride + (x - 1)] else 128;
            for (0..8) |i| {
                const factor: i32 = @intCast(i + 1);
                const t_right: i32 = plane[(y - 1) * stride + x + 8 + i];
                const t_left: i32 = if (i == 7) tl else plane[(y - 1) * stride + x + 6 - i];
                h_sum += factor * (t_right - t_left);

                const l_bot: i32 = plane[(y + 8 + i) * stride + (x - 1)];
                const l_top: i32 = if (i == 7) tl else plane[(y + 6 - i) * stride + (x - 1)];
                v_sum += factor * (l_bot - l_top);
            }
            const a: i32 = 16 * (@as(i32, plane[(y + 15) * stride + (x - 1)]) + @as(i32, plane[(y - 1) * stride + x + 15]));
            const b: i32 = (5 * h_sum + 32) >> 6;
            const c: i32 = (5 * v_sum + 32) >> 6;
            for (0..16) |r| {
                for (0..16) |col| {
                    const val = (a + b * (@as(i32, @intCast(col)) - 7) + c * (@as(i32, @intCast(r)) - 7) + 16) >> 5;
                    plane[(y + r) * stride + (x + col)] = clipU8(val);
                }
            }
        },
        else => {},
    }
}

/// ITU-T H.264 §8.3.4: Intra_Chroma 8x8 prediction (0=DC, 1=Horiz, 2=Vert, 3=Plane).
pub fn predictIntraChroma8x8(
    plane: []u8,
    stride: usize,
    x: usize,
    y: usize,
    mode: u8,
    avail_left: bool,
    avail_top: bool,
    avail_top_left: bool,
) void {
    switch (mode) {
        0 => { // DC (per 4x4 quadrant, ITU-T H.264 §8.3.4.1)
            for (0..2) |qy| {
                for (0..2) |qx| {
                    var dc: u8 = 128;
                    if (qx == 0 and qy == 0) {
                        if (avail_top and avail_left) {
                            var s: i32 = 4;
                            for (0..4) |i| s += @as(i32, plane[(y - 1) * stride + x + i]) + @as(i32, plane[(y + i) * stride + (x - 1)]);
                            dc = @intCast(s >> 3);
                        } else if (avail_top) {
                            var s: i32 = 2;
                            for (0..4) |i| s += plane[(y - 1) * stride + x + i];
                            dc = @intCast(s >> 2);
                        } else if (avail_left) {
                            var s: i32 = 2;
                            for (0..4) |i| s += plane[(y + i) * stride + (x - 1)];
                            dc = @intCast(s >> 2);
                        }
                    } else if (qx == 1 and qy == 0) {
                        if (avail_top) {
                            var s: i32 = 2;
                            for (0..4) |i| s += plane[(y - 1) * stride + x + 4 + i];
                            dc = @intCast(s >> 2);
                        } else if (avail_left) {
                            var s: i32 = 2;
                            for (0..4) |i| s += plane[(y + i) * stride + (x - 1)];
                            dc = @intCast(s >> 2);
                        }
                    } else if (qx == 0 and qy == 1) {
                        if (avail_left) {
                            var s: i32 = 2;
                            for (0..4) |i| s += plane[(y + 4 + i) * stride + (x - 1)];
                            dc = @intCast(s >> 2);
                        } else if (avail_top) {
                            var s: i32 = 2;
                            for (0..4) |i| s += plane[(y - 1) * stride + x + i];
                            dc = @intCast(s >> 2);
                        }
                    } else { // qx == 1 and qy == 1
                        if (avail_top and avail_left) {
                            var s: i32 = 4;
                            for (0..4) |i| s += @as(i32, plane[(y - 1) * stride + x + 4 + i]) + @as(i32, plane[(y + 4 + i) * stride + (x - 1)]);
                            dc = @intCast(s >> 3);
                        } else if (avail_top) {
                            var s: i32 = 2;
                            for (0..4) |i| s += plane[(y - 1) * stride + x + 4 + i];
                            dc = @intCast(s >> 2);
                        } else if (avail_left) {
                            var s: i32 = 2;
                            for (0..4) |i| s += plane[(y + 4 + i) * stride + (x - 1)];
                            dc = @intCast(s >> 2);
                        }
                    }
                    for (0..4) |r| {
                        @memset(plane[(y + qy * 4 + r) * stride + (x + qx * 4) ..][0..4], dc);
                    }
                }
            }
        },
        1 => { // Horizontal
            for (0..8) |r| {
                const v = if (avail_left) plane[(y + r) * stride + (x - 1)] else 128;
                @memset(plane[(y + r) * stride + x ..][0..8], v);
            }
        },
        2 => { // Vertical
            if (avail_top) {
                const top_row = plane[(y - 1) * stride + x ..][0..8];
                for (0..8) |r| {
                    @memcpy(plane[(y + r) * stride + x ..][0..8], top_row);
                }
            } else {
                for (0..8) |r| @memset(plane[(y + r) * stride + x ..][0..8], 128);
            }
        },
        3 => { // Plane
            if (!avail_top or !avail_left) {
                for (0..8) |r| @memset(plane[(y + r) * stride + x ..][0..8], 128);
                return;
            }
            var h_sum: i32 = 0;
            var v_sum: i32 = 0;
            const tl: i32 = if (avail_top_left) plane[(y - 1) * stride + (x - 1)] else 128;
            for (0..4) |i| {
                const factor: i32 = @intCast(i + 1);
                const t_right: i32 = plane[(y - 1) * stride + x + 4 + i];
                const t_left: i32 = if (i == 3) tl else plane[(y - 1) * stride + x + 2 - i];
                h_sum += factor * (t_right - t_left);

                const l_bot: i32 = plane[(y + 4 + i) * stride + (x - 1)];
                const l_top: i32 = if (i == 3) tl else plane[(y + 2 - i) * stride + (x - 1)];
                v_sum += factor * (l_bot - l_top);
            }
            const a: i32 = 16 * (@as(i32, plane[(y + 7) * stride + (x - 1)]) + @as(i32, plane[(y - 1) * stride + x + 7]));
            const b: i32 = (34 * h_sum + 32) >> 6;
            const c: i32 = (34 * v_sum + 32) >> 6;
            for (0..8) |r| {
                for (0..8) |col| {
                    const val = (a + b * (@as(i32, @intCast(col)) - 3) + c * (@as(i32, @intCast(r)) - 3) + 16) >> 5;
                    plane[(y + r) * stride + (x + col)] = clipU8(val);
                }
            }
        },
        else => {},
    }
}
