const std = @import("std");
const common = @import("../common.zig");
const yuv = @import("../yuv.zig");
const ps_mod = @import("param_sets.zig");
const cabac_mod = @import("cabac.zig");
const intra = @import("intra.zig");

const BitReader = ps_mod.BitReader;
const HevcSps = ps_mod.HevcSps;
const HevcPps = ps_mod.HevcPps;
const HevcCabac = cabac_mod.HevcCabac;

/// ITU-T H.265 Table 9-39: ctxIdxMap for 4x4 sig_coeff_flag.
const CTX_IDX_MAP_4X4 = [16]u8{
    0, 1, 4, 5,
    2, 3, 4, 5,
    6, 6, 8, 8,
    7, 7, 8, 8,
};

/// 4x4 scan tables: [scan_idx][pos] -> (x, y) where scan_idx: 0=diag, 1=horiz, 2=vert.
const Pos2 = struct { x: u8, y: u8 };

const SCAN_4X4_DIAG = [16]Pos2{
    .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 1 }, .{ .x = 1, .y = 0 }, .{ .x = 0, .y = 2 },
    .{ .x = 1, .y = 1 }, .{ .x = 2, .y = 0 }, .{ .x = 0, .y = 3 }, .{ .x = 1, .y = 2 },
    .{ .x = 2, .y = 1 }, .{ .x = 3, .y = 0 }, .{ .x = 1, .y = 3 }, .{ .x = 2, .y = 2 },
    .{ .x = 3, .y = 1 }, .{ .x = 2, .y = 3 }, .{ .x = 3, .y = 2 }, .{ .x = 3, .y = 3 },
};

const SCAN_4X4_HORIZ = [16]Pos2{
    .{ .x = 0, .y = 0 }, .{ .x = 1, .y = 0 }, .{ .x = 2, .y = 0 }, .{ .x = 3, .y = 0 },
    .{ .x = 0, .y = 1 }, .{ .x = 1, .y = 1 }, .{ .x = 2, .y = 1 }, .{ .x = 3, .y = 1 },
    .{ .x = 0, .y = 2 }, .{ .x = 1, .y = 2 }, .{ .x = 2, .y = 2 }, .{ .x = 3, .y = 2 },
    .{ .x = 0, .y = 3 }, .{ .x = 1, .y = 3 }, .{ .x = 2, .y = 3 }, .{ .x = 3, .y = 3 },
};

const SCAN_4X4_VERT = [16]Pos2{
    .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 1 }, .{ .x = 0, .y = 2 }, .{ .x = 0, .y = 3 },
    .{ .x = 1, .y = 0 }, .{ .x = 1, .y = 1 }, .{ .x = 1, .y = 2 }, .{ .x = 1, .y = 3 },
    .{ .x = 2, .y = 0 }, .{ .x = 2, .y = 1 }, .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 3 },
    .{ .x = 3, .y = 0 }, .{ .x = 3, .y = 1 }, .{ .x = 3, .y = 2 }, .{ .x = 3, .y = 3 },
};

fn comptimeBuildDiagScan(comptime size: usize) [64]Pos2 {
    var out: [64]Pos2 = @splat(.{ .x = 0, .y = 0 });
    var idx: usize = 0;
    var diag: usize = 0;
    while (diag < 2 * size - 1) : (diag += 1) {
        var y: isize = @min(@as(isize, @intCast(diag)), @as(isize, @intCast(size - 1)));
        while (y >= 0) : (y -= 1) {
            const x: isize = @as(isize, @intCast(diag)) - y;
            if (x >= 0 and x < @as(isize, @intCast(size))) {
                out[idx] = .{ .x = @intCast(x), .y = @intCast(y) };
                idx += 1;
            }
        }
    }
    return out;
}

fn comptimeBuildSubblockScan(comptime cg_size: usize, comptime scan_idx: u8) [64]Pos2 {
    var out: [64]Pos2 = @splat(.{ .x = 0, .y = 0 });
    if (scan_idx == 1) {
        var idx: usize = 0;
        for (0..cg_size) |y| {
            for (0..cg_size) |x| {
                out[idx] = .{ .x = @intCast(x), .y = @intCast(y) };
                idx += 1;
            }
        }
    } else if (scan_idx == 2) {
        var idx: usize = 0;
        for (0..cg_size) |x| {
            for (0..cg_size) |y| {
                out[idx] = .{ .x = @intCast(x), .y = @intCast(y) };
                idx += 1;
            }
        }
    } else {
        out = comptimeBuildDiagScan(cg_size);
    }
    return out;
}

/// Comptime-generated forward sub-block scan orders: `[cg_log2][scan_idx][idx] -> Pos2`.
const CG_SCAN: [4][3][64]Pos2 = blk: {
    @setEvalBranchQuota(20000);
    var t: [4][3][64]Pos2 = undefined;
    for (0..4) |cg_log2| {
        const cg_size: usize = @as(usize, 1) << @intCast(cg_log2);
        for (0..3) |sidx| {
            t[cg_log2][sidx] = comptimeBuildSubblockScan(cg_size, @intCast(sidx));
        }
    }
    break :blk t;
};

/// Comptime-generated inverse sub-block scan LUT: `[cg_log2][scan_idx][y * cg_size + x] -> idx`.
const CG_INV_SCAN: [4][3][64]u8 = blk: {
    var t: [4][3][64]u8 = @splat(@splat(@splat(0)));
    for (0..4) |cg_log2| {
        const cg_size: usize = @as(usize, 1) << @intCast(cg_log2);
        const num = cg_size * cg_size;
        for (0..3) |sidx| {
            for (0..num) |i| {
                const p = CG_SCAN[cg_log2][sidx][i];
                t[cg_log2][sidx][@as(usize, p.y) * cg_size + @as(usize, p.x)] = @intCast(i);
            }
        }
    }
    break :blk t;
};

/// Comptime-generated inverse 4x4 coefficient scan LUT: `[scan_idx][y * 4 + x] -> idx`.
const COEFF_INV_SCAN: [3][16]u8 = blk: {
    var t: [3][16]u8 = @splat(@splat(0));
    const tables = [3]*const [16]Pos2{ &SCAN_4X4_DIAG, &SCAN_4X4_HORIZ, &SCAN_4X4_VERT };
    for (0..3) |sidx| {
        for (0..16) |i| {
            const p = tables[sidx][i];
            t[sidx][@as(usize, p.y) * 4 + @as(usize, p.x)] = @intCast(i);
        }
    }
    break :blk t;
};

inline fn ceilLog2(v: usize) u5 {
    return @intCast(common.ceilLog2(v));
}

const SliceCtx = struct {
    sps: *const HevcSps,
    pps: *const HevcPps,
    cabac: HevcCabac,
    slice_qp_y: i32,
    slice_cb_qp_offset: i32,
    slice_cr_qp_offset: i32,
    slice_sao_luma: bool,
    slice_sao_chroma: bool,

    // Frame planes (coded dimensions)
    y_plane: []u16,
    u_plane: []u16,
    v_plane: []u16,
    y_stride: usize,
    c_stride: usize,

    // Per-min-CB (minCbSize) coding tree depth & intra luma pred mode (per 4x4 block!)
    ct_depth: []u8, // indexed by (y >> min_cb_log2) * min_cb_w + (x >> min_cb_log2)
    min_cb_w: usize,
    min_cb_log2: u5,

    intra_mode_y: []u8, // indexed by (y >> 2) * b4_w + (x >> 2)
    decoded_luma_4x4: []bool, // indexed by (y >> 2) * b4_w + (x >> 2)
    decoded_chroma_2x2: []bool, // indexed by (cy >> 1) * b4_w + (cx >> 1) (note: chroma 2x2 has same grid size as luma 4x4!)
    b4_w: usize,

    // Quantization group QP state
    cur_qp_y: i32,
    qg_pred_qp: i32 = 26,
    qg_x: isize = -1,
    qg_y: isize = -1,
    is_cu_qp_delta_coded: bool = false,
    qp_y_grid: []i32, // indexed by (y >> min_cb_log2) * min_cb_w + (x >> min_cb_log2)

    // Current tile bounds (in luma pixels)
    tile_x0: usize = 0,
    tile_y0: usize = 0,
    tile_x1: usize = 0,
    tile_y1: usize = 0,

    fn setCtDepth(self: *SliceCtx, x0: usize, y0: usize, size: usize, depth: u8) void {
        const bx0 = x0 >> self.min_cb_log2;
        const by0 = y0 >> self.min_cb_log2;
        const cnt = @max(1, size >> self.min_cb_log2);
        const max_y = (self.sps.pic_height_in_luma_samples + (@as(usize, 1) << self.min_cb_log2) - 1) >> self.min_cb_log2;
        for (by0..@min(by0 + cnt, max_y)) |by| {
            for (bx0..@min(bx0 + cnt, self.min_cb_w)) |bx| {
                self.ct_depth[by * self.min_cb_w + bx] = depth;
            }
        }
    }

    fn setQpGrid(self: *SliceCtx, x0: usize, y0: usize, size: usize, qp: i32) void {
        const bx0 = x0 >> self.min_cb_log2;
        const by0 = y0 >> self.min_cb_log2;
        const cnt = @max(1, size >> self.min_cb_log2);
        const max_y = (self.sps.pic_height_in_luma_samples + (@as(usize, 1) << self.min_cb_log2) - 1) >> self.min_cb_log2;
        for (by0..@min(by0 + cnt, max_y)) |by| {
            for (bx0..@min(bx0 + cnt, self.min_cb_w)) |bx| {
                self.qp_y_grid[by * self.min_cb_w + bx] = qp;
            }
        }
    }

    fn setIntraModeY(self: *SliceCtx, x0: usize, y0: usize, size: usize, mode: u8) void {
        const bx0 = x0 >> 2;
        const by0 = y0 >> 2;
        const cnt = @max(1, size >> 2);
        const max_y = (self.sps.pic_height_in_luma_samples + 3) >> 2;
        for (by0..@min(by0 + cnt, max_y)) |by| {
            for (bx0..@min(bx0 + cnt, self.b4_w)) |bx| {
                self.intra_mode_y[by * self.b4_w + bx] = mode;
            }
        }
    }

    fn markDecodedLuma(self: *SliceCtx, x0: usize, y0: usize, size: usize) void {
        const bx0 = x0 >> 2;
        const by0 = y0 >> 2;
        const cnt = @max(1, size >> 2);
        const max_y = (self.sps.pic_height_in_luma_samples + 3) >> 2;
        for (by0..@min(by0 + cnt, max_y)) |by| {
            for (bx0..@min(bx0 + cnt, self.b4_w)) |bx| {
                self.decoded_luma_4x4[by * self.b4_w + bx] = true;
            }
        }
    }

    fn markDecodedChroma(self: *SliceCtx, cx0: usize, cy0: usize, c_size: usize) void {
        const bx0 = cx0 >> 1;
        const by0 = cy0 >> 1;
        const cnt = @max(1, c_size >> 1);
        const max_y = (self.sps.pic_height_in_luma_samples + 3) >> 2;
        for (by0..@min(by0 + cnt, max_y)) |by| {
            for (bx0..@min(bx0 + cnt, self.b4_w)) |bx| {
                self.decoded_chroma_2x2[by * self.b4_w + bx] = true;
            }
        }
    }

    fn deriveMpmCandidates(self: *const SliceCtx, x0: usize, y0: usize) [3]u8 {
        const ctb_mask = self.sps.ctbSize() - 1;
        const left_avail = x0 > self.tile_x0;
        // ITU-T H.265 §8.4.2: above neighbor is unavailable if on the top boundary of a CTB row.
        const top_avail = (y0 & ctb_mask) != 0 and y0 > self.tile_y0;

        const cand_a: u8 = if (left_avail) self.intra_mode_y[(y0 >> 2) * self.b4_w + ((x0 - 1) >> 2)] else 1;
        const cand_b: u8 = if (top_avail) self.intra_mode_y[((y0 - 1) >> 2) * self.b4_w + (x0 >> 2)] else 1;

        if (cand_a == cand_b) {
            if (cand_a < 2) {
                return .{ 0, 1, 26 };
            } else {
                return .{
                    cand_a,
                    @intCast(2 + ((@as(u16, cand_a) + 29) % 32)),
                    @intCast(2 + ((@as(u16, cand_a) - 1) % 32)),
                };
            }
        } else {
            const c2: u8 = if (cand_a != 0 and cand_b != 0)
                0
            else if (cand_a != 1 and cand_b != 1)
                1
            else
                26;
            return .{ cand_a, cand_b, c2 };
        }
    }

    fn getPredictedQp(self: *const SliceCtx, x_qg: usize, y_qg: usize) i32 {
        const ctb_log2 = self.sps.ctbLog2Size();
        const ctb_x = x_qg >> ctb_log2;
        const ctb_y = y_qg >> ctb_log2;

        const qpy_prev = self.cur_qp_y;
        const qpy_a: i32 = if (x_qg > self.tile_x0 and ((x_qg - 1) >> ctb_log2) == ctb_x)
            self.qp_y_grid[(y_qg >> self.min_cb_log2) * self.min_cb_w + ((x_qg - 1) >> self.min_cb_log2)]
        else
            qpy_prev;

        const qpy_b: i32 = if (y_qg > self.tile_y0 and ((y_qg - 1) >> ctb_log2) == ctb_y)
            self.qp_y_grid[((y_qg - 1) >> self.min_cb_log2) * self.min_cb_w + (x_qg >> self.min_cb_log2)]
        else
            qpy_prev;

        return (qpy_a + qpy_b + 1) >> 1;
    }

    fn parseSaoCtu(self: *SliceCtx, rx: usize, ry: usize, tile_col_x0: usize, tile_row_y0: usize) void {
        if (!self.slice_sao_luma and !self.slice_sao_chroma) return;

        var merge_left = false;
        var merge_up = false;
        if (rx > tile_col_x0) {
            merge_left = self.cabac.decodeDecision(cabac_mod.CTX_SAO_MERGE) == 1;
        }
        if (ry > tile_row_y0 and !merge_left) {
            merge_up = self.cabac.decodeDecision(cabac_mod.CTX_SAO_MERGE) == 1;
        }
        if (merge_left or merge_up) return;

        var chroma_type_idx: u8 = 0;
        for (0..3) |c_idx| {
            if ((c_idx == 0 and !self.slice_sao_luma) or (c_idx > 0 and !self.slice_sao_chroma)) continue;
            var type_idx: u8 = chroma_type_idx;
            if (c_idx == 0 or c_idx == 1) {
                if (self.cabac.decodeDecision(cabac_mod.CTX_SAO_TYPE) == 0) {
                    type_idx = 0;
                } else {
                    type_idx = 1 + @as(u8, self.cabac.decodeBypass());
                }
                if (c_idx == 1) chroma_type_idx = type_idx;
            }
            if (type_idx == 0) continue;

            const bd: u8 = if (c_idx == 0) self.sps.bit_depth_luma else self.sps.bit_depth_chroma;
            const c_max: u32 = (@as(u32, 1) << @intCast(@min(bd, 10) - 5)) - 1;
            var offsets: [4]u32 = @splat(0);
            for (0..4) |i| {
                offsets[i] = self.cabac.decodeBypassTU(c_max);
            }
            if (type_idx == 1) {
                for (0..4) |i| {
                    if (offsets[i] != 0) _ = self.cabac.decodeBypass(); // sign
                }
                _ = self.cabac.decodeBypassBits(5); // sao_band_position
            } else if (c_idx == 0 or c_idx == 1) {
                _ = self.cabac.decodeBypassBits(2); // sao_eo_class
            }
        }
    }

    fn decodeCodingQuadtree(self: *SliceCtx, x0: usize, y0: usize, log2_cb_size: u5, cqt_depth: u8) !void {
        const cb_size: usize = @as(usize, 1) << log2_cb_size;
        const pic_w = self.sps.pic_width_in_luma_samples;
        const pic_h = self.sps.pic_height_in_luma_samples;

        const split_cu: bool = if (x0 + cb_size <= pic_w and y0 + cb_size <= pic_h and log2_cb_size > self.sps.log2_min_luma_cb_size) blk: {
            var ctx_inc: usize = 0;
            if (x0 > self.tile_x0) {
                const l_depth = self.ct_depth[(y0 >> self.min_cb_log2) * self.min_cb_w + ((x0 - 1) >> self.min_cb_log2)];
                if (l_depth > cqt_depth) ctx_inc += 1;
            }
            if (y0 > self.tile_y0) {
                const t_depth = self.ct_depth[((y0 - 1) >> self.min_cb_log2) * self.min_cb_w + (x0 >> self.min_cb_log2)];
                if (t_depth > cqt_depth) ctx_inc += 1;
            }
            break :blk self.cabac.decodeDecision(cabac_mod.CTX_SPLIT_CU + ctx_inc) == 1;
        } else (log2_cb_size > self.sps.log2_min_luma_cb_size);

        if (self.pps.cu_qp_delta_enabled_flag and cqt_depth <= self.pps.diff_cu_qp_delta_depth) {
            self.is_cu_qp_delta_coded = false;
            self.qg_x = @intCast(x0);
            self.qg_y = @intCast(y0);
            self.qg_pred_qp = self.getPredictedQp(x0, y0);
        }

        if (split_cu) {
            const half = cb_size >> 1;
            const child_log2 = log2_cb_size - 1;
            try self.decodeCodingQuadtree(x0, y0, child_log2, cqt_depth + 1);
            if (x0 + half < pic_w) try self.decodeCodingQuadtree(x0 + half, y0, child_log2, cqt_depth + 1);
            if (y0 + half < pic_h) try self.decodeCodingQuadtree(x0, y0 + half, child_log2, cqt_depth + 1);
            if (x0 + half < pic_w and y0 + half < pic_h) try self.decodeCodingQuadtree(x0 + half, y0 + half, child_log2, cqt_depth + 1);
        } else {
            self.setCtDepth(x0, y0, cb_size, cqt_depth);
            try self.decodeCodingUnit(x0, y0, log2_cb_size);
        }
    }

    fn decodeCodingUnit(self: *SliceCtx, x0: usize, y0: usize, log2_cb_size: u5) !void {
        const cb_size: usize = @as(usize, 1) << log2_cb_size;

        var transquant_bypass = false;
        if (self.pps.transquant_bypass_enabled_flag) {
            transquant_bypass = self.cabac.decodeDecision(cabac_mod.CTX_TRANSQUANT_BYPASS) == 1;
        }

        // In I-slices, pred_mode is always MODE_INTRA.
        // part_mode is signaled only when log2_cb_size == log2_min_luma_cb_size (0 = NxN, 1 = 2Nx2N).
        var is_nxn = false;
        if (log2_cb_size == self.sps.log2_min_luma_cb_size) {
            is_nxn = self.cabac.decodeDecision(cabac_mod.CTX_PART_MODE) == 0;
        }

        // PCM check
        if (!is_nxn and self.sps.pcm_enabled_flag and
            log2_cb_size >= self.sps.log2_min_pcm_cb_size and
            log2_cb_size <= self.sps.log2_max_pcm_cb_size)
        {
            if (self.cabac.decodeTerminate() == 1) {
                try self.decodePcmCodingUnit(x0, y0, cb_size);
                return;
            }
        }

        // Decode intra luma pred modes (1 for 2Nx2N, 4 for NxN)
        const pb_count: usize = if (is_nxn) 4 else 1;
        const pb_size: usize = if (is_nxn) cb_size >> 1 else cb_size;
        var prev_flag: [4]u1 = @splat(0);
        for (0..pb_count) |i| {
            prev_flag[i] = self.cabac.decodeDecision(cabac_mod.CTX_PREV_INTRA_LUMA);
        }

        var luma_modes: [4]u8 = @splat(1);
        for (0..pb_count) |i| {
            const px = x0 + (i & 1) * pb_size;
            const py = y0 + (i >> 1) * pb_size;
            const mpm = self.deriveMpmCandidates(px, py);
            var mode: u8 = undefined;
            if (prev_flag[i] == 1) {
                const idx: usize = if (self.cabac.decodeBypass() == 0) 0 else 1 + @as(usize, self.cabac.decodeBypass());
                mode = mpm[idx];
            } else {
                var sorted = mpm;
                if (sorted[0] > sorted[1]) std.mem.swap(u8, &sorted[0], &sorted[1]);
                if (sorted[0] > sorted[2]) std.mem.swap(u8, &sorted[0], &sorted[2]);
                if (sorted[1] > sorted[2]) std.mem.swap(u8, &sorted[1], &sorted[2]);

                var rem: u8 = @intCast(self.cabac.decodeBypassBits(5));
                if (rem >= sorted[0]) rem += 1;
                if (rem >= sorted[1]) rem += 1;
                if (rem >= sorted[2]) rem += 1;
                mode = rem;
            }
            luma_modes[i] = mode;
            self.setIntraModeY(px, py, pb_size, mode);
        }

        // Decode intra_chroma_pred_mode (ITU-T H.265 Table 8-2)
        const chroma_mode: u8 = blk: {
            if (self.cabac.decodeDecision(cabac_mod.CTX_INTRA_CHROMA) == 0) {
                break :blk luma_modes[0]; // Derived mode (DM)
            }
            const code: u8 = @intCast(self.cabac.decodeBypassBits(2));
            const base = [4]u8{ 0, 26, 10, 1 };
            break :blk if (luma_modes[0] == base[code]) 34 else base[code];
        };

        // Decode transform tree
        const split_flag_offset: u8 = if (is_nxn) 1 else 0;
        const max_trafo_depth = self.sps.max_transform_hierarchy_depth_intra + split_flag_offset;
        try self.decodeTransformTree(x0, y0, x0, y0, log2_cb_size, 0, max_trafo_depth, is_nxn, chroma_mode, transquant_bypass, false, false);

        // Record final QP in grid for this CU
        const qp_to_store = if (!self.pps.cu_qp_delta_enabled_flag)
            self.slice_qp_y
        else if (self.is_cu_qp_delta_coded)
            self.cur_qp_y
        else
            self.qg_pred_qp;
        self.cur_qp_y = qp_to_store;
        self.setQpGrid(x0, y0, cb_size, qp_to_store);
    }

    fn decodePcmCodingUnit(self: *SliceCtx, x0: usize, y0: usize, cb_size: usize) !void {
        const pcm_byte = self.cabac.alignedBytePosAfterTerminate();
        var pbr = BitReader.init(self.cabac.data[pcm_byte..]);
        const luma_bd: u6 = @intCast(self.sps.pcm_bit_depth_luma);
        const chroma_bd: u6 = @intCast(self.sps.pcm_bit_depth_chroma);
        const luma_shift: u4 = @intCast(self.sps.bit_depth_luma - self.sps.pcm_bit_depth_luma);
        const chroma_shift: u4 = @intCast(self.sps.bit_depth_chroma - self.sps.pcm_bit_depth_chroma);
        for (0..cb_size) |r| {
            for (0..cb_size) |c| {
                const v = try pbr.readBits(luma_bd);
                self.y_plane[(y0 + r) * self.y_stride + (x0 + c)] = @intCast(v << luma_shift);
            }
        }
        const c_size = cb_size >> 1;
        for (0..c_size) |r| {
            for (0..c_size) |c| {
                const v = try pbr.readBits(chroma_bd);
                self.u_plane[((y0 >> 1) + r) * self.c_stride + ((x0 >> 1) + c)] = @intCast(v << chroma_shift);
            }
        }
        for (0..c_size) |r| {
            for (0..c_size) |c| {
                const v = try pbr.readBits(chroma_bd);
                self.v_plane[((y0 >> 1) + r) * self.c_stride + ((x0 >> 1) + c)] = @intCast(v << chroma_shift);
            }
        }
        pbr.byteAlign();
        self.cabac.resetEngineAtByte(pcm_byte + pbr.byteOffset());
        self.setIntraModeY(x0, y0, cb_size, 1); // DC
        self.markDecodedLuma(x0, y0, cb_size);
        self.markDecodedChroma(x0 >> 1, y0 >> 1, c_size);
        self.setQpGrid(x0, y0, cb_size, self.cur_qp_y);
    }

    fn decodeTransformTree(
        self: *SliceCtx,
        x0: usize,
        y0: usize,
        x_base: usize,
        y_base: usize,
        log2_tb_size: u5,
        trafo_depth: u8,
        max_trafo_depth: u8,
        is_nxn: bool,
        chroma_mode: u8,
        transquant_bypass: bool,
        parent_cbf_cb: bool,
        parent_cbf_cr: bool,
    ) !void {
        const split_transform: bool = if (log2_tb_size <= self.sps.maxTbLog2Size() and
            log2_tb_size > self.sps.log2_min_tb_size and
            trafo_depth < max_trafo_depth and
            !(is_nxn and trafo_depth == 0))
            self.cabac.decodeDecision(cabac_mod.CTX_SPLIT_TRANSFORM + (5 - log2_tb_size)) == 1
        else
            (log2_tb_size > self.sps.maxTbLog2Size() or (is_nxn and trafo_depth == 0));

        var cbf_cb = parent_cbf_cb;
        var cbf_cr = parent_cbf_cr;
        if (log2_tb_size > 2) {
            if (trafo_depth == 0 or parent_cbf_cb) {
                cbf_cb = self.cabac.decodeDecision(cabac_mod.CTX_CBF_CB_CR + trafo_depth) == 1;
            }
            if (trafo_depth == 0 or parent_cbf_cr) {
                cbf_cr = self.cabac.decodeDecision(cabac_mod.CTX_CBF_CB_CR + trafo_depth) == 1;
            }
        }

        if (split_transform) {
            const half: usize = @as(usize, 1) << (log2_tb_size - 1);
            try self.decodeTransformTree(x0, y0, x0, y0, log2_tb_size - 1, trafo_depth + 1, max_trafo_depth, is_nxn, chroma_mode, transquant_bypass, cbf_cb, cbf_cr);
            try self.decodeTransformTree(x0 + half, y0, x0, y0, log2_tb_size - 1, trafo_depth + 1, max_trafo_depth, is_nxn, chroma_mode, transquant_bypass, cbf_cb, cbf_cr);
            try self.decodeTransformTree(x0, y0 + half, x0, y0, log2_tb_size - 1, trafo_depth + 1, max_trafo_depth, is_nxn, chroma_mode, transquant_bypass, cbf_cb, cbf_cr);
            try self.decodeTransformTree(x0 + half, y0 + half, x0, y0, log2_tb_size - 1, trafo_depth + 1, max_trafo_depth, is_nxn, chroma_mode, transquant_bypass, cbf_cb, cbf_cr);
        } else {
            const cbf_luma = self.cabac.decodeDecision(cabac_mod.CTX_CBF_LUMA + @as(usize, @intFromBool(trafo_depth == 0))) == 1;

            // Compute whether chroma TU is decoded at this leaf (4:2:0: 4x4 chroma is only decoded on the 4th 4x4 luma sub-block!)
            const is_4x4_luma = (log2_tb_size == 2);
            const decode_chroma = !is_4x4_luma or ((x0 != x_base) and (y0 != y_base));

            const any_cbf = cbf_luma or cbf_cb or cbf_cr;
            if (any_cbf and self.pps.cu_qp_delta_enabled_flag and !self.is_cu_qp_delta_coded) {
                const delta = self.cabac.decodeCuQpDelta();
                const qpy_pred = self.qg_pred_qp;
                const bd_off: i32 = 6 * @as(i32, self.sps.bit_depth_luma - 8);
                self.cur_qp_y = @mod(qpy_pred + delta + 52 + 2 * bd_off, 52 + bd_off) - bd_off;
                self.is_cu_qp_delta_coded = true;
            }

            const qp_y = if (!self.pps.cu_qp_delta_enabled_flag)
                self.slice_qp_y
            else if (self.is_cu_qp_delta_coded)
                self.cur_qp_y
            else
                self.qg_pred_qp;
            const qp_y_eff = qp_y + 6 * @as(i32, self.sps.bit_depth_luma - 8);

            // 1. Luma intra prediction + residual
            const tb_size: usize = @as(usize, 1) << log2_tb_size;
            const luma_mode = self.intra_mode_y[(y0 >> 2) * self.b4_w + (x0 >> 2)];
            const avail_y = intra.RefAvail{
                .pic_w = self.sps.pic_width_in_luma_samples,
                .pic_h = self.sps.pic_height_in_luma_samples,
                .tile_x0 = self.tile_x0,
                .tile_y0 = self.tile_y0,
                .tile_x1 = self.tile_x1,
                .tile_y1 = self.tile_y1,
                .decoded_map = self.decoded_luma_4x4,
                .map_stride = self.b4_w,
                .coord_shift = 2,
            };
            intra.predictIntra(
                self.y_plane,
                self.y_stride,
                x0,
                y0,
                log2_tb_size,
                luma_mode,
                0,
                self.sps.bit_depth_luma,
                self.sps.strong_intra_smoothing_enabled_flag,
                &avail_y,
            );
            if (cbf_luma) {
                var coeffs: [1024]i32 = undefined;
                const tskip = self.decodeResidualCoding(log2_tb_size, 0, luma_mode, transquant_bypass, &coeffs);
                intra.dequantAndInvTransformAdd(
                    coeffs[0 .. tb_size * tb_size],
                    log2_tb_size,
                    qp_y_eff,
                    0,
                    self.sps.bit_depth_luma,
                    tskip,
                    transquant_bypass,
                    self.y_plane,
                    self.y_stride,
                    x0,
                    y0,
                );
            }
            self.markDecodedLuma(x0, y0, tb_size);

            // 2. Chroma intra prediction + residual (4:2:0)
            if (decode_chroma) {
                const c_log2: u5 = if (is_4x4_luma) 2 else log2_tb_size - 1;
                const c_size: usize = @as(usize, 1) << c_log2;
                const cx0 = (if (is_4x4_luma) x_base else x0) >> 1;
                const cy0 = (if (is_4x4_luma) y_base else y0) >> 1;

                const avail_c = intra.RefAvail{
                    .pic_w = self.sps.pic_width_in_luma_samples >> 1,
                    .pic_h = self.sps.pic_height_in_luma_samples >> 1,
                    .tile_x0 = self.tile_x0 >> 1,
                    .tile_y0 = self.tile_y0 >> 1,
                    .tile_x1 = self.tile_x1 >> 1,
                    .tile_y1 = self.tile_y1 >> 1,
                    .decoded_map = self.decoded_chroma_2x2,
                    .map_stride = self.b4_w,
                    .coord_shift = 1,
                };

                const c_bd_off: i32 = 6 * @as(i32, self.sps.bit_depth_chroma - 8);
                const qpi_cb = std.math.clamp(qp_y + self.pps.cb_qp_offset + self.slice_cb_qp_offset, -c_bd_off, 57);
                const qpi_cr = std.math.clamp(qp_y + self.pps.cr_qp_offset + self.slice_cr_qp_offset, -c_bd_off, 57);
                const qp_cb = intra.chromaQp(qpi_cb) + c_bd_off;
                const qp_cr = intra.chromaQp(qpi_cr) + c_bd_off;

                intra.predictIntra(self.u_plane, self.c_stride, cx0, cy0, c_log2, chroma_mode, 1, self.sps.bit_depth_chroma, self.sps.strong_intra_smoothing_enabled_flag, &avail_c);
                if (cbf_cb) {
                    var coeffs: [1024]i32 = undefined;
                    const tskip = self.decodeResidualCoding(c_log2, 1, chroma_mode, transquant_bypass, &coeffs);
                    intra.dequantAndInvTransformAdd(coeffs[0 .. c_size * c_size], c_log2, qp_cb, 1, self.sps.bit_depth_chroma, tskip, transquant_bypass, self.u_plane, self.c_stride, cx0, cy0);
                }

                intra.predictIntra(self.v_plane, self.c_stride, cx0, cy0, c_log2, chroma_mode, 2, self.sps.bit_depth_chroma, self.sps.strong_intra_smoothing_enabled_flag, &avail_c);
                if (cbf_cr) {
                    var coeffs: [1024]i32 = undefined;
                    const tskip = self.decodeResidualCoding(c_log2, 2, chroma_mode, transquant_bypass, &coeffs);
                    intra.dequantAndInvTransformAdd(coeffs[0 .. c_size * c_size], c_log2, qp_cr, 2, self.sps.bit_depth_chroma, tskip, transquant_bypass, self.v_plane, self.c_stride, cx0, cy0);
                }

                self.markDecodedChroma(cx0, cy0, c_size);
            }
        }
    }

    fn decodeResidualCoding(
        self: *SliceCtx,
        log2_tb_size: u5,
        c_idx: u8,
        pred_mode: u8,
        transquant_bypass: bool,
        coeffs: *[1024]i32,
    ) bool {
        const n: usize = @as(usize, 1) << log2_tb_size;
        @memset(coeffs[0 .. n * n], 0);

        var transform_skip = false;
        if (self.pps.transform_skip_enabled_flag and !transquant_bypass and log2_tb_size == 2) {
            const ctx = cabac_mod.CTX_TRANSFORM_SKIP + @as(usize, @intFromBool(c_idx != 0));
            transform_skip = self.cabac.decodeDecision(ctx) == 1;
        }

        // Determine scan_idx (0=diag, 1=horiz, 2=vert)
        var scan_idx: u8 = 0;
        if (log2_tb_size == 2 or (log2_tb_size == 3 and c_idx == 0)) {
            if (pred_mode >= 6 and pred_mode <= 14) {
                scan_idx = 2; // Vertical
            } else if (pred_mode >= 22 and pred_mode <= 30) {
                scan_idx = 1; // Horizontal
            }
        }

        const last_x_prefix = self.cabac.decodeLastSigPrefix(false, log2_tb_size, c_idx);
        const last_y_prefix = self.cabac.decodeLastSigPrefix(true, log2_tb_size, c_idx);
        var last_x = self.cabac.decodeLastSigSuffix(last_x_prefix);
        var last_y = self.cabac.decodeLastSigSuffix(last_y_prefix);
        if (scan_idx == 2) std.mem.swap(usize, &last_x, &last_y);

        const cg_log2: usize = log2_tb_size - 2; // 0..3
        const cg_size: usize = n >> 2; // 1, 2, 4, or 8
        const cg_scan: *const [64]Pos2 = &CG_SCAN[cg_log2][scan_idx];

        const coeff_scan: *const [16]Pos2 = switch (scan_idx) {
            1 => &SCAN_4X4_HORIZ,
            2 => &SCAN_4X4_VERT,
            else => &SCAN_4X4_DIAG,
        };

        // O(1) reverse lookup via comptime inverse scan tables
        const last_cg_x = last_x >> 2;
        const last_cg_y = last_y >> 2;
        const last_sub_block: usize = CG_INV_SCAN[cg_log2][scan_idx][last_cg_y * cg_size + last_cg_x];
        const last_in_x = last_x & 3;
        const last_in_y = last_y & 3;
        const last_scan_pos: usize = COEFF_INV_SCAN[scan_idx][last_in_y * 4 + last_in_x];

        var coded_cg: [8][8]u1 = @splat(@splat(0));
        var last_greater1_ctx: usize = 1;
        var first_sb = true;

        var sb_i: isize = @intCast(last_sub_block);
        while (sb_i >= 0) : (sb_i -= 1) {
            const sub_idx: usize = @intCast(sb_i);
            const x_s: usize = cg_scan[sub_idx].x;
            const y_s: usize = cg_scan[sub_idx].y;

            const right_cg: u2 = if (x_s + 1 < cg_size) coded_cg[y_s][x_s + 1] else 0;
            const below_cg: u2 = if (y_s + 1 < cg_size) coded_cg[y_s + 1][x_s] else 0;

            var infer_dc_sig = false;
            if (sub_idx < last_sub_block and sub_idx > 0) {
                const csbf_ctx: usize = @min(1, right_cg + below_cg) + (if (c_idx == 0) @as(usize, 0) else 2);
                const csbf = self.cabac.decodeDecision(cabac_mod.CTX_SIG_CG + csbf_ctx);
                coded_cg[y_s][x_s] = csbf;
                if (csbf == 0) continue;
                infer_dc_sig = true;
            } else {
                coded_cg[y_s][x_s] = 1;
            }

            self.decodeSubblockCoeffs(
                log2_tb_size,
                n,
                c_idx,
                scan_idx,
                transquant_bypass,
                coeff_scan,
                sub_idx,
                last_sub_block,
                last_scan_pos,
                x_s,
                y_s,
                right_cg | (below_cg << 1),
                infer_dc_sig,
                &last_greater1_ctx,
                &first_sb,
                coeffs,
            );
        }

        return transform_skip;
    }

    fn decodeSubblockCoeffs(
        self: *SliceCtx,
        log2_tb_size: u5,
        n: usize,
        c_idx: u8,
        scan_idx: u8,
        transquant_bypass: bool,
        coeff_scan: *const [16]Pos2,
        sub_idx: usize,
        last_sub_block: usize,
        last_scan_pos: usize,
        x_s: usize,
        y_s: usize,
        prev_csbf: u2,
        infer_dc_sig_init: bool,
        last_greater1_ctx: *usize,
        first_sb: *bool,
        coeffs: *[1024]i32,
    ) void {
        var infer_dc_sig = infer_dc_sig_init;

        // 1. Decode sig_coeff_flag for this 4x4 sub-block
        const start_pos: usize = if (sub_idx == last_sub_block) last_scan_pos else 15;
        var sig_flags: [16]u1 = @splat(0);
        if (sub_idx == last_sub_block) sig_flags[last_scan_pos] = 1;

        var n_i: isize = @as(isize, @intCast(start_pos)) - (if (sub_idx == last_sub_block) @as(isize, 1) else 0);
        while (n_i >= 0) : (n_i -= 1) {
            const pos: usize = @intCast(n_i);
            if (pos == 0 and infer_dc_sig) {
                sig_flags[0] = 1;
                break;
            }
            const x_in: usize = coeff_scan[pos].x;
            const y_in: usize = coeff_scan[pos].y;
            const x_c = (x_s << 2) + x_in;
            const y_c = (y_s << 2) + y_in;

            const sig_ctx = deriveSigCoeffCtx(log2_tb_size, c_idx, scan_idx, x_s, y_s, x_in, y_in, x_c, y_c, prev_csbf);
            const sf = self.cabac.decodeDecision(cabac_mod.CTX_SIG_COEFF + sig_ctx);
            sig_flags[pos] = sf;
            if (sf == 1) infer_dc_sig = false;
        }

        // 2. Determine ctxSet for greater1 / greater2
        var ctx_set: usize = if (sub_idx > 0 and c_idx == 0) 2 else 0;
        if (!first_sb.* and last_greater1_ctx.* == 0) ctx_set += 1;
        first_sb.* = false;
        const ctx_set_full = ctx_set + (if (c_idx == 0) @as(usize, 0) else 4);

        // 3. Decode coeff_abs_level_greater1_flag (up to 8 sig coeffs)
        var greater1_ctx: usize = 1;
        var num_gt1_coded: usize = 0;
        var first_gt1_pos: isize = -1;
        var gt1_flags: [16]u1 = @splat(0);
        var first_sig_pos: usize = 16;
        var last_sig_in_sb: isize = -1;

        var p_i: isize = @intCast(start_pos);
        while (p_i >= 0) : (p_i -= 1) {
            const pos: usize = @intCast(p_i);
            if (sig_flags[pos] == 0) continue;
            if (last_sig_in_sb < 0) last_sig_in_sb = @intCast(pos);
            first_sig_pos = pos;
            if (num_gt1_coded < 8) {
                const g1 = self.cabac.decodeDecision(cabac_mod.CTX_GT1 + ctx_set_full * 4 + greater1_ctx);
                gt1_flags[pos] = g1;
                num_gt1_coded += 1;
                if (g1 == 1) {
                    if (first_gt1_pos < 0) first_gt1_pos = @intCast(pos);
                    greater1_ctx = 0;
                } else if (greater1_ctx > 0 and greater1_ctx < 3) {
                    greater1_ctx += 1;
                }
            }
        }
        last_greater1_ctx.* = greater1_ctx;

        // 4. Decode coeff_abs_level_greater2_flag (for first_gt1_pos only)
        var gt2_flag: u1 = 0;
        if (first_gt1_pos >= 0) {
            gt2_flag = self.cabac.decodeDecision(cabac_mod.CTX_GT2 + ctx_set_full);
        }

        // 5. Sign data hiding check
        const sign_hidden = self.pps.sign_data_hiding_enabled_flag and !transquant_bypass and
            (last_sig_in_sb - @as(isize, @intCast(first_sig_pos)) > 3);

        // 6. Decode coeff_sign_flag
        var signs: [16]u1 = @splat(0);
        p_i = @intCast(start_pos);
        while (p_i >= 0) : (p_i -= 1) {
            const pos: usize = @intCast(p_i);
            if (sig_flags[pos] == 0) continue;
            if (sign_hidden and pos == first_sig_pos) continue;
            signs[pos] = self.cabac.decodeBypass();
        }

        // 7. Decode coeff_abs_level_remaining & reconstruct levels
        var rice_param: u5 = 0;
        var sum_abs: u32 = 0;
        var gt1_seen: usize = 0;
        p_i = @intCast(start_pos);
        while (p_i >= 0) : (p_i -= 1) {
            const pos: usize = @intCast(p_i);
            if (sig_flags[pos] == 0) continue;

            var base_level: u32 = 1;
            var has_rem = false;
            if (gt1_seen < 8) {
                gt1_seen += 1;
                if (gt1_flags[pos] == 1) {
                    base_level += 1;
                    if (@as(isize, @intCast(pos)) == first_gt1_pos) {
                        if (gt2_flag == 1) {
                            base_level += 1;
                            has_rem = true;
                        }
                    } else {
                        has_rem = true;
                    }
                }
            } else {
                has_rem = true;
            }

            var abs_level: u32 = base_level;
            if (has_rem) {
                const rem = self.cabac.decodeCoeffAbsLevelRemaining(rice_param);
                abs_level += rem;
                if (abs_level > (@as(u32, 3) << rice_param) and rice_param < 4) {
                    rice_param += 1;
                }
            }

            sum_abs +%= abs_level;
            const sign: u1 = if (sign_hidden and pos == first_sig_pos) @intCast(sum_abs & 1) else signs[pos];
            const signed_level: i32 = if (sign == 1) -@as(i32, @intCast(abs_level)) else @as(i32, @intCast(abs_level));

            const x_c = (x_s << 2) + coeff_scan[pos].x;
            const y_c = (y_s << 2) + coeff_scan[pos].y;
            coeffs[y_c * n + x_c] = signed_level;
        }
    }
};

fn deriveSigCoeffCtx(
    log2_tb_size: u5,
    c_idx: u8,
    scan_idx: u8,
    x_s: usize,
    y_s: usize,
    x_in: usize,
    y_in: usize,
    x_c: usize,
    y_c: usize,
    prev_csbf: u2,
) usize {
    if (log2_tb_size == 2) {
        const offset: usize = if (c_idx == 0) 0 else 27;
        return offset + CTX_IDX_MAP_4X4[y_c * 4 + x_c];
    }
    if (x_c == 0 and y_c == 0) {
        return if (c_idx == 0) 0 else 27;
    }

    const sig_ctx: usize = switch (prev_csbf) {
        0 => if (x_in + y_in == 0) 2 else if (x_in + y_in < 3) 1 else 0,
        1 => if (y_in == 0) 2 else if (y_in == 1) 1 else 0,
        2 => if (x_in == 0) 2 else if (x_in == 1) 1 else 0,
        3 => 2,
    };

    if (c_idx == 0) {
        const base: usize = if (log2_tb_size == 3)
            (if (scan_idx == 0) 9 else 15)
        else
            21;
        return base + (if (x_s + y_s > 0) @as(usize, 3) else 0) + sig_ctx;
    } else {
        const base: usize = if (log2_tb_size == 3) 36 else 39;
        return base + sig_ctx;
    }
}

const SliceHeaderState = struct {
    slice_qp_y: i32 = 26,
    cb_off: i32 = 0,
    cr_off: i32 = 0,
    sao_luma: bool = false,
    sao_chroma: bool = false,
};

const ParsedSliceHeader = struct {
    sps: *const HevcSps,
    pps: *const HevcPps,
    slice_addr: usize,
    state: SliceHeaderState,
    entry_offsets: std.ArrayList(usize),
    slice_data_start: usize,
};

fn parseSliceHeader(
    allocator: std.mem.Allocator,
    ps: *const ps_mod.HevcParamSets,
    n: ps_mod.HevcNalUnit,
    br: *BitReader,
    prev_state: *SliceHeaderState,
) !ParsedSliceHeader {
    const first_slice = (try br.readBit()) != 0;
    if (n.nal_unit_type >= 16 and n.nal_unit_type <= 23) {
        _ = try br.readBit(); // no_output_of_prior_pics_flag
    }
    const pps_id = try br.readUe();
    if (pps_id >= 64 or !ps.pps_list[pps_id].valid) return error.InvalidPps;
    const pps = &ps.pps_list[pps_id];
    if (pps.sps_id >= 16 or !ps.sps_list[pps.sps_id].valid) return error.InvalidSps;
    const sps = &ps.sps_list[pps.sps_id];

    if (sps.chroma_format_idc != 1 or (sps.bit_depth_luma != 8 and sps.bit_depth_luma != 10) or sps.bit_depth_luma != sps.bit_depth_chroma) {
        return error.UnsupportedHevcFormat;
    }

    const total_ctbs = sps.picWidthInCtbs() * sps.picHeightInCtbs();
    var dependent_slice = false;
    var slice_addr: usize = 0;
    if (!first_slice) {
        if (pps.dependent_slice_segments_enabled_flag) {
            dependent_slice = (try br.readBit()) != 0;
        }
        const addr_bits = ceilLog2(total_ctbs);
        if (addr_bits > 0) slice_addr = @intCast(try br.readBits(addr_bits));
    }

    var state = prev_state.*;
    if (!dependent_slice) {
        if (pps.num_extra_slice_header_bits > 0) try br.skipBits(pps.num_extra_slice_header_bits);
        const slice_type = try br.readUe();
        if (slice_type != 2) return error.NotAnISlice;
        if (pps.output_flag_present_flag) _ = try br.readBit();
        if (sps.separate_colour_plane_flag) _ = try br.readBits(2);

        if (n.nal_unit_type != 19 and n.nal_unit_type != 20) {
            _ = try br.readBits(@intCast(sps.log2_max_pic_order_cnt_lsb));
            const st_rps_sps = (try br.readBit()) != 0;
            if (!st_rps_sps) {
                var num_delta_pocs = sps.st_rps_num_delta_pocs;
                const num_st: usize = @intCast(sps.num_short_term_ref_pic_sets);
                try ps_mod.skipShortTermRefPicSet(br, num_st, num_st, &num_delta_pocs);
            } else if (sps.num_short_term_ref_pic_sets > 1) {
                const bits = ceilLog2(@intCast(sps.num_short_term_ref_pic_sets));
                if (bits > 0) try br.skipBits(bits);
            }
            if (sps.long_term_ref_pics_present_flag) {
                const num_lt_sps: usize = if (sps.num_long_term_ref_pics_sps > 0) @intCast(try br.readUe()) else 0;
                const num_lt_pics: usize = @intCast(try br.readUe());
                if (num_lt_sps + num_lt_pics > 64) return error.InvalidRps;
                const lt_idx_bits = ceilLog2(@intCast(sps.num_long_term_ref_pics_sps));
                for (0..num_lt_sps + num_lt_pics) |i| {
                    if (i < num_lt_sps) {
                        if (sps.num_long_term_ref_pics_sps > 1 and lt_idx_bits > 0) {
                            try br.skipBits(lt_idx_bits); // lt_idx_sps[i]
                        }
                    } else {
                        _ = try br.readBits(@intCast(sps.log2_max_pic_order_cnt_lsb));
                        _ = try br.readBit(); // used_by_curr_pic_lt_flag[i]
                    }
                    if (try br.readBit() == 1) _ = try br.readUe(); // delta_poc_msb_cycle_lt[i]
                }
            }
            if (sps.sps_temporal_mvp_enabled_flag) _ = try br.readBit();
        }

        if (sps.sao_enabled_flag) {
            state.sao_luma = (try br.readBit()) != 0;
            state.sao_chroma = (try br.readBit()) != 0;
        }

        const slice_qp_delta = try br.readSe();
        state.slice_qp_y = 26 + pps.init_qp_minus26 + slice_qp_delta;

        if (pps.pps_slice_chroma_qp_offsets_present_flag) {
            state.cb_off = try br.readSe();
            state.cr_off = try br.readSe();
        } else {
            state.cb_off = 0;
            state.cr_off = 0;
        }

        var deblock_disabled = pps.pps_deblocking_filter_disabled_flag;
        if (pps.deblocking_filter_control_present_flag) {
            var override_flag = false;
            if (pps.deblocking_filter_override_enabled_flag) {
                override_flag = (try br.readBit()) != 0;
            }
            if (override_flag) {
                deblock_disabled = (try br.readBit()) != 0;
                if (!deblock_disabled) {
                    _ = try br.readSe();
                    _ = try br.readSe();
                }
            }
        }

        if (pps.pps_loop_filter_across_slices_enabled_flag and (state.sao_luma or state.sao_chroma or !deblock_disabled)) {
            _ = try br.readBit(); // slice_loop_filter_across_slices_enabled_flag
        }

        prev_state.* = state;
    }

    // Entry point offsets (for tiles / WPP)
    var entry_offsets = std.ArrayList(usize).empty;
    errdefer entry_offsets.deinit(allocator);
    if (pps.tiles_enabled_flag or pps.entropy_coding_sync_enabled_flag) {
        const num_ep = try br.readUe();
        if (num_ep > 0) {
            const offset_len: u6 = @intCast((try br.readUe()) + 1);
            for (0..num_ep) |_| {
                try entry_offsets.append(allocator, @intCast((try br.readBits(offset_len)) + 1));
            }
        }
    }

    if (pps.slice_segment_header_extension_present_flag) {
        const ext_len = try br.readUe();
        try br.skipBits(@as(usize, ext_len) * 8);
    }

    // byte_alignment(): 1 stop bit + 0..7 padding bits
    _ = try br.readBit();
    br.byteAlign();

    return .{
        .sps = sps,
        .pps = pps,
        .slice_addr = slice_addr,
        .state = state,
        .entry_offsets = entry_offsets,
        .slice_data_start = br.byteOffset(),
    };
}

fn buildTileBounds(pps: *const HevcPps, ctb_w: usize, ctb_h: usize, col_bd: *[65]usize, row_bd: *[65]usize) void {
    col_bd.* = @splat(0);
    row_bd.* = @splat(0);
    if (pps.tiles_enabled_flag) {
        if (pps.uniform_spacing_flag) {
            for (0..pps.num_tile_columns + 1) |i| col_bd[i] = (i * ctb_w) / pps.num_tile_columns;
            for (0..pps.num_tile_rows + 1) |i| row_bd[i] = (i * ctb_h) / pps.num_tile_rows;
        } else {
            col_bd[0] = 0;
            for (0..pps.num_tile_columns - 1) |i| col_bd[i + 1] = col_bd[i] + pps.col_width_minus1[i] + 1;
            col_bd[pps.num_tile_columns] = ctb_w;
            row_bd[0] = 0;
            for (0..pps.num_tile_rows - 1) |i| row_bd[i + 1] = row_bd[i] + pps.row_height_minus1[i] + 1;
            row_bd[pps.num_tile_rows] = ctb_h;
        }
    } else {
        col_bd[0] = 0;
        col_bd[1] = ctb_w;
        row_bd[0] = 0;
        row_bd[1] = ctb_h;
    }
}

fn decodeSliceCtus(
    ctx: *SliceCtx,
    sps: *const HevcSps,
    pps: *const HevcPps,
    col_bd: *const [65]usize,
    row_bd: *const [65]usize,
    slice_addr: usize,
    entry_offsets: []const usize,
    mapped: *const ps_mod.RbspWithMap,
    ebsp_len: usize,
    start_ebsp: usize,
) !void {
    const ctb_w = sps.picWidthInCtbs();
    const ctb_size = sps.ctbSize();
    var cur_ebsp = start_ebsp;
    var substream_idx: usize = 0;
    var wpp_saved: ?cabac_mod.CabacStateSnapshot = null;
    var stop_slice = false;

    for (0..pps.num_tile_rows) |tr| {
        if (stop_slice) break;
        for (0..pps.num_tile_columns) |tc| {
            if (stop_slice) break;
            const tx0_ctb = col_bd[tc];
            const tx1_ctb = col_bd[tc + 1];
            const ty0_ctb = row_bd[tr];
            const ty1_ctb = row_bd[tr + 1];

            ctx.tile_x0 = tx0_ctb * ctb_size;
            ctx.tile_y0 = ty0_ctb * ctb_size;
            ctx.tile_x1 = @min(tx1_ctb * ctb_size, sps.pic_width_in_luma_samples);
            ctx.tile_y1 = @min(ty1_ctb * ctb_size, sps.pic_height_in_luma_samples);

            for (ty0_ctb..ty1_ctb) |ry| {
                if (stop_slice) break;
                for (tx0_ctb..tx1_ctb) |rx| {
                    const rs_addr = ry * ctb_w + rx;
                    if (rs_addr < slice_addr) continue;

                    // WPP state restore at start of each CTU row (rx == tx0_ctb and ry > ty0_ctb)
                    if (pps.entropy_coding_sync_enabled_flag and rx == tx0_ctb and ry > ty0_ctb) {
                        if (wpp_saved) |snap| {
                            ctx.cabac.restoreState(snap);
                        } else {
                            ctx.cabac.initContexts(ctx.slice_qp_y);
                        }
                        ctx.cur_qp_y = ctx.slice_qp_y;
                    }

                    // Parse SAO + Coding Quadtree for CTU (rx, ry)
                    ctx.parseSaoCtu(rx, ry, tx0_ctb, ty0_ctb);
                    try ctx.decodeCodingQuadtree(rx * ctb_size, ry * ctb_size, sps.ctbLog2Size(), 0);

                    // WPP state save after 2nd CTU in row (rx == tx0_ctb + 1)
                    if (pps.entropy_coding_sync_enabled_flag and rx == tx0_ctb + 1) {
                        wpp_saved = ctx.cabac.saveState();
                    }

                    if (ctx.cabac.decodeTerminate() == 1) {
                        stop_slice = true;
                        break;
                    }

                    // Check end_of_subset_one_bit (WPP row end or Tile end)
                    const at_tile_end = (rx + 1 == tx1_ctb and ry + 1 == ty1_ctb);
                    const at_wpp_row_end = pps.entropy_coding_sync_enabled_flag and (rx + 1 == tx1_ctb);
                    if (at_tile_end or at_wpp_row_end) {
                        _ = ctx.cabac.decodeTerminate();
                        const next_byte: usize = if (substream_idx < entry_offsets.len) blk: {
                            cur_ebsp += entry_offsets[substream_idx];
                            substream_idx += 1;
                            break :blk mapped.ebsp_to_rbsp[@min(cur_ebsp, ebsp_len)];
                        } else ctx.cabac.alignedBytePosAfterTerminate();
                        ctx.cabac.resetEngineAtByte(next_byte);
                        if (at_tile_end) {
                            ctx.cabac.initContexts(ctx.slice_qp_y);
                            ctx.cur_qp_y = ctx.slice_qp_y;
                            wpp_saved = null;
                        }
                    }
                }
            }
        }
    }
}

/// Decodes a single HEVC IDR/CRA/I-frame packet (HVCC length-prefixed) into an 8-bit or 10-bit 4:2:0 YuvFrame.
pub fn decodeIframe(
    allocator: std.mem.Allocator,
    hvcc: []const u8,
    packet: []const u8,
) !yuv.YuvFrame {
    var ps = ps_mod.HevcParamSets{};
    try ps.parseHvcc(allocator, hvcc);

    const nals = try ps_mod.splitHvccNals(allocator, packet, ps.nal_length_size);
    defer allocator.free(nals);

    // Pick up any in-band SPS/PPS updates
    for (nals) |n| {
        if (n.nal_unit_type == 33) {
            const sps = ps_mod.parseSpsEbsp(allocator, n.ebsp) catch continue;
            if (sps.sps_id < 16) ps.sps_list[sps.sps_id] = sps;
        } else if (n.nal_unit_type == 34) {
            const pps = ps_mod.parsePpsEbsp(allocator, n.ebsp) catch continue;
            if (pps.pps_id < 64) ps.pps_list[pps.pps_id] = pps;
        }
    }

    var active_sps: ?*const HevcSps = null;
    var y_plane: []u16 = &.{};
    var u_plane: []u16 = &.{};
    var v_plane: []u16 = &.{};
    var ct_depth: []u8 = &.{};
    var intra_mode_y: []u8 = &.{};
    var decoded_luma_4x4: []bool = &.{};
    var decoded_chroma_2x2: []bool = &.{};
    var qp_y_grid: []i32 = &.{};
    defer {
        if (y_plane.len > 0) allocator.free(y_plane);
        if (u_plane.len > 0) allocator.free(u_plane);
        if (v_plane.len > 0) allocator.free(v_plane);
        if (ct_depth.len > 0) allocator.free(ct_depth);
        if (intra_mode_y.len > 0) allocator.free(intra_mode_y);
        if (decoded_luma_4x4.len > 0) allocator.free(decoded_luma_4x4);
        if (decoded_chroma_2x2.len > 0) allocator.free(decoded_chroma_2x2);
        if (qp_y_grid.len > 0) allocator.free(qp_y_grid);
    }

    var decoded_any_slice = false;
    var prev_state = SliceHeaderState{};

    for (nals) |n| {
        // Slice NAL unit types: 0..9 (non-IRAP) and 16..21 (BLA/IDR/CRA)
        if (!((n.nal_unit_type <= 9) or (n.nal_unit_type >= 16 and n.nal_unit_type <= 21))) continue;

        var mapped = try ps_mod.rbspFromEbspWithMap(allocator, n.ebsp);
        defer mapped.deinit(allocator);
        const rbsp = mapped.rbsp;
        var br = BitReader.init(rbsp);

        var sh = try parseSliceHeader(allocator, &ps, n, &br, &prev_state);
        defer sh.entry_offsets.deinit(allocator);
        const sps = sh.sps;
        const pps = sh.pps;

        // Allocate frame buffers once
        if (active_sps == null) {
            active_sps = sps;
            const pw = sps.pic_width_in_luma_samples;
            const ph = sps.pic_height_in_luma_samples;
            if (pw == 0 or ph == 0 or pw > 8192 or ph > 8192) return error.InvalidFrameDimensions;
            const mid: u16 = @as(u16, 1) << @intCast(sps.bit_depth_luma - 1);
            y_plane = try allocator.alloc(u16, pw * ph);
            @memset(y_plane, mid);
            u_plane = try allocator.alloc(u16, (pw >> 1) * (ph >> 1));
            @memset(u_plane, mid);
            v_plane = try allocator.alloc(u16, (pw >> 1) * (ph >> 1));
            @memset(v_plane, mid);

            const min_cb_w = (pw + sps.minCbSize() - 1) >> sps.log2_min_luma_cb_size;
            const min_cb_h = (ph + sps.minCbSize() - 1) >> sps.log2_min_luma_cb_size;
            ct_depth = try allocator.alloc(u8, min_cb_w * min_cb_h);
            @memset(ct_depth, 0);
            qp_y_grid = try allocator.alloc(i32, min_cb_w * min_cb_h);
            @memset(qp_y_grid, 26);

            const b4_w = (pw + 3) >> 2;
            const b4_h = (ph + 3) >> 2;
            intra_mode_y = try allocator.alloc(u8, b4_w * b4_h);
            @memset(intra_mode_y, 1);
            decoded_luma_4x4 = try allocator.alloc(bool, b4_w * b4_h);
            @memset(decoded_luma_4x4, false);
            decoded_chroma_2x2 = try allocator.alloc(bool, b4_w * b4_h);
            @memset(decoded_chroma_2x2, false);
        }

        var col_bd: [65]usize = undefined;
        var row_bd: [65]usize = undefined;
        buildTileBounds(pps, sps.picWidthInCtbs(), sps.picHeightInCtbs(), &col_bd, &row_bd);

        const min_cb_w = (sps.pic_width_in_luma_samples + sps.minCbSize() - 1) >> sps.log2_min_luma_cb_size;
        const b4_w = (sps.pic_width_in_luma_samples + 3) >> 2;

        var ctx = SliceCtx{
            .sps = sps,
            .pps = pps,
            .cabac = HevcCabac.init(rbsp, sh.slice_data_start, sh.state.slice_qp_y),
            .slice_qp_y = sh.state.slice_qp_y,
            .slice_cb_qp_offset = sh.state.cb_off,
            .slice_cr_qp_offset = sh.state.cr_off,
            .slice_sao_luma = sh.state.sao_luma,
            .slice_sao_chroma = sh.state.sao_chroma,
            .y_plane = y_plane,
            .u_plane = u_plane,
            .v_plane = v_plane,
            .y_stride = sps.pic_width_in_luma_samples,
            .c_stride = sps.pic_width_in_luma_samples >> 1,
            .ct_depth = ct_depth,
            .min_cb_w = min_cb_w,
            .min_cb_log2 = sps.log2_min_luma_cb_size,
            .intra_mode_y = intra_mode_y,
            .decoded_luma_4x4 = decoded_luma_4x4,
            .decoded_chroma_2x2 = decoded_chroma_2x2,
            .b4_w = b4_w,
            .cur_qp_y = sh.state.slice_qp_y,
            .qp_y_grid = qp_y_grid,
        };

        const start_ebsp: usize = mapped.rbsp_to_ebsp[@min(sh.slice_data_start, rbsp.len)];
        try decodeSliceCtus(&ctx, sps, pps, &col_bd, &row_bd, sh.slice_addr, sh.entry_offsets.items, &mapped, n.ebsp.len, start_ebsp);
        decoded_any_slice = true;
    }

    if (!decoded_any_slice or active_sps == null) return error.NoISliceFound;

    const sps = active_sps.?;
    const pw = sps.pic_width_in_luma_samples;
    const ph = sps.pic_height_in_luma_samples;
    const out_w = pw -| (sps.crop_left + sps.crop_right);
    const out_h = ph -| (sps.crop_top + sps.crop_bottom);
    if (out_w == 0 or out_h == 0) return error.InvalidFrameDimensions;

    var frame = try yuv.YuvFrame.init(allocator, out_w, out_h, sps.bit_depth_luma);
    errdefer frame.deinit(allocator);

    for (0..out_h) |row| {
        const src_off = (sps.crop_top + row) * pw + sps.crop_left;
        @memcpy(frame.y[row * out_w ..][0..out_w], y_plane[src_off..][0..out_w]);
    }
    const c_crop_x = sps.crop_left >> 1;
    const c_crop_y = sps.crop_top >> 1;
    const src_cw = pw >> 1;
    const dst_cw = (out_w + 1) / 2;
    const dst_ch = (out_h + 1) / 2;
    for (0..dst_ch) |row| {
        const src_off = (c_crop_y + row) * src_cw + c_crop_x;
        @memcpy(frame.u[row * dst_cw ..][0..dst_cw], u_plane[src_off..][0..dst_cw]);
        @memcpy(frame.v[row * dst_cw ..][0..dst_cw], v_plane[src_off..][0..dst_cw]);
    }

    return frame;
}

test "HEVC I-frame decoder decodes 8-bit and 10-bit fixtures" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const sampler = @import("../keyframe_sampler.zig");

    var m8 = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_hevc_main.mkv", 1);
    defer m8.deinit(allocator);
    var f8 = try decodeIframe(allocator, m8.extradata, m8.packets[0]);
    defer f8.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 320), f8.width);
    try std.testing.expectEqual(@as(usize, 180), f8.height);
    try std.testing.expectEqual(@as(u8, 8), f8.bit_depth);

    var m10 = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_hevc_main10.mkv", 1);
    defer m10.deinit(allocator);
    var f10 = try decodeIframe(allocator, m10.extradata, m10.packets[0]);
    defer f10.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 320), f10.width);
    try std.testing.expectEqual(@as(usize, 180), f10.height);
    try std.testing.expectEqual(@as(u8, 10), f10.bit_depth);
}
