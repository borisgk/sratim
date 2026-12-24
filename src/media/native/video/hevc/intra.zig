const std = @import("std");

/// ITU-T H.265 Table 8-5: intraPredAngle for modes 2..34 (indexed by mode).
const INTRA_PRED_ANGLE = [35]i32{
    0,   0,
    32,  26,  21,  17,  13,  9,   5,   2,   0,   -2,  -5,  -9,  -13, -17, -21, -26,
    -32, -26, -21, -17, -13, -9,  -5,  -2,  0,   2,   5,   9,   13,  17,  21,  26,  32,
};

/// ITU-T H.265 Table 8-6: invAngle for modes 11..25 (round(256 * 32 / intraPredAngle)).
fn invAngle(mode: u8) i32 {
    return switch (mode) {
        11, 25 => -4096,
        12, 24 => -1638,
        13, 23 => -910,
        14, 22 => -630,
        15, 21 => -482,
        16, 20 => -390,
        17, 19 => -315,
        18 => -256,
        else => 0,
    };
}

/// ITU-T H.265 Table 8-3: intraHorVerDistThres[log2_tb_size - 2] (4x4, 8x8, 16x16, 32x32).
const INTRA_FILTER_THRES = [4]i32{ 10, 7, 1, 0 };

/// ITU-T H.265 Table 8-10: 32x32 IDCT transform matrix (subsampled for 4x4, 8x8, 16x16).
/// Row k = frequency k (0..31), Col n = spatial sample n (0..31).
const IDCT_32 = [32][32]i8{
    .{ 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64 },
    .{ 90, 90, 88, 85, 82, 78, 73, 67, 61, 54, 46, 38, 31, 22, 13, 4, -4, -13, -22, -31, -38, -46, -54, -61, -67, -73, -78, -82, -85, -88, -90, -90 },
    .{ 90, 87, 80, 70, 57, 43, 25, 9, -9, -25, -43, -57, -70, -80, -87, -90, -90, -87, -80, -70, -57, -43, -25, -9, 9, 25, 43, 57, 70, 80, 87, 90 },
    .{ 90, 82, 67, 46, 22, -4, -31, -54, -73, -85, -90, -88, -78, -61, -38, -13, 13, 38, 61, 78, 88, 90, 85, 73, 54, 31, 4, -22, -46, -67, -82, -90 },
    .{ 89, 75, 50, 18, -18, -50, -75, -89, -89, -75, -50, -18, 18, 50, 75, 89, 89, 75, 50, 18, -18, -50, -75, -89, -89, -75, -50, -18, 18, 50, 75, 89 },
    .{ 88, 67, 31, -13, -54, -82, -90, -78, -46, -4, 38, 73, 90, 85, 61, 22, -22, -61, -85, -90, -73, -38, 4, 46, 78, 90, 82, 54, 13, -31, -67, -88 },
    .{ 87, 57, 9, -43, -80, -90, -70, -25, 25, 70, 90, 80, 43, -9, -57, -87, -87, -57, -9, 43, 80, 90, 70, 25, -25, -70, -90, -80, -43, 9, 57, 87 },
    .{ 85, 46, -13, -67, -90, -73, -22, 38, 82, 88, 54, -4, -61, -90, -78, -31, 31, 78, 90, 61, 4, -54, -88, -82, -38, 22, 73, 90, 67, 13, -46, -85 },
    .{ 83, 36, -36, -83, -83, -36, 36, 83, 83, 36, -36, -83, -83, -36, 36, 83, 83, 36, -36, -83, -83, -36, 36, 83, 83, 36, -36, -83, -83, -36, 36, 83 },
    .{ 82, 22, -54, -90, -61, 13, 78, 85, 31, -46, -90, -67, 4, 73, 88, 38, -38, -88, -73, -4, 67, 90, 46, -31, -85, -78, -13, 61, 90, 54, -22, -82 },
    .{ 80, 9, -70, -87, -25, 57, 90, 43, -43, -90, -57, 25, 87, 70, -9, -80, -80, -9, 70, 87, 25, -57, -90, -43, 43, 90, 57, -25, -87, -70, 9, 80 },
    .{ 78, -4, -82, -73, 13, 85, 67, -22, -88, -61, 31, 90, 54, -38, -90, -46, 46, 90, 38, -54, -90, -31, 61, 88, 22, -67, -85, -13, 73, 82, 4, -78 },
    .{ 75, -18, -89, -50, 50, 89, 18, -75, -75, 18, 89, 50, -50, -89, -18, 75, 75, -18, -89, -50, 50, 89, 18, -75, -75, 18, 89, 50, -50, -89, -18, 75 },
    .{ 73, -31, -90, -22, 78, 67, -38, -90, -13, 82, 61, -46, -88, -4, 85, 54, -54, -85, 4, 88, 46, -61, -82, 13, 90, 38, -67, -78, 22, 90, 31, -73 },
    .{ 70, -43, -87, 9, 90, 25, -80, -57, 57, 80, -25, -90, -9, 87, 43, -70, -70, 43, 87, -9, -90, -25, 80, 57, -57, -80, 25, 90, 9, -87, -43, 70 },
    .{ 67, -54, -78, 38, 85, -22, -90, 4, 90, 13, -88, -31, 82, 46, -73, -61, 61, 73, -46, -82, 31, 88, -13, -90, -4, 90, 22, -85, -38, 78, 54, -67 },
    .{ 64, -64, -64, 64, 64, -64, -64, 64, 64, -64, -64, 64, 64, -64, -64, 64, 64, -64, -64, 64, 64, -64, -64, 64, 64, -64, -64, 64, 64, -64, -64, 64 },
    .{ 61, -73, -46, 82, 31, -88, -13, 90, -4, -90, 22, 85, -38, -78, 54, 67, -67, -54, 78, 38, -85, -22, 90, 4, -90, 13, 88, -31, -82, 46, 73, -61 },
    .{ 57, -80, -25, 90, -9, -87, 43, 70, -70, -43, 87, 9, -90, 25, 80, -57, -57, 80, 25, -90, 9, 87, -43, -70, 70, 43, -87, -9, 90, -25, -80, 57 },
    .{ 54, -85, -4, 88, -46, -61, 82, 13, -90, 38, 67, -78, -22, 90, -31, -73, 73, 31, -90, 22, 78, -67, -38, 90, -13, -82, 61, 46, -88, 4, 85, -54 },
    .{ 50, -89, 18, 75, -75, -18, 89, -50, -50, 89, -18, -75, 75, 18, -89, 50, 50, -89, 18, 75, -75, -18, 89, -50, -50, 89, -18, -75, 75, 18, -89, 50 },
    .{ 46, -90, 38, 54, -90, 31, 61, -88, 22, 67, -85, 13, 73, -82, 4, 78, -78, -4, 82, -73, -13, 85, -67, -22, 88, -61, -31, 90, -54, -38, 90, -46 },
    .{ 43, -90, 57, 25, -87, 70, 9, -80, 80, -9, -70, 87, -25, -57, 90, -43, -43, 90, -57, -25, 87, -70, -9, 80, -80, 9, 70, -87, 25, 57, -90, 43 },
    .{ 38, -88, 73, -4, -67, 90, -46, -31, 85, -78, 13, 61, -90, 54, 22, -82, 82, -22, -54, 90, -61, -13, 78, -85, 31, 46, -90, 67, 4, -73, 88, -38 },
    .{ 36, -83, 83, -36, -36, 83, -83, 36, 36, -83, 83, -36, -36, 83, -83, 36, 36, -83, 83, -36, -36, 83, -83, 36, 36, -83, 83, -36, -36, 83, -83, 36 },
    .{ 31, -78, 90, -61, 4, 54, -88, 82, -38, -22, 73, -90, 67, -13, -46, 85, -85, 46, 13, -67, 90, -73, 22, 38, -82, 88, -54, -4, 61, -90, 78, -31 },
    .{ 25, -70, 90, -80, 43, 9, -57, 87, -87, 57, -9, -43, 80, -90, 70, -25, -25, 70, -90, 80, -43, -9, 57, -87, 87, -57, 9, 43, -80, 90, -70, 25 },
    .{ 22, -61, 85, -90, 73, -38, -4, 46, -78, 90, -82, 54, -13, -31, 67, -88, 88, -67, 31, 13, -54, 82, -90, 78, -46, 4, 38, -73, 90, -85, 61, -22 },
    .{ 18, -50, 75, -89, 89, -75, 50, -18, -18, 50, -75, 89, -89, 75, -50, 18, 18, -50, 75, -89, 89, -75, 50, -18, -18, 50, -75, 89, -89, 75, -50, 18 },
    .{ 13, -38, 61, -78, 88, -90, 85, -73, 54, -31, 4, 22, -46, 67, -82, 90, -90, 82, -67, 46, -22, -4, 31, -54, 73, -85, 90, -88, 78, -61, 38, -13 },
    .{ 9, -25, 43, -57, 70, -80, 87, -90, 90, -87, 80, -70, 57, -43, 25, -9, -9, 25, -43, 57, -70, 80, -87, 90, -90, 87, -80, 70, -57, 43, -25, 9 },
    .{ 4, -13, 22, -31, 38, -46, 54, -61, 67, -73, 78, -82, 85, -88, 90, -90, 90, -90, 88, -85, 82, -78, 73, -67, 61, -54, 46, -38, 31, -22, 13, -4 },
};

/// ITU-T H.265 §8.6.4.2: 4x4 DST matrix (for 4x4 intra luma blocks).
const DST_4 = [4][4]i8{
    .{ 29, 55, 74, 84 },
    .{ 74, 74, 0, -74 },
    .{ 84, -29, -74, 55 },
    .{ 55, -84, 74, -29 },
};

const LEVEL_SCALE = [6]i32{ 40, 45, 51, 57, 64, 72 };

/// ITU-T H.265 Table 8-10: Chroma QP mapping from qPi (for qPi in 30..43).
pub fn chromaQp(qpi: i32) i32 {
    if (qpi < 30) return qpi;
    if (qpi > 43) return qpi - 6;
    const tbl = [14]i32{ 29, 30, 31, 32, 33, 33, 34, 34, 35, 35, 36, 36, 37, 37 };
    return tbl[@intCast(qpi - 30)];
}

inline fn clipSample(v: i32, bit_depth: u8) u16 {
    const max_val: i32 = (@as(i32, 1) << @intCast(bit_depth)) - 1;
    return @intCast(std.math.clamp(v, 0, max_val));
}

/// Availability callback context for HEVC intra reference sample gathering.
/// `is_decoded` checks whether the pixel at (px, py) in luma/chroma coordinates is already reconstructed
/// in the same slice & tile.
pub const RefAvail = struct {
    pic_w: usize,
    pic_h: usize,
    tile_x0: usize,
    tile_y0: usize,
    tile_x1: usize,
    tile_y1: usize,
    /// Decoded block map (per 4x4 or min-unit) — true if decoded in current slice/tile.
    /// Indexed by (py >> shift) * map_stride + (px >> shift).
    decoded_map: []const bool,
    map_stride: usize,
    coord_shift: u5, // 2 for luma (4x4 units), 1 for chroma (2x2 units)

    pub fn isAvail(self: *const RefAvail, px: isize, py: isize) bool {
        if (px < @as(isize, @intCast(self.tile_x0)) or py < @as(isize, @intCast(self.tile_y0))) return false;
        if (px >= @as(isize, @intCast(self.tile_x1)) or py >= @as(isize, @intCast(self.tile_y1))) return false;
        if (px >= @as(isize, @intCast(self.pic_w)) or py >= @as(isize, @intCast(self.pic_h))) return false;
        const ux: usize = @intCast(px);
        const uy: usize = @intCast(py);
        return self.decoded_map[(uy >> self.coord_shift) * self.map_stride + (ux >> self.coord_shift)];
    }
};

/// ITU-T H.265 §8.4.4.2: Full 35-mode intra prediction (Planar, DC, Angular 2..34) for 8-bit & 10-bit.
pub fn predictIntra(
    plane: []u16,
    stride: usize,
    x0: usize,
    y0: usize,
    log2_tb_size: u5,
    mode: u8,
    c_idx: u8,
    bit_depth: u8,
    strong_intra_smoothing: bool,
    avail: *const RefAvail,
) void {
    const n: usize = @as(usize, 1) << log2_tb_size;
    const n2: usize = n * 2;
    const mid: i32 = @as(i32, 1) << @intCast(bit_depth - 1);

    // Reference arrays:
    // left[0..2*n]: left[0] = p[-1, -1], left[1..2*n] = p[-1, 0..2*n-1]
    // top[0..2*n]:  top[0]  = p[-1, -1], top[1..2*n]  = p[0..2*n-1, -1]
    var left_raw: [65]i32 = @splat(mid);
    var top_raw: [65]i32 = @splat(mid);
    var left_avail: [65]bool = @splat(false);
    var top_avail: [65]bool = @splat(false);

    const ix0: isize = @intCast(x0);
    const iy0: isize = @intCast(y0);

    var any_avail = false;
    // Left column (bottom to top: y = 2*n-1 down to 0)
    for (0..n2) |i| {
        if (avail.isAvail(ix0 - 1, iy0 + @as(isize, @intCast(i)))) {
            left_raw[1 + i] = plane[(y0 + i) * stride + (x0 - 1)];
            left_avail[1 + i] = true;
            any_avail = true;
        }
    }
    // Top-left corner (-1, -1)
    if (avail.isAvail(ix0 - 1, iy0 - 1)) {
        const tl: i32 = plane[(y0 - 1) * stride + (x0 - 1)];
        left_raw[0] = tl;
        top_raw[0] = tl;
        left_avail[0] = true;
        top_avail[0] = true;
        any_avail = true;
    }
    // Top row (left to right: x = 0..2*n-1)
    for (0..n2) |i| {
        if (avail.isAvail(ix0 + @as(isize, @intCast(i)), iy0 - 1)) {
            top_raw[1 + i] = plane[(y0 - 1) * stride + (x0 + i)];
            top_avail[1 + i] = true;
            any_avail = true;
        }
    }

    // §8.4.4.2.2 Reference sample substitution
    if (any_avail) {
        // Find first available sample scanning from bottom-left (left[2*n]) up to top-left (left[0]) then across top[1..2*n]
        var first_val: i32 = mid;
        var found = false;
        var idx: usize = n2;
        while (true) {
            if (left_avail[idx]) {
                first_val = left_raw[idx];
                found = true;
                break;
            }
            if (idx == 0) break;
            idx -= 1;
        }
        if (!found) {
            for (1..n2 + 1) |i| {
                if (top_avail[i]) {
                    first_val = top_raw[i];
                    break;
                }
            }
        }

        // Fill bottom-left to top-left
        var cur = first_val;
        idx = n2;
        while (true) {
            if (left_avail[idx]) {
                cur = left_raw[idx];
            } else {
                left_raw[idx] = cur;
            }
            if (idx == 0) break;
            idx -= 1;
        }
        top_raw[0] = left_raw[0];
        // Fill top[1..2*n]
        cur = top_raw[0];
        for (1..n2 + 1) |i| {
            if (top_avail[i]) {
                cur = top_raw[i];
            } else {
                top_raw[i] = cur;
            }
        }
    }

    // §8.4.4.2.3 Reference sample filtering
    var left = left_raw;
    var top = top_raw;
    if (c_idx == 0 and mode != 1 and n >= 8) {
        const min_dist: i32 = @min(@as(i32, @intCast(@abs(@as(i32, mode) - 10))), @as(i32, @intCast(@abs(@as(i32, mode) - 26))));
        const filter_flag = (mode == 0) or (min_dist > INTRA_FILTER_THRES[log2_tb_size - 2]);
        if (filter_flag) {
            const bi_int_flag = strong_intra_smoothing and n == 32 and
                (@abs(top_raw[0] + top_raw[64] - 2 * top_raw[32]) < (@as(i32, 1) << @intCast(bit_depth - 5))) and
                (@abs(left_raw[0] + left_raw[64] - 2 * left_raw[32]) < (@as(i32, 1) << @intCast(bit_depth - 5)));

            if (bi_int_flag) {
                for (1..64) |i| {
                    const ii: i32 = @intCast(i);
                    left[i] = ((64 - ii) * left_raw[0] + ii * left_raw[64] + 32) >> 6;
                    top[i] = ((64 - ii) * top_raw[0] + ii * top_raw[64] + 32) >> 6;
                }
            } else {
                top[0] = (left_raw[1] + 2 * top_raw[0] + top_raw[1] + 2) >> 2;
                left[0] = top[0];
                for (1..n2) |i| {
                    left[i] = (left_raw[i - 1] + 2 * left_raw[i] + left_raw[i + 1] + 2) >> 2;
                    top[i] = (top_raw[i - 1] + 2 * top_raw[i] + top_raw[i + 1] + 2) >> 2;
                }
            }
        }
    }

    // §8.4.4.2.4 - §8.4.4.2.6 Prediction
    if (mode == 0) {
        // Planar
        const tr = top[n + 1];
        const bl = left[n + 1];
        const shift: u5 = log2_tb_size + 1;
        const ni: i32 = @intCast(n);
        for (0..n) |y| {
            const yi: i32 = @intCast(y);
            for (0..n) |x| {
                const xi: i32 = @intCast(x);
                const val = ((ni - 1 - xi) * left[1 + y] + (xi + 1) * tr +
                    (ni - 1 - yi) * top[1 + x] + (yi + 1) * bl + ni) >> shift;
                plane[(y0 + y) * stride + (x0 + x)] = clipSample(val, bit_depth);
            }
        }
    } else if (mode == 1) {
        // DC
        var sum: i32 = @intCast(n);
        for (0..n) |i| sum += left[1 + i] + top[1 + i];
        const dc: i32 = sum >> (log2_tb_size + 1);
        const dc_u16 = clipSample(dc, bit_depth);
        for (0..n) |y| {
            for (0..n) |x| {
                plane[(y0 + y) * stride + (x0 + x)] = dc_u16;
            }
        }
        // DC boundary filtering for luma < 32
        if (c_idx == 0 and n < 32) {
            plane[y0 * stride + x0] = clipSample((left[1] + 2 * dc + top[1] + 2) >> 2, bit_depth);
            for (1..n) |x| {
                plane[y0 * stride + (x0 + x)] = clipSample((top[1 + x] + 3 * dc + 2) >> 2, bit_depth);
            }
            for (1..n) |y| {
                plane[(y0 + y) * stride + x0] = clipSample((left[1 + y] + 3 * dc + 2) >> 2, bit_depth);
            }
        }
    } else {
        // Angular modes 2..34
        const angle = INTRA_PRED_ANGLE[mode];
        const is_ver = mode >= 18;

        // Build extended 1D reference array ref[0..3*n+1], where logical index 0 is at offset `n` (ref[n] = top[0])
        var ref: [97]i32 = @splat(mid);
        const ref_origin: usize = n;
        if (is_ver) {
            for (0..n + 1) |i| ref[ref_origin + i] = top[i];
            if (angle < 0) {
                const inv_a = invAngle(mode);
                const min_idx: isize = (@as(isize, @intCast(n)) * angle) >> 5;
                if (min_idx < -1) {
                    var x: isize = min_idx;
                    while (x <= -1) : (x += 1) {
                        const src_i: usize = @intCast((x * inv_a + 128) >> 8);
                        ref[@intCast(@as(isize, @intCast(ref_origin)) + x)] = left[src_i];
                    }
                }
            } else {
                for (n + 1..n2 + 1) |i| ref[ref_origin + i] = top[i];
            }

            for (0..n) |y| {
                const disp = (@as(i32, @intCast(y + 1)) * angle);
                const i_idx: isize = disp >> 5;
                const i_fact: i32 = disp & 31;
                for (0..n) |x| {
                    const r_pos: usize = @intCast(@as(isize, @intCast(ref_origin + x + 1)) + i_idx);
                    var val: i32 = if (i_fact != 0)
                        ((32 - i_fact) * ref[r_pos] + i_fact * ref[r_pos + 1] + 16) >> 5
                    else
                        ref[r_pos];
                    if (mode == 26 and c_idx == 0 and n < 32 and x == 0) {
                        val = top[1] + ((left[1 + y] - top[0]) >> 1);
                    }
                    plane[(y0 + y) * stride + (x0 + x)] = clipSample(val, bit_depth);
                }
            }
        } else {
            // Horizontal-ish modes (2..17)
            for (0..n + 1) |i| ref[ref_origin + i] = left[i];
            if (angle < 0) {
                const inv_a = invAngle(mode);
                const min_idx: isize = (@as(isize, @intCast(n)) * angle) >> 5;
                if (min_idx < -1) {
                    var y: isize = min_idx;
                    while (y <= -1) : (y += 1) {
                        const src_i: usize = @intCast((y * inv_a + 128) >> 8);
                        ref[@intCast(@as(isize, @intCast(ref_origin)) + y)] = top[src_i];
                    }
                }
            } else {
                for (n + 1..n2 + 1) |i| ref[ref_origin + i] = left[i];
            }

            for (0..n) |x| {
                const disp = (@as(i32, @intCast(x + 1)) * angle);
                const i_idx: isize = disp >> 5;
                const i_fact: i32 = disp & 31;
                for (0..n) |y| {
                    const r_pos: usize = @intCast(@as(isize, @intCast(ref_origin + y + 1)) + i_idx);
                    var val: i32 = if (i_fact != 0)
                        ((32 - i_fact) * ref[r_pos] + i_fact * ref[r_pos + 1] + 16) >> 5
                    else
                        ref[r_pos];
                    if (mode == 10 and c_idx == 0 and n < 32 and y == 0) {
                        val = left[1] + ((top[1 + x] - left[0]) >> 1);
                    }
                    plane[(y0 + y) * stride + (x0 + x)] = clipSample(val, bit_depth);
                }
            }
        }
    }
}

/// Dequantizes a `N x N` HEVC transform block, applies 2D inverse transform (4x4 DST for intra luma,
/// or 4x4/8x8/16x16/32x32 IDCT, or transform skip), and adds the residual to `plane` at (x0, y0).
pub fn dequantAndInvTransformAdd(
    coeffs: []const i32, // N*N raster-order quantized transform coefficients
    log2_tb_size: u5,
    qp: i32,
    c_idx: u8,
    bit_depth: u8,
    transform_skip: bool,
    transquant_bypass: bool,
    plane: []u16,
    stride: usize,
    x0: usize,
    y0: usize,
) void {
    const n: usize = @as(usize, 1) << log2_tb_size;
    const nn = n * n;

    if (transquant_bypass) {
        for (0..n) |y| {
            for (0..n) |x| {
                const p_idx = (y0 + y) * stride + (x0 + x);
                plane[p_idx] = clipSample(@as(i32, plane[p_idx]) + coeffs[y * n + x], bit_depth);
            }
        }
        return;
    }

    // 1. Dequantize into d[0..nn]
    var d: [1024]i32 = @splat(0);
    const q_div6: u6 = @intCast(@divFloor(qp, 6));
    const q_rem6: usize = @intCast(@mod(qp, 6));
    const bd_shift: u6 = @as(u6, @intCast(bit_depth)) + @as(u6, log2_tb_size) - 5;
    const scale: i64 = @as(i64, LEVEL_SCALE[q_rem6]) * 16;
    const round: i64 = @as(i64, 1) << @intCast(bd_shift - 1);

    for (0..nn) |i| {
        const c = coeffs[i];
        if (c == 0) continue;
        const scaled: i64 = ((@as(i64, c) * scale) << q_div6) + round;
        d[i] = @intCast(std.math.clamp(scaled >> bd_shift, -32768, 32767));
    }

    // 2. Transform skip path
    if (transform_skip) {
        const shift: u5 = @intCast(13 - bit_depth);
        const rnd: i32 = @as(i32, 1) << (shift - 1);
        for (0..n) |y| {
            for (0..n) |x| {
                const res = (d[y * n + x] + rnd) >> shift;
                const p_idx = (y0 + y) * stride + (x0 + x);
                plane[p_idx] = clipSample(@as(i32, plane[p_idx]) + res, bit_depth);
            }
        }
        return;
    }

    // 3. 2D Inverse Transform: Pass 1 = Vertical (columns), Pass 2 = Horizontal (rows)
    var tmp: [1024]i32 = @splat(0);
    const shift2: u5 = @intCast(20 - bit_depth);
    const round2: i32 = @as(i32, 1) << (shift2 - 1);

    if (n == 4 and c_idx == 0) {
        // 4x4 DST (Intra Luma)
        for (0..4) |col| {
            const c0 = d[0 * 4 + col];
            const c1 = d[1 * 4 + col];
            const c2 = d[2 * 4 + col];
            const c3 = d[3 * 4 + col];
            if ((c0 | c1 | c2 | c3) == 0) continue;
            for (0..4) |row| {
                const s = @as(i32, DST_4[0][row]) * c0 + @as(i32, DST_4[1][row]) * c1 +
                    @as(i32, DST_4[2][row]) * c2 + @as(i32, DST_4[3][row]) * c3;
                tmp[row * 4 + col] = std.math.clamp((s + 64) >> 7, -32768, 32767);
            }
        }
        for (0..4) |row| {
            const r0 = tmp[row * 4 + 0];
            const r1 = tmp[row * 4 + 1];
            const r2 = tmp[row * 4 + 2];
            const r3 = tmp[row * 4 + 3];
            for (0..4) |col| {
                const s = @as(i32, DST_4[0][col]) * r0 + @as(i32, DST_4[1][col]) * r1 +
                    @as(i32, DST_4[2][col]) * r2 + @as(i32, DST_4[3][col]) * r3;
                const res = (s + round2) >> shift2;
                const p_idx = (y0 + row) * stride + (x0 + col);
                plane[p_idx] = clipSample(@as(i32, plane[p_idx]) + res, bit_depth);
            }
        }
    } else {
        // N x N IDCT (4x4, 8x8, 16x16, 32x32) via Table 8-10 matrix with frequency stride 32/N
        const freq_step: usize = 32 / n;

        // Pass 1: Vertical (along columns)
        for (0..n) |col| {
            // Skip all-zero columns quickly
            var any_nz = false;
            for (0..n) |k| {
                if (d[k * n + col] != 0) {
                    any_nz = true;
                    break;
                }
            }
            if (!any_nz) continue;

            for (0..n) |row| {
                var sum: i32 = 0;
                for (0..n) |k| {
                    const ck = d[k * n + col];
                    if (ck != 0) {
                        sum += @as(i32, IDCT_32[k * freq_step][row]) * ck;
                    }
                }
                tmp[row * n + col] = std.math.clamp((sum + 64) >> 7, -32768, 32767);
            }
        }

        // Pass 2: Horizontal (along rows) + add to prediction
        for (0..n) |row| {
            const row_base = row * n;
            for (0..n) |col| {
                var sum: i32 = 0;
                for (0..n) |k| {
                    const tk = tmp[row_base + k];
                    if (tk != 0) {
                        sum += @as(i32, IDCT_32[k * freq_step][col]) * tk;
                    }
                }
                const res = (sum + round2) >> shift2;
                const p_idx = (y0 + row) * stride + (x0 + col);
                plane[p_idx] = clipSample(@as(i32, plane[p_idx]) + res, bit_depth);
            }
        }
    }
}
