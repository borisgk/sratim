// Portions derived from VideoLAN dav1d (src/env.h, src/decode.c, src/recon_tmpl.c).
//
// Copyright © 2018-2025, VideoLAN and dav1d authors
// All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
//
// 1. Redistributions of source code must retain the above copyright notice,
//    this list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright notice,
//    this list of conditions and the following disclaimer in the documentation
//    and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
// ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE
// LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
// POSSIBILITY OF SUCH DAMAGE.

const std = @import("std");
const yuv = @import("../yuv.zig");
const obu = @import("obu.zig");
const ec_mod = @import("ec.zig");
const cdf_mod = @import("cdf.zig");
const tables = @import("tables.zig");
const scan_mod = @import("scan.zig");
const intra = @import("intra.zig");
const transform = @import("transform.zig");

const SeqHeader = obu.SeqHeader;
const FrameHeader = obu.FrameHeader;
const Ec = ec_mod.Ec;
const CdfContext = cdf_mod.CdfContext;

/// Computes inverted-CDF probability of `is_split` when only horizontal split is available
/// (matching dav1d `gather_top_partition_prob` in `src/env.h`).
fn gatherTopPartitionProb(in: []const u16, bl: usize) u16 {
    var out: i32 = @as(i32, in[1]) - @as(i32, in[4]) + @as(i32, in[5]);
    if (bl != 0) {
        out += @as(i32, in[8]) - @as(i32, in[7]);
    }
    return @intCast(std.math.clamp(out, 0, 32767));
}

/// Computes inverted-CDF probability of `is_split` when only vertical split is available
/// (matching dav1d `gather_left_partition_prob` in `src/env.h`).
fn gatherLeftPartitionProb(in: []const u16, bl: usize) u16 {
    var out: i32 = @as(i32, in[0]) - @as(i32, in[1]) + @as(i32, in[2]) - @as(i32, in[6]);
    if (bl != 0) {
        out += @as(i32, in[7]) - @as(i32, in[8]);
    }
    return @intCast(std.math.clamp(out, 0, 32767));
}

/// Checks if CfL is allowed for block size `bs` (AV1 §5.11.40 / `cfl_allowed_mask`).
fn isCflAllowed(bw4: usize, bh4: usize, cbw4: usize, cbh4: usize, lossless: bool) bool {
    if (lossless) return cbw4 == 1 and cbh4 == 1;
    return bw4 <= 8 and bh4 <= 8;
}

const Av1Tile = struct {
    sh: *const SeqHeader,
    fh: *const FrameHeader,
    ec: Ec,
    cdf: CdfContext,

    // Frame planes (decoded dimensions: mi_cols*4 x mi_rows*4)
    y_plane: []u16,
    u_plane: []u16,
    v_plane: []u16,
    y_stride: usize,
    c_stride: usize,

    // Tile bounds in 4x4 MI units
    mi_x0: usize,
    mi_y0: usize,
    mi_x1: usize,
    mi_y1: usize,

    // Current tile QP & per-SB CDEF / Loop Restoration reference state
    current_q_index: i32,
    cdef_idx: [4]i8 = .{ -1, -1, -1, -1 },
    lr_wiener_v: [3][3]i32 = @splat(.{ 3, -7, 15 }),
    lr_wiener_h: [3][3]i32 = @splat(.{ 3, -7, 15 }),
    lr_sgr_w: [3][2]i32 = @splat(.{ -32, 31 }),

    // Context arrays (per 4x4 MI unit across full frame for simple indexing)
    mi_cols: usize,
    mi_rows: usize,
    y_mode: []u8,
    uv_mode_map: []u8,
    decoded_y: []bool,
    decoded_uv: []bool,
    skip: []bool,
    seg_id: []u3,
    tx_intra_w: []i8, // log2(tx_w4), -1 unset
    tx_intra_h: []i8, // log2(tx_h4), -1 unset
    part_l: []u8, // partition context: left[y_mi]
    part_a: []u8, // partition context: above[x_mi]
    // Packed coefficient context matching dav1d: bits 0..5 = min(cul_level, 63), bits 6..7 = dc_sign (0=neg, 1=neutral, 2=pos)
    lcoef: []u8,
    ccoef_u: []u8,
    ccoef_v: []u8,

    // Scratch buffers for TU decoding
    coeffs: [1024]i32 = @splat(0),
    levels: [36 * 36]u8 = @splat(0), // padded for neighbour look-ups (bits 0..5: tok, bits 6..7: min(tok,3))

    fn isSmoothMode(m: u8) bool {
        return m == intra.SMOOTH_PRED or m == intra.SMOOTH_V_PRED or m == intra.SMOOTH_H_PRED;
    }

    fn resetTileContexts(self: *Av1Tile) void {
        cdf_mod.initTileCdfs(&self.cdf, self.fh.base_q_idx);
        self.current_q_index = self.fh.base_q_idx;
        @memset(self.part_l[self.mi_y0..@min(self.mi_y1, self.mi_rows)], 0);
        @memset(self.part_a[self.mi_x0..@min(self.mi_x1, self.mi_cols)], 0);
    }

    fn decodeTile(self: *Av1Tile) !void {
        const sb_size4 = self.sh.sbSize4();
        const bl_root: usize = if (self.sh.use_128x128_superblock) 0 else 1;

        var by = self.mi_y0;
        while (by < self.mi_y1) : (by += sb_size4) {
            // Reset Loop Restoration reference parameters at the start of each SB row (dav1d decode.c:2690)
            for (0..3) |p| {
                self.lr_wiener_v[p] = .{ 3, -7, 15 };
                self.lr_wiener_h[p] = .{ 3, -7, 15 };
                self.lr_sgr_w[p] = .{ -32, 31 };
            }
            var bx = self.mi_x0;
            while (bx < self.mi_x1) : (bx += sb_size4) {
                self.readRestorationInfoForSb(bx, by);
                self.cdef_idx = .{ -1, -1, -1, -1 };
                try self.decodeSb(bx, by, bl_root);
            }
        }
    }

    /// Consumes AV1 Loop Restoration unit syntax interleaved before each superblock (dav1d decode.c:2706, 2880).
    /// Thumbnails skip applying the LR filter itself, but MUST consume these EC symbols to keep tile sync.
    fn readRestorationInfoForSb(self: *Av1Tile, bx4: usize, by4: usize) void {
        const sgr_nonzero = [16][2]bool{
            .{ true, true },  .{ true, true },  .{ true, true },  .{ true, true },
            .{ true, true },  .{ true, true },  .{ true, true },  .{ true, true },
            .{ true, true },  .{ true, true },  .{ false, true }, .{ false, true },
            .{ false, true }, .{ false, true }, .{ true, false }, .{ true, false },
        };

        for (0..3) |p| {
            const frame_lr_type = self.fh.lr_type[p];
            if (frame_lr_type == 0) continue;

            const ss: u4 = if (p == 0) 0 else 1;
            const unit_size_log2 = self.fh.lr_unit_size_log2[@intFromBool(p != 0)];
            const unit_size: usize = @as(usize, 1) << unit_size_log2;
            const mask = unit_size - 1;
            const half_unit = unit_size >> 1;

            const y = (by4 * 4) >> ss;
            const h = (self.fh.frame_height + ss) >> ss;
            if ((y & mask) != 0) continue;
            if (y != 0 and y + half_unit > h) continue;

            const x = (bx4 * 4) >> ss;
            const w = (self.fh.frame_width + ss) >> ss;
            if ((x & mask) != 0) continue;
            if (x != 0 and x + half_unit > w) continue;

            // Remapped AV1 lr_type: 0=NONE, 1=WIENER, 2=SGRPROJ, 3=SWITCHABLE
            const unit_type: u2 = if (frame_lr_type == 3)
                @intCast(self.ec.readSymbol(&self.cdf.restore_switchable, 2))
            else if (frame_lr_type == 1)
                @intCast(self.ec.readBoolAdapt(&self.cdf.restore_wiener))
            else
                if (self.ec.readBoolAdapt(&self.cdf.restore_sgrproj) == 1) 2 else 0;

            if (unit_type == 1) {
                // Wiener
                self.lr_wiener_v[p][0] = if (p != 0) 0 else self.ec.readSubexp(self.lr_wiener_v[p][0] + 5, 16, 1) - 5;
                self.lr_wiener_v[p][1] = self.ec.readSubexp(self.lr_wiener_v[p][1] + 23, 32, 2) - 23;
                self.lr_wiener_v[p][2] = self.ec.readSubexp(self.lr_wiener_v[p][2] + 17, 64, 3) - 17;
                self.lr_wiener_h[p][0] = if (p != 0) 0 else self.ec.readSubexp(self.lr_wiener_h[p][0] + 5, 16, 1) - 5;
                self.lr_wiener_h[p][1] = self.ec.readSubexp(self.lr_wiener_h[p][1] + 23, 32, 2) - 23;
                self.lr_wiener_h[p][2] = self.ec.readSubexp(self.lr_wiener_h[p][2] + 17, 64, 3) - 17;
            } else if (unit_type == 2) {
                // SGRPROJ
                const idx = self.ec.readLiteral(4);
                self.lr_sgr_w[p][0] = if (sgr_nonzero[idx][0])
                    self.ec.readSubexp(self.lr_sgr_w[p][0] + 96, 128, 4) - 96
                else
                    0;
                self.lr_sgr_w[p][1] = if (sgr_nonzero[idx][1])
                    self.ec.readSubexp(self.lr_sgr_w[p][1] + 32, 128, 4) - 32
                else
                    95;
            }
        }
    }

    fn decodeSb(self: *Av1Tile, bx4: usize, by4: usize, bl: usize) !void {
        const h_size4: usize = @as(usize, 1) << @intCast(5 - bl); // 32, 16, 8, 4, 2
        const half4: usize = h_size4 >> 1;
        const have_h = (bx4 + half4 < self.fh.mi_cols);
        const have_v = (by4 + half4 < self.fh.mi_rows);

        if (!have_h and !have_v) {
            return self.decodeSb(bx4, by4, bl + 1);
        }

        // Match dav1d `get_partition_ctx`: above is bit 0, left is bit 1
        const mask_shift: u3 = @intCast(4 - bl);
        const a_bit: usize = (self.part_a[bx4] >> mask_shift) & 1;
        const l_bit: usize = (self.part_l[by4] >> mask_shift) & 1;
        const pctx = a_bit + (l_bit << 1);
        const cdf_row = &self.cdf.partition[bl][pctx];

        var p: usize = 0;
        if (have_h and have_v) {
            const n_sym = tables.PARTITION_TYPE_COUNT[bl];
            p = self.ec.readSymbol(cdf_row, n_sym);
        } else if (have_h) {
            const prob = gatherTopPartitionProb(cdf_row, bl);
            p = if (self.ec.readBoolProb(prob) == 1) 3 else 1; // SPLIT or H
        } else {
            const prob = gatherLeftPartitionProb(cdf_row, bl);
            p = if (self.ec.readBoolProb(prob) == 1) 3 else 2; // SPLIT or V
        }

        // Handle partitions (0=NONE, 1=H, 2=V, 3=SPLIT, 4=T_TOP, 5=T_BOT, 6=T_LEFT, 7=T_RIGHT, 8=H4, 9=V4)
        const bs_pair = tables.BLOCK_SIZES[bl][p];
        switch (p) {
            0 => try self.decodeBlock(bx4, by4, bs_pair[0]),
            1 => {
                try self.decodeBlock(bx4, by4, bs_pair[0]);
                if (have_v) try self.decodeBlock(bx4, by4 + half4, bs_pair[0]);
            },
            2 => {
                try self.decodeBlock(bx4, by4, bs_pair[0]);
                if (have_h) try self.decodeBlock(bx4 + half4, by4, bs_pair[0]);
            },
            3 => {
                if (bl == 4) {
                    const b4 = bs_pair[0];
                    try self.decodeBlock(bx4, by4, b4);
                    try self.decodeBlock(bx4 + 1, by4, b4);
                    try self.decodeBlock(bx4, by4 + 1, b4);
                    try self.decodeBlock(bx4 + 1, by4 + 1, b4);
                } else {
                    try self.decodeSb(bx4, by4, bl + 1);
                    if (have_h) try self.decodeSb(bx4 + half4, by4, bl + 1);
                    if (have_v) try self.decodeSb(bx4, by4 + half4, bl + 1);
                    if (have_h and have_v) try self.decodeSb(bx4 + half4, by4 + half4, bl + 1);
                }
            },
            4 => { // T_TOP_SPLIT: 2 square on top, 1 wide on bottom
                const sq = bs_pair[0];
                const wide = bs_pair[1];
                try self.decodeBlock(bx4, by4, sq);
                try self.decodeBlock(bx4 + half4, by4, sq);
                try self.decodeBlock(bx4, by4 + half4, wide);
            },
            5 => { // T_BOTTOM_SPLIT
                const wide = bs_pair[0];
                const sq = bs_pair[1];
                try self.decodeBlock(bx4, by4, wide);
                try self.decodeBlock(bx4, by4 + half4, sq);
                try self.decodeBlock(bx4 + half4, by4 + half4, sq);
            },
            6 => { // T_LEFT_SPLIT
                const sq = bs_pair[0];
                const tall = bs_pair[1];
                try self.decodeBlock(bx4, by4, sq);
                try self.decodeBlock(bx4, by4 + half4, sq);
                try self.decodeBlock(bx4 + half4, by4, tall);
            },
            7 => { // T_RIGHT_SPLIT
                const tall = bs_pair[0];
                const sq = bs_pair[1];
                try self.decodeBlock(bx4, by4, tall);
                try self.decodeBlock(bx4 + half4, by4, sq);
                try self.decodeBlock(bx4 + half4, by4 + half4, sq);
            },
            8 => { // H4
                const step = h_size4 >> 2;
                const b = bs_pair[0];
                for (0..4) |k| {
                    if (by4 + k * step < self.fh.mi_rows) {
                        try self.decodeBlock(bx4, by4 + k * step, b);
                    }
                }
            },
            9 => { // V4
                const step = h_size4 >> 2;
                const b = bs_pair[0];
                for (0..4) |k| {
                    if (bx4 + k * step < self.fh.mi_cols) {
                        try self.decodeBlock(bx4 + k * step, by4, b);
                    }
                }
            },
            else => {},
        }

        // Update above/left partition contexts (matching dav1d `decode_sb`)
        if (p != 3 or bl == 4) {
            const al_a = tables.AL_PART_CTX[0][bl][p];
            const al_l = tables.AL_PART_CTX[1][bl][p];
            if (al_a >= 0) {
                const a_val: u8 = @intCast(al_a);
                const end_x = @min(bx4 + h_size4, self.mi_cols);
                @memset(self.part_a[bx4..end_x], a_val);
            }
            if (al_l >= 0) {
                const l_val: u8 = @intCast(al_l);
                const end_y = @min(by4 + h_size4, self.mi_rows);
                @memset(self.part_l[by4..end_y], l_val);
            }
        }
    }

    fn decodeBlock(self: *Av1Tile, bx4: usize, by4: usize, bs: u8) !void {
        const bdims = tables.BLOCK_DIMS[bs];
        const bw4: usize = bdims[0];
        const bh4: usize = bdims[1];
        const cbw4: usize = (bw4 + 1) >> 1;
        const cbh4: usize = (bh4 + 1) >> 1;
        const w4: usize = @min(bw4, self.fh.mi_cols - bx4);
        const h4: usize = @min(bh4, self.fh.mi_rows - by4);
        const cw4: usize = (w4 + 1) >> 1;
        const ch4: usize = (h4 + 1) >> 1;
        const have_left = (bx4 > self.mi_x0);
        const have_top = (by4 > self.mi_y0);
        const has_chroma = !self.sh.mono_chrome and
            (bw4 > 1 or (bx4 & 1) != 0) and
            (bh4 > 1 or (by4 & 1) != 0);

        // 1. Segment ID (preskip vs postskip)
        var seg: u3 = 0;
        if (self.fh.segmentation_enabled and self.fh.segmentation_update_map and self.fh.seg_id_preskip) {
            seg = @intCast(self.ec.readSymbol(&self.cdf.seg_id[0], @as(usize, self.fh.last_active_seg_id) + 1));
        }

        // 2. Skip flag
        const seg_skip = self.fh.segmentation_enabled and self.fh.seg_feature_enabled[seg][6];
        var skip: bool = seg_skip;
        if (!seg_skip) {
            const skip_ctx: usize =
                @as(usize, @intFromBool(have_left and self.skip[by4 * self.mi_cols + bx4 - 1])) +
                @as(usize, @intFromBool(have_top and self.skip[(by4 - 1) * self.mi_cols + bx4]));
            skip = self.ec.readBoolAdapt(&self.cdf.skip[skip_ctx]) == 1;
        }

        // 2b. Segment ID (postskip)
        if (self.fh.segmentation_enabled and self.fh.segmentation_update_map and !self.fh.seg_id_preskip) {
            if (!skip) {
                seg = @intCast(self.ec.readSymbol(&self.cdf.seg_id[0], @as(usize, self.fh.last_active_seg_id) + 1));
            }
        }

        // 2c. CDEF index (once per 64x64 unit on first non-skip block, matching dav1d decode.c:1153)
        if (!skip) {
            const cdef_slot: usize = if (self.sh.use_128x128_superblock)
                ((bx4 & 16) >> 4) + ((by4 & 16) >> 3)
            else
                0;
            if (self.cdef_idx[cdef_slot] == -1) {
                const v: i8 = if (self.fh.cdef_bits > 0) @intCast(self.ec.readLiteral(self.fh.cdef_bits)) else 0;
                self.cdef_idx[cdef_slot] = v;
                if (bw4 > 16) self.cdef_idx[cdef_slot + 1] = v;
                if (bh4 > 16) self.cdef_idx[cdef_slot + 2] = v;
                if (bw4 == 32 and bh4 == 32) self.cdef_idx[cdef_slot + 3] = v;
            }
        }

        // 3. Delta Q / Delta LF (at superblock origin only, matching dav1d decode.c:1165)
        const sb_mask: usize = if (self.sh.use_128x128_superblock) 31 else 15;
        if (((bx4 | by4) & sb_mask) == 0) {
            const sb_bs: u8 = if (self.sh.use_128x128_superblock) @intCast(tables.BS_128x128) else @intCast(tables.BS_64x64);
            const have_delta_q = self.fh.delta_q_present and (bs != sb_bs or !skip);
            if (have_delta_q) {
                const dq = self.ec.readDelta(&self.cdf.delta_q);
                self.current_q_index = std.math.clamp(self.current_q_index + (dq << self.fh.delta_q_res), 1, 255);
                if (self.fh.delta_lf_present) {
                    const num_lf: usize = if (self.fh.delta_lf_multi) (if (self.sh.mono_chrome) 2 else 4) else 1;
                    for (0..num_lf) |i| {
                        const cdf_idx: usize = if (self.fh.delta_lf_multi) i + 1 else 0;
                        _ = self.ec.readDelta(&self.cdf.delta_lf[cdf_idx]);
                    }
                }
            }
        }

        // 4. IntraBC check (if enabled — only error if actually used on a block)
        if (self.fh.allow_intrabc) {
            const is_intrabc = self.ec.readBoolAdapt(&self.cdf.intrabc) == 1;
            if (is_intrabc) return error.UnsupportedScreenContent;
        }

        // 5. Y intra mode (using kfym context from above & left modes)
        const a_mode: usize = if (have_top) tables.INTRA_MODE_CTX[self.y_mode[(by4 - 1) * self.mi_cols + bx4]] else 0;
        const l_mode: usize = if (have_left) tables.INTRA_MODE_CTX[self.y_mode[by4 * self.mi_cols + bx4 - 1]] else 0;
        const ym: u8 = @intCast(self.ec.readSymbol(&self.cdf.kfym[a_mode][l_mode], 12));

        // 6. Angle delta Y
        var angle_delta_y: i8 = 0;
        if (bdims[2] + bdims[3] >= 2 and ym >= 1 and ym <= 8) {
            const sym: i32 = @intCast(self.ec.readSymbol(&self.cdf.angle_delta[ym - 1], 6));
            angle_delta_y = @intCast(sym - 3);
        }

        // Compute effective block Q index (base/delta_q + segment feature 0)
        var qidx: i32 = self.current_q_index;
        if (self.fh.segmentation_enabled and self.fh.seg_feature_enabled[seg][0]) {
            qidx = std.math.clamp(qidx + self.fh.seg_feature_data[seg][0], 0, 255);
        }
        const lossless = self.fh.isLossless(qidx);

        // 7. UV mode + CFL / angle delta UV
        var uv_mode: u8 = 0;
        var angle_delta_uv: i8 = 0;
        var cfl_alpha_u: i32 = 0;
        var cfl_alpha_v: i32 = 0;

        if (has_chroma) {
            const cfl_allowed = isCflAllowed(bw4, bh4, cbw4, cbh4, lossless);
            const n_uv_sym: usize = if (cfl_allowed) 13 else 12;
            uv_mode = @intCast(self.ec.readSymbol(&self.cdf.uv_mode[@intFromBool(cfl_allowed)][ym], n_uv_sym));
            if (uv_mode == intra.CFL_PRED) {
                const sign = self.ec.readSymbol(&self.cdf.cfl_sign, 7) + 1;
                const s_u = sign / 3; // 0=zero, 1=neg, 2=pos
                const s_v = sign % 3;
                if (s_u != 0) {
                    const ctx: usize = @as(usize, @intFromBool(s_u == 2)) * 3 + s_v;
                    const mag: i32 = @intCast(self.ec.readSymbol(&self.cdf.cfl_alpha[ctx], 15) + 1);
                    cfl_alpha_u = if ((s_u & 1) != 0) -mag else mag;
                }
                if (s_v != 0) {
                    const ctx: usize = @as(usize, @intFromBool(s_v == 2)) * 3 + s_u;
                    const mag: i32 = @intCast(self.ec.readSymbol(&self.cdf.cfl_alpha[ctx], 15) + 1);
                    cfl_alpha_v = if ((s_v & 1) != 0) -mag else mag;
                }
            } else if (bdims[2] + bdims[3] >= 2 and uv_mode >= 1 and uv_mode <= 8) {
                const sym: i32 = @intCast(self.ec.readSymbol(&self.cdf.angle_delta[uv_mode - 1], 6));
                angle_delta_uv = @intCast(sym - 3);
            }
        }

        // 8. Palette mode check (when allow_screen_content_tools is true)
        if (self.fh.allow_screen_content_tools and @max(bw4, bh4) <= 16 and bw4 + bh4 >= 4) {
            const sz_ctx: usize = @as(usize, bdims[2]) + @as(usize, bdims[3]) - 2;
            if (ym == 0) {
                if (self.ec.readBoolAdapt(&self.cdf.pal_y[sz_ctx][0]) == 1) return error.UnsupportedScreenContent;
            }
            if (has_chroma and uv_mode == 0) {
                if (self.ec.readBoolAdapt(&self.cdf.pal_uv[0]) == 1) return error.UnsupportedScreenContent;
            }
        }

        // 9. Filter intra (if enabled on sequence and block <= 32x32, matching dav1d decode.c:1353)
        var filter_intra_mode: ?u3 = null;
        if (ym == 0 and @max(bdims[2], bdims[3]) <= 3 and self.sh.enable_filter_intra) {
            if (self.ec.readBoolAdapt(&self.cdf.use_filter_intra[bs - tables.BS_32x32]) == 1) {
                filter_intra_mode = @intCast(self.ec.readSymbol(&self.cdf.filter_intra, 4));
            }
        }

        // 10. Transform size for intra block (read even when skip == 1, matching dav1d decode.c:1404)
        var tx_size: u5 = if (lossless) 0 else tables.MAX_TX_FOR_BS[bs][0];
        if (!lossless and self.fh.tx_mode == .select) {
            const tinfo = tables.TXFM_INFO[tx_size];
            if (tinfo.max_tx > 0) {
                const l_tx: i8 = if (have_left) self.tx_intra_h[by4 * self.mi_cols + bx4 - 1] else -1;
                const a_tx: i8 = if (have_top) self.tx_intra_w[(by4 - 1) * self.mi_cols + bx4] else -1;
                const tx_ctx: usize =
                    @as(usize, @intFromBool(l_tx >= @as(i8, tinfo.lh))) +
                    @as(usize, @intFromBool(a_tx >= @as(i8, tinfo.lw)));
                const depth = self.ec.readSymbol(&self.cdf.txsz[tinfo.max_tx - 1][tx_ctx], @min(tinfo.max_tx, 2));
                var k: usize = 0;
                while (k < depth) : (k += 1) {
                    tx_size = tables.TXFM_INFO[tx_size].sub;
                }
            }
        }

        const c_tx_size: u5 = if (lossless) 0 else tables.MAX_TX_FOR_BS[bs][1];
        const tinfo_y = tables.TXFM_INFO[tx_size];

        // 11. Interleaved 64x64 sub-block intra prediction + coefficient decoding (matching dav1d read_coef_blocks)
        const eff_y_mode: u8 = if (filter_intra_mode) |fim| tables.FILTER_MODE_TO_YMODE[fim] else ym;
        const pred_uv_mode: u8 = if (uv_mode == intra.CFL_PRED) intra.DC_PRED else uv_mode;
        const c_mi_cols = self.fh.mi_cols >> 1;
        const c_mi_rows = self.fh.mi_rows >> 1;
        const is_sm_y = (have_top and isSmoothMode(self.y_mode[(by4 - 1) * self.mi_cols + bx4])) or
            (have_left and isSmoothMode(self.y_mode[by4 * self.mi_cols + bx4 - 1]));

        var init_y: usize = 0;
        while (init_y < h4) : (init_y += 16) {
            const sub_h4 = @min(h4, init_y + 16);
            var init_x: usize = 0;
            while (init_x < w4) : (init_x += 16) {
                const sub_w4 = @min(w4, init_x + 16);
                self.decodeLumaSubblock(
                    bx4,
                    by4,
                    init_x,
                    init_y,
                    sub_w4,
                    sub_h4,
                    tx_size,
                    bdims[2],
                    bdims[3],
                    ym,
                    eff_y_mode,
                    angle_delta_y,
                    filter_intra_mode,
                    is_sm_y,
                    skip,
                    lossless,
                    qidx,
                );
                if (has_chroma) {
                    self.decodeChromaSubblock(
                        bx4,
                        by4,
                        init_x,
                        init_y,
                        cw4,
                        ch4,
                        cbw4,
                        cbh4,
                        tinfo_y.w4,
                        tinfo_y.h4,
                        c_tx_size,
                        bdims[2],
                        bdims[3],
                        uv_mode,
                        pred_uv_mode,
                        angle_delta_uv,
                        cfl_alpha_u,
                        cfl_alpha_v,
                        skip,
                        lossless,
                        qidx,
                    );
                }
            }
        }

        // 12. Update block context maps (even when skip == 1, matching dav1d decode.c:1437)
        const y_end = @min(by4 + bh4, self.mi_rows);
        const x_end = @min(bx4 + bw4, self.mi_cols);
        for (by4..y_end) |yy| {
            for (bx4..x_end) |xx| {
                const idx = yy * self.mi_cols + xx;
                self.y_mode[idx] = ym;
                self.skip[idx] = skip;
                self.seg_id[idx] = seg;
                self.tx_intra_w[idx] = @intCast(tinfo_y.lw);
                self.tx_intra_h[idx] = @intCast(tinfo_y.lh);
            }
        }
        if (has_chroma) {
            const cx_b = bx4 >> 1;
            const cy_b = by4 >> 1;
            const cy_end = @min(cy_b + cbh4, c_mi_rows);
            const cx_end = @min(cx_b + cbw4, c_mi_cols);
            for (cy_b..cy_end) |cyy| {
                @memset(self.uv_mode_map[cyy * c_mi_cols + cx_b .. cyy * c_mi_cols + cx_end], uv_mode);
                @memset(self.decoded_uv[cyy * c_mi_cols + cx_b .. cyy * c_mi_cols + cx_end], true);
            }
        }
    }

    fn computeTopRightLen(
        decoded: []const bool,
        map_stride: usize,
        x4: usize,
        y4: usize,
        w4: usize,
        tile_x1: usize,
        frame_w: usize,
    ) usize {
        var tr_len: usize = 0;
        var k: usize = 0;
        while (k < w4 and x4 + w4 + k < tile_x1) : (k += 1) {
            if (!decoded[(y4 - 1) * map_stride + x4 + w4 + k]) break;
            tr_len += 4;
        }
        return @min(tr_len, frame_w -| (x4 * 4 + w4 * 4));
    }

    fn computeBottomLeftLen(
        decoded: []const bool,
        map_stride: usize,
        x4: usize,
        y4: usize,
        h4: usize,
        tile_y1: usize,
        frame_h: usize,
    ) usize {
        var bl_len: usize = 0;
        var k: usize = 0;
        while (k < h4 and y4 + h4 + k < tile_y1) : (k += 1) {
            if (!decoded[(y4 + h4 + k) * map_stride + x4 - 1]) break;
            bl_len += 4;
        }
        return @min(bl_len, frame_h -| (y4 * 4 + h4 * 4));
    }

    fn decodeLumaSubblock(
        self: *Av1Tile,
        bx4: usize,
        by4: usize,
        init_x: usize,
        init_y: usize,
        sub_w4: usize,
        sub_h4: usize,
        tx_size: u5,
        blk_lw: u8,
        blk_lh: u8,
        ym: u8,
        eff_y_mode: u8,
        angle_delta_y: i8,
        filter_intra_mode: ?u3,
        is_sm_y: bool,
        skip: bool,
        lossless: bool,
        qidx: i32,
    ) void {
        const tinfo_y = tables.TXFM_INFO[tx_size];
        const tw_px: usize = @as(usize, tinfo_y.w4) * 4;
        const th_px: usize = @as(usize, tinfo_y.h4) * 4;

        var yy = init_y;
        while (yy < sub_h4) : (yy += tinfo_y.h4) {
            var xx = init_x;
            while (xx < sub_w4) : (xx += tinfo_y.w4) {
                const tx4 = bx4 + xx;
                const ty4 = by4 + yy;
                const avail_t = ty4 > self.mi_y0;
                const avail_l = tx4 > self.mi_x0;
                const top_len: usize = if (avail_t) @min(tw_px, self.fh.frame_width -| (tx4 * 4)) else 0;
                const left_len: usize = if (avail_l) @min(th_px, self.fh.frame_height -| (ty4 * 4)) else 0;
                const tr_len = if (avail_t) computeTopRightLen(self.decoded_y, self.mi_cols, tx4, ty4, tinfo_y.w4, self.mi_x1, self.fh.frame_width) else 0;
                const bl_len = if (avail_l) computeBottomLeftLen(self.decoded_y, self.mi_cols, tx4, ty4, tinfo_y.h4, self.mi_y1, self.fh.frame_height) else 0;

                intra.predictIntra(self.y_plane, self.y_stride, tx4 * 4, ty4 * 4, tw_px, th_px, self.sh.bit_depth, .{
                    .mode = ym,
                    .angle_delta = angle_delta_y,
                    .filter_intra_mode = filter_intra_mode,
                    .enable_intra_edge_filter = self.sh.enable_intra_edge_filter,
                    .is_sm = is_sm_y,
                    .has_left = avail_l,
                    .has_top = avail_t,
                    .top_len = top_len,
                    .left_len = left_len,
                    .tr_len = tr_len,
                    .bl_len = bl_len,
                }, self.fh.mi_cols * 4, self.fh.mi_rows * 4);

                if (!skip) {
                    const res = self.decodeCoeffs(0, tx4, ty4, tx_size, blk_lw, blk_lh, eff_y_mode, lossless, qidx);
                    if (res.eob >= 0) {
                        transform.dequantAndInvTransformAdd(
                            self.coeffs[0 .. @as(usize, @min(tw_px, 32)) * @as(usize, @min(th_px, 32))],
                            tx_size,
                            res.tx_type,
                            @intCast(res.eob + 1),
                            @intCast(qidx),
                            self.fh.delta_q_y_dc,
                            0,
                            self.sh.bit_depth,
                            self.y_plane,
                            self.y_stride,
                            tx4 * 4,
                            ty4 * 4,
                        );
                    }
                    self.setCoefCtx(0, tx4, ty4, tinfo_y.w4, tinfo_y.h4, res.cf_ctx);
                } else {
                    self.setCoefCtx(0, tx4, ty4, tinfo_y.w4, tinfo_y.h4, 0x40);
                }
                for (ty4..@min(ty4 + tinfo_y.h4, self.mi_rows)) |dy| {
                    @memset(self.decoded_y[dy * self.mi_cols + tx4 .. dy * self.mi_cols + @min(tx4 + tinfo_y.w4, self.mi_cols)], true);
                }
            }
        }
    }

    fn decodeChromaSubblock(
        self: *Av1Tile,
        bx4: usize,
        by4: usize,
        init_x: usize,
        init_y: usize,
        cw4: usize,
        ch4: usize,
        cbw4: usize,
        cbh4: usize,
        y_tx_w4: usize,
        y_tx_h4: usize,
        c_tx_size: u5,
        blk_lw: u8,
        blk_lh: u8,
        uv_mode: u8,
        pred_uv_mode: u8,
        angle_delta_uv: i8,
        cfl_alpha_u: i32,
        cfl_alpha_v: i32,
        skip: bool,
        lossless: bool,
        qidx: i32,
    ) void {
        const cinfo = tables.TXFM_INFO[c_tx_size];
        const cw_px: usize = @as(usize, cinfo.w4) * 4;
        const ch_px: usize = @as(usize, cinfo.h4) * 4;
        const c_mi_cols = self.fh.mi_cols >> 1;
        const c_mi_rows = self.fh.mi_rows >> 1;
        const sub_ch4 = @min(ch4, (init_y + 16) >> 1);
        const sub_cw4 = @min(cw4, (init_x + 16) >> 1);
        const c_tile_x0 = self.mi_x0 >> 1;
        const c_tile_y0 = self.mi_y0 >> 1;
        const c_tile_x1 = self.mi_x1 >> 1;
        const c_tile_y1 = self.mi_y1 >> 1;
        const cx_base = bx4 >> 1;
        const cy_base = by4 >> 1;
        const c_frame_w = (self.fh.frame_width + 1) >> 1;
        const c_frame_h = (self.fh.frame_height + 1) >> 1;
        const is_sm_uv = (cy_base > c_tile_y0 and isSmoothMode(self.uv_mode_map[(cy_base - 1) * c_mi_cols + cx_base])) or
            (cx_base > c_tile_x0 and isSmoothMode(self.uv_mode_map[cy_base * c_mi_cols + cx_base - 1]));
        const furthest_r = ((cw4 << 1) + y_tx_w4 - 1) & ~(y_tx_w4 - 1);
        const furthest_b = ((ch4 << 1) + y_tx_h4 - 1) & ~(y_tx_h4 - 1);
        const cfl_w_pad = (cbw4 -| (furthest_r >> 1)) * 4;
        const cfl_h_pad = (cbh4 -| (furthest_b >> 1)) * 4;

        inline for ([_]struct { plane: u2, buf: []u16, dc_dq: i32, ac_dq: i32, alpha: i32 }{
            .{ .plane = 1, .buf = self.u_plane, .dc_dq = self.fh.delta_q_u_dc, .ac_dq = self.fh.delta_q_u_ac, .alpha = cfl_alpha_u },
            .{ .plane = 2, .buf = self.v_plane, .dc_dq = self.fh.delta_q_v_dc, .ac_dq = self.fh.delta_q_v_ac, .alpha = cfl_alpha_v },
        }) |cp| {
            var cyy = init_y >> 1;
            while (cyy < sub_ch4) : (cyy += cinfo.h4) {
                var cxx = init_x >> 1;
                while (cxx < sub_cw4) : (cxx += cinfo.w4) {
                    const cx4 = cx_base + cxx;
                    const cy4 = cy_base + cyy;
                    const c_avail_t = cy4 > c_tile_y0;
                    const c_avail_l = cx4 > c_tile_x0;
                    const c_top_len = if (c_avail_t) @min(cw_px, c_frame_w -| (cx4 * 4)) else 0;
                    const c_left_len = if (c_avail_l) @min(ch_px, c_frame_h -| (cy4 * 4)) else 0;
                    const c_tr_len = if (c_avail_t) computeTopRightLen(self.decoded_uv, c_mi_cols, cx4, cy4, cinfo.w4, c_tile_x1, c_frame_w) else 0;
                    const c_bl_len = if (c_avail_l) computeBottomLeftLen(self.decoded_uv, c_mi_cols, cx4, cy4, cinfo.h4, c_tile_y1, c_frame_h) else 0;

                    intra.predictIntra(cp.buf, self.c_stride, cx4 * 4, cy4 * 4, cw_px, ch_px, self.sh.bit_depth, .{
                        .mode = pred_uv_mode,
                        .angle_delta = angle_delta_uv,
                        .enable_intra_edge_filter = self.sh.enable_intra_edge_filter,
                        .is_sm = is_sm_uv,
                        .has_left = c_avail_l,
                        .has_top = c_avail_t,
                        .top_len = c_top_len,
                        .left_len = c_left_len,
                        .tr_len = c_tr_len,
                        .bl_len = c_bl_len,
                    }, c_mi_cols * 4, c_mi_rows * 4);
                    if (uv_mode == intra.CFL_PRED and cp.alpha != 0) {
                        intra.predictCflAdd(self.y_plane, self.y_stride, cp.buf, self.c_stride, cx4 * 4, cy4 * 4, cw_px, ch_px, cfl_w_pad, cfl_h_pad, cp.alpha, self.sh.bit_depth);
                    }

                    if (!skip) {
                        const res = self.decodeCoeffs(cp.plane, cx4, cy4, c_tx_size, blk_lw, blk_lh, pred_uv_mode, lossless, qidx);
                        if (res.eob >= 0) {
                            transform.dequantAndInvTransformAdd(
                                self.coeffs[0 .. @as(usize, @min(cw_px, 32)) * @as(usize, @min(ch_px, 32))],
                                c_tx_size,
                                res.tx_type,
                                @intCast(res.eob + 1),
                                @intCast(qidx),
                                cp.dc_dq,
                                cp.ac_dq,
                                self.sh.bit_depth,
                                cp.buf,
                                self.c_stride,
                                cx4 * 4,
                                cy4 * 4,
                            );
                        }
                        self.setCoefCtx(cp.plane, cx4, cy4, cinfo.w4, cinfo.h4, res.cf_ctx);
                    } else {
                        self.setCoefCtx(cp.plane, cx4, cy4, cinfo.w4, cinfo.h4, 0x40);
                    }
                }
            }
        }
    }

    fn setCoefCtx(self: *Av1Tile, plane: u2, x4: usize, y4: usize, w4: usize, h4: usize, val: u8) void {
        const stride = if (plane == 0) self.mi_cols else self.mi_cols >> 1;
        const rows = if (plane == 0) self.mi_rows else self.mi_rows >> 1;
        const arr = switch (plane) {
            0 => self.lcoef,
            1 => self.ccoef_u,
            else => self.ccoef_v,
        };
        const y_end = @min(y4 + h4, rows);
        const x_end = @min(x4 + w4, stride);
        for (y4..y_end) |yy| {
            @memset(arr[yy * stride + x4 .. yy * stride + x_end], val);
        }
    }

    fn getSkipCtx(
        self: *const Av1Tile,
        plane: u2,
        x4: usize,
        y4: usize,
        tx_size: u5,
        blk_lw: u8,
        blk_lh: u8,
    ) usize {
        const tinfo = tables.TXFM_INFO[tx_size];
        const stride = if (plane == 0) self.mi_cols else self.mi_cols >> 1;
        const rows = if (plane == 0) self.mi_rows else self.mi_rows >> 1;
        const tile_x0 = if (plane == 0) self.mi_x0 else self.mi_x0 >> 1;
        const tile_y0 = if (plane == 0) self.mi_y0 else self.mi_y0 >> 1;
        const arr = switch (plane) {
            0 => self.lcoef,
            1 => self.ccoef_u,
            else => self.ccoef_v,
        };

        if (plane != 0) {
            const c_blw: u8 = blk_lw - @intFromBool(blk_lw > 0);
            const c_blh: u8 = blk_lh - @intFromBool(blk_lh > 0);
            const not_one_blk: usize = @intFromBool(c_blw > tinfo.lw or c_blh > tinfo.lh);
            var ca: usize = 0;
            if (y4 > tile_y0) {
                for (0..@min(tinfo.w4, stride -| x4)) |i| {
                    if (arr[(y4 - 1) * stride + x4 + i] != 0x40) {
                        ca = 1;
                        break;
                    }
                }
            }
            var cl: usize = 0;
            if (x4 > tile_x0) {
                for (0..@min(tinfo.h4, rows -| y4)) |i| {
                    if (arr[(y4 + i) * stride + x4 - 1] != 0x40) {
                        cl = 1;
                        break;
                    }
                }
            }
            return 7 + not_one_blk * 3 + ca + cl;
        }

        if (blk_lw == tinfo.lw and blk_lh == tinfo.lh) {
            return 0;
        }

        var la: u8 = 0;
        if (y4 > tile_y0) {
            for (0..@min(tinfo.w4, stride -| x4)) |i| {
                la |= arr[(y4 - 1) * stride + x4 + i];
            }
        }
        var ll: u8 = 0;
        if (x4 > tile_x0) {
            for (0..@min(tinfo.h4, rows -| y4)) |i| {
                ll |= arr[(y4 + i) * stride + x4 - 1];
            }
        }
        return tables.SKIP_CTX[@min(la & 0x3F, 4)][@min(ll & 0x3F, 4)];
    }

    fn getDcSignCtx(self: *const Av1Tile, plane: u2, x4: usize, y4: usize, w4: usize, h4: usize) usize {
        const stride = if (plane == 0) self.mi_cols else self.mi_cols >> 1;
        const rows = if (plane == 0) self.mi_rows else self.mi_rows >> 1;
        const tile_x0 = if (plane == 0) self.mi_x0 else self.mi_x0 >> 1;
        const tile_y0 = if (plane == 0) self.mi_y0 else self.mi_y0 >> 1;
        const arr = switch (plane) {
            0 => self.lcoef,
            1 => self.ccoef_u,
            else => self.ccoef_v,
        };
        var s: i32 = 0;
        if (y4 > tile_y0) {
            for (0..@min(w4, stride -| x4)) |i| {
                const v: i32 = arr[(y4 - 1) * stride + x4 + i] >> 6;
                s += v - 1;
            }
        }
        if (x4 > tile_x0) {
            for (0..@min(h4, rows -| y4)) |i| {
                const v: i32 = arr[(y4 + i) * stride + x4 - 1] >> 6;
                s += v - 1;
            }
        }
        return @as(usize, @intFromBool(s != 0)) + @as(usize, @intFromBool(s > 0));
    }

    fn decodeCoeffs(
        self: *Av1Tile,
        plane: u2,
        x4: usize,
        y4: usize,
        tx_size: u5,
        blk_lw: u8,
        blk_lh: u8,
        intra_mode: u8,
        lossless: bool,
        qidx: i32,
    ) struct { eob: isize, tx_type: u8, cf_ctx: u8 } {
        const tinfo = tables.TXFM_INFO[tx_size];
        const w4 = tinfo.w4;
        const h4 = tinfo.h4;
        const cw: usize = @min(w4 * 4, 32);
        const ch: usize = @min(h4 * 4, 32);
        const chroma: usize = @intFromBool(plane != 0);
        const tx_ctx: usize = @as(usize, tinfo.ctx) * 2 + chroma;

        // 1. txb_skip (matching dav1d recon_tmpl.c:345)
        const skip_ctx = self.getSkipCtx(plane, x4, y4, tx_size, blk_lw, blk_lh);
        if (self.ec.readBoolAdapt(&self.cdf.coef_skip[tinfo.ctx][skip_ctx]) == 1) {
            return .{ .eob = -1, .tx_type = if (lossless) tables.WHT_WHT else tables.DCT_DCT, .cf_ctx = 0x40 };
        }

        // 2. Transform type (matching dav1d recon_tmpl.c:356-386)
        var tx_type: u8 = tables.DCT_DCT;
        if (lossless) {
            tx_type = tables.WHT_WHT;
        } else if (tinfo.max_tx >= 3) { // TX_32X32 or TX_64X64 -> max + intra >= TX_64X64
            tx_type = tables.DCT_DCT;
        } else if (plane != 0) {
            tx_type = tables.TXTP_FROM_UVMODE[intra_mode];
        } else if (qidx == 0) {
            tx_type = tables.DCT_DCT;
        } else {
            if (self.fh.reduced_tx_set or tinfo.min_tx == 2) {
                const sym = self.ec.readSymbol(&self.cdf.txtp_intra2[tinfo.min_tx][intra_mode], 4);
                tx_type = tables.TXTP_INTRA2[sym];
            } else {
                const sym = self.ec.readSymbol(&self.cdf.txtp_intra1[tinfo.min_tx][intra_mode], 6);
                tx_type = tables.TXTP_INTRA1[sym];
            }
        }

        const slw: u5 = @min(tinfo.lw, 3);
        const slh: u5 = @min(tinfo.lh, 3);
        const tx2dszctx: usize = @as(usize, slw) + @as(usize, slh);
        const tx_class = tables.TX_TYPE_CLASS[tx_type];
        const is_1d: usize = @intFromBool(tx_class != 0);

        // 3. EOB bin (0-based eob, matching dav1d recon_tmpl.c:414-445)
        var eob: usize = switch (tx2dszctx) {
            0 => self.ec.readSymbol(&self.cdf.eob_bin_16[chroma][is_1d], 4),
            1 => self.ec.readSymbol(&self.cdf.eob_bin_32[chroma][is_1d], 5),
            2 => self.ec.readSymbol(&self.cdf.eob_bin_64[chroma][is_1d], 6),
            3 => self.ec.readSymbol(&self.cdf.eob_bin_128[chroma][is_1d], 7),
            4 => self.ec.readSymbol(&self.cdf.eob_bin_256[chroma][is_1d], 8),
            5 => self.ec.readSymbol(&self.cdf.eob_bin_512[chroma], 9),
            else => self.ec.readSymbol(&self.cdf.eob_bin_1024[chroma], 10),
        };
        if (eob > 1) {
            const eob_bin: u5 = @intCast(eob - 2);
            const hi_bit = self.ec.readBoolAdapt(&self.cdf.eob_hi_bit[tx_ctx][eob_bin]);
            const extra: usize = if (eob_bin > 0) @intCast(self.ec.readLiteral(eob_bin)) else 0;
            eob = ((@as(usize, hi_bit) | 2) << eob_bin) | extra;
        }
        const eob_size = cw * ch;
        if (eob >= eob_size) eob = eob_size - 1;

        // 4. Base tokens + hi_tok (matching dav1d recon_tmpl.c:448-601)
        const eob_cdf = &self.cdf.eob_base_tok[tx_ctx];
        const hi_cdf = &self.cdf.br_tok[@min(tinfo.ctx, 3)][chroma];
        @memset(self.coeffs[0..eob_size], 0);

        var dc_tok: u32 = 0;
        if (eob == 0) {
            const tok_br = self.ec.readSymbol(&eob_cdf[0], 2);
            dc_tok = @intCast(1 + tok_br);
            if (tok_br == 2) {
                dc_tok = self.ec.readHiTok(&hi_cdf[0]);
            }
        } else {
            const log2_cw: u4 = @intCast(slw + 2);
            const log2_ch: u4 = @intCast(slh + 2);
            const cw_mask: usize = cw - 1;
            const ch_mask: usize = ch - 1;
            const scan2d = scan_mod.SCANS_2D[tx_size];
            const rel: usize = if (cw == ch) 0 else if (cw > ch) 1 else 2;
            const lo_off = &tables.LO_CTX_OFFSETS[rel];

            // Stride for padded levels buffer (row/col indexed as dav1d)
            const p_stride: usize = if (tx_class == 0) ch else 16;
            const p_len: usize = if (tx_class == 0)
                ch * (cw + 2)
            else if (tx_class == 1)
                16 * (ch + 2)
            else
                16 * (cw + 2);
            @memset(self.levels[0..p_len], 0);

            // Helper: map position index -> (col, row, lv_x, lv_y)
            const eob_ctx: usize = 1 +
                @as(usize, @intFromBool(eob > (@as(usize, 2) << @intCast(tx2dszctx)))) +
                @as(usize, @intFromBool(eob > (@as(usize, 4) << @intCast(tx2dszctx))));
            const eob_tok = self.ec.readSymbol(&eob_cdf[eob_ctx], 2);
            var tok: u32 = @intCast(eob_tok + 1);
            var lv_tok: u8 = @intCast(tok * 0x41);

            const ec_eob = scanCoord(tx_class, scan2d, eob, cw_mask, ch_mask, log2_cw, log2_ch);
            if (eob_tok == 2) {
                const br_c: usize = if (if (tx_class == 0) (ec_eob.lx | ec_eob.ly) > 1 else ec_eob.ly != 0) 14 else 7;
                tok = self.ec.readHiTok(&hi_cdf[br_c]);
                lv_tok = @intCast(tok + (3 << 6));
            }
            self.coeffs[ec_eob.row * cw + ec_eob.col] = @intCast(tok);
            self.levels[ec_eob.lx * p_stride + ec_eob.ly] = lv_tok;

            // AC coefficients in reverse order: eob-1 down to 1
            var i: usize = eob - 1;
            while (i > 0) : (i -= 1) {
                const c = scanCoord(tx_class, scan2d, i, cw_mask, ch_mask, log2_cw, log2_ch);
                const base_idx = c.lx * p_stride + c.ly;
                var mag: u32 = @as(u32, self.levels[base_idx + 1]) + @as(u32, self.levels[base_idx + p_stride]);
                var hi_mag: u32 = undefined;
                var lctx: usize = undefined;
                if (tx_class == 0) {
                    mag += self.levels[base_idx + p_stride + 1];
                    hi_mag = mag;
                    mag += @as(u32, self.levels[base_idx + 2]) + @as(u32, self.levels[base_idx + 2 * p_stride]);
                    lctx = lo_off[@min(c.ly, 4)][@min(c.lx, 4)];
                } else {
                    mag += self.levels[base_idx + 2];
                    hi_mag = mag;
                    mag += @as(u32, self.levels[base_idx + 3]) + @as(u32, self.levels[base_idx + 4]);
                    lctx = if (c.ly > 1) 10 else c.ly * 5;
                }
                lctx += if (mag > 512) 4 else (mag + 64) >> 7;

                const lo_cdf = if (tx_class == 0) &self.cdf.base_tok_2d[tx_ctx][lctx] else &self.cdf.base_tok_1d[tx_ctx][lctx];
                var atok: u32 = @intCast(self.ec.readSymbol(lo_cdf, 3));
                if (atok == 3) {
                    const hm = hi_mag & 63;
                    const cond = if (tx_class == 0) (c.lx | c.ly) > 1 else c.ly > 0;
                    const hctx: usize = (if (cond) @as(usize, 14) else 7) + (if (hm > 12) 6 else (hm + 1) >> 1);
                    atok = self.ec.readHiTok(&hi_cdf[hctx]);
                    self.levels[base_idx] = @intCast(atok + (3 << 6));
                } else {
                    self.levels[base_idx] = @intCast(atok * 0x41);
                }
                self.coeffs[c.row * cw + c.col] = @intCast(atok);
            }

            // DC coefficient (pos 0)
            var dc_hi_mag: u32 = 0;
            if (tx_class == 0) {
                dc_tok = @intCast(self.ec.readSymbol(&self.cdf.base_tok_2d[tx_ctx][0], 3));
                if (dc_tok == 3) {
                    dc_hi_mag = (@as(u32, self.levels[1]) + @as(u32, self.levels[p_stride]) + @as(u32, self.levels[p_stride + 1])) & 63;
                }
            } else {
                var mag: u32 = @as(u32, self.levels[1]) + @as(u32, self.levels[p_stride]) + @as(u32, self.levels[2]);
                dc_hi_mag = mag & 63;
                mag += @as(u32, self.levels[3]) + @as(u32, self.levels[4]);
                const lctx: usize = if (mag > 512) 4 else (mag + 64) >> 7;
                dc_tok = @intCast(self.ec.readSymbol(&self.cdf.base_tok_1d[tx_ctx][lctx], 3));
            }
            if (dc_tok == 3) {
                const hctx: usize = if (dc_hi_mag > 12) 6 else (dc_hi_mag + 1) >> 1;
                dc_tok = self.ec.readHiTok(&hi_cdf[hctx]);
            }
            self.coeffs[0] = @intCast(dc_tok);
        }
        if (eob == 0) {
            self.coeffs[0] = @intCast(dc_tok);
        }

        const cf_ctx = self.decodeCoeffSigns(plane, x4, y4, w4, h4, tx_size, tx_class, chroma, cw, ch, slw, slh, dc_tok, eob);
        return .{ .eob = @intCast(eob), .tx_type = tx_type, .cf_ctx = cf_ctx };
    }

    inline fn scanCoord(
        tx_class: u8,
        scan2d: []const u16,
        idx: usize,
        cw_mask: usize,
        ch_mask: usize,
        log2_cw: u4,
        log2_ch: u4,
    ) struct { col: usize, row: usize, lx: usize, ly: usize } {
        if (tx_class == 0) {
            const rc = scan2d[idx];
            const col = rc >> log2_ch;
            const row = rc & ch_mask;
            return .{ .col = col, .row = row, .lx = col, .ly = row };
        } else if (tx_class == 1) {
            const row = idx & ch_mask;
            const col = idx >> log2_ch;
            return .{ .col = col, .row = row, .lx = row, .ly = col };
        } else {
            const col = idx & cw_mask;
            const row = idx >> log2_cw;
            return .{ .col = col, .row = row, .lx = col, .ly = row };
        }
    }

    /// Step 5 of `decodeCoeffs`: DC & AC signs, Golomb tails, and `cf_ctx` packing
    /// (matching dav1d recon_tmpl.c:609-735). AC signs MUST be walked forward (`1..eob`).
    fn decodeCoeffSigns(
        self: *Av1Tile,
        plane: u2,
        x4: usize,
        y4: usize,
        w4: usize,
        h4: usize,
        tx_size: u5,
        tx_class: u8,
        chroma: usize,
        cw: usize,
        ch: usize,
        slw: u5,
        slh: u5,
        dc_tok: u32,
        eob: usize,
    ) u8 {
        var cul_level: u32 = 0;
        var dc_sign_level: u8 = 0x40; // neutral

        if (dc_tok != 0) {
            const dc_sign_ctx = self.getDcSignCtx(plane, x4, y4, w4, h4);
            const dc_sign = self.ec.readBoolAdapt(&self.cdf.dc_sign[chroma][dc_sign_ctx]);
            dc_sign_level = if (dc_sign == 1) 0 else 0x80;
            var mag: u32 = dc_tok;
            if (mag == 15) {
                mag = (self.ec.readGolomb() + 15) & 0xfffff;
            }
            cul_level = mag;
            self.coeffs[0] = if (dc_sign == 1) -@as(i32, @intCast(mag)) else @as(i32, @intCast(mag));
        }

        if (eob > 0) {
            const log2_cw: u4 = @intCast(slw + 2);
            const log2_ch: u4 = @intCast(slh + 2);
            const cw_mask: usize = cw - 1;
            const ch_mask: usize = ch - 1;
            const scan2d = scan_mod.SCANS_2D[tx_size];

            for (1..eob + 1) |i| {
                const c = scanCoord(tx_class, scan2d, i, cw_mask, ch_mask, log2_cw, log2_ch);
                const cidx = c.row * cw + c.col;
                const base = self.coeffs[cidx];
                if (base == 0) continue;

                const sign = self.ec.readBool();
                var mag: u32 = @intCast(base);
                if (mag == 15) {
                    mag = (self.ec.readGolomb() + 15) & 0xfffff;
                }
                cul_level +%= mag;
                self.coeffs[cidx] = if (sign == 1) -@as(i32, @intCast(mag)) else @as(i32, @intCast(mag));
            }
        }

        return @as(u8, @intCast(@min(cul_level, 63))) | dc_sign_level;
    }
};

/// Decodes a single AV1 KEY_FRAME / INTRA_ONLY_FRAME packet into an 8-bit or 10-bit 4:2:0 YuvFrame.
pub fn decodeIframe(
    allocator: std.mem.Allocator,
    av1c: []const u8,
    packet: []const u8,
) !yuv.YuvFrame {
    var sh_opt: ?SeqHeader = null;
    const cfg_data = obu.av1cConfigObus(av1c);
    if (cfg_data.len > 0) {
        const cfg_obus = try obu.parseObus(allocator, cfg_data);
        defer allocator.free(cfg_obus);
        for (cfg_obus) |o| {
            if (o.obu_type == .sequence_header) sh_opt = try obu.parseSeqHeader(o.payload);
        }
    }

    const pkt_obus = try obu.parseObus(allocator, packet);
    defer allocator.free(pkt_obus);

    var fh_opt: ?FrameHeader = null;
    var tg_payloads = std.ArrayList([]const u8).empty;
    defer tg_payloads.deinit(allocator);

    for (pkt_obus) |o| {
        switch (o.obu_type) {
            .sequence_header => sh_opt = try obu.parseSeqHeader(o.payload),
            .frame => {
                if (sh_opt) |*sh| {
                    const fh = try obu.parseFrameHeader(sh, o.payload);
                    fh_opt = fh;
                    if (fh.header_bytes < o.payload.len) {
                        try tg_payloads.append(allocator, o.payload[fh.header_bytes..]);
                    }
                    break;
                }
            },
            .frame_header => {
                if (sh_opt) |*sh| {
                    if (fh_opt == null) {
                        fh_opt = try obu.parseFrameHeader(sh, o.payload);
                    }
                }
            },
            .tile_group => {
                if (fh_opt != null) {
                    try tg_payloads.append(allocator, o.payload);
                }
            },
            else => {},
        }
    }

    const sh = sh_opt orelse return error.MissingSeqHeader;
    const fh = fh_opt orelse return error.MissingFrameHeader;
    if (tg_payloads.items.len == 0) return error.MissingTileData;

    if (sh.mono_chrome or sh.subsampling_x != 1 or sh.subsampling_y != 1 or (sh.bit_depth != 8 and sh.bit_depth != 10)) {
        return error.UnsupportedAv1Format;
    }

    const sb_size4 = sh.sbSize4();
    const pad_mi_cols = ((fh.mi_cols + sb_size4 - 1) / sb_size4) * sb_size4;
    const pad_mi_rows = ((fh.mi_rows + sb_size4 - 1) / sb_size4) * sb_size4;
    const y_stride = pad_mi_cols * 4;
    const y_height = pad_mi_rows * 4;
    const c_stride = y_stride >> 1;
    const c_height = y_height >> 1;
    const mid: u16 = @as(u16, 1) << @intCast(sh.bit_depth - 1);

    const y_plane = try allocator.alloc(u16, y_stride * y_height);
    defer allocator.free(y_plane);
    @memset(y_plane, mid);
    const u_plane = try allocator.alloc(u16, c_stride * c_height);
    defer allocator.free(u_plane);
    @memset(u_plane, mid);
    const v_plane = try allocator.alloc(u16, c_stride * c_height);
    defer allocator.free(v_plane);
    @memset(v_plane, mid);

    const mi_total = fh.mi_cols * fh.mi_rows;
    const c_mi_cols = fh.mi_cols >> 1;
    const c_mi_rows = fh.mi_rows >> 1;
    const c_mi_total = c_mi_cols * c_mi_rows;

    const y_mode = try allocator.alloc(u8, mi_total);
    defer allocator.free(y_mode);
    @memset(y_mode, 0);
    const uv_mode_map = try allocator.alloc(u8, c_mi_total);
    defer allocator.free(uv_mode_map);
    @memset(uv_mode_map, 0);
    const decoded_y = try allocator.alloc(bool, mi_total);
    defer allocator.free(decoded_y);
    @memset(decoded_y, false);
    const decoded_uv = try allocator.alloc(bool, c_mi_total);
    defer allocator.free(decoded_uv);
    @memset(decoded_uv, false);
    const skip = try allocator.alloc(bool, mi_total);
    defer allocator.free(skip);
    @memset(skip, false);
    const seg_id = try allocator.alloc(u3, mi_total);
    defer allocator.free(seg_id);
    @memset(seg_id, 0);
    const tx_intra_w = try allocator.alloc(i8, mi_total);
    defer allocator.free(tx_intra_w);
    @memset(tx_intra_w, -1);
    const tx_intra_h = try allocator.alloc(i8, mi_total);
    defer allocator.free(tx_intra_h);
    @memset(tx_intra_h, -1);
    const part_l = try allocator.alloc(u8, fh.mi_rows);
    defer allocator.free(part_l);
    @memset(part_l, 0);
    const part_a = try allocator.alloc(u8, fh.mi_cols);
    defer allocator.free(part_a);
    @memset(part_a, 0);

    const lcoef = try allocator.alloc(u8, mi_total);
    defer allocator.free(lcoef);
    @memset(lcoef, 0x40);
    const ccoef_u = try allocator.alloc(u8, c_mi_total);
    defer allocator.free(ccoef_u);
    @memset(ccoef_u, 0x40);
    const ccoef_v = try allocator.alloc(u8, c_mi_total);
    defer allocator.free(ccoef_v);
    @memset(ccoef_v, 0x40);

    for (tg_payloads.items) |tg| {
        const tiles = try obu.parseTileGroup(allocator, &fh, tg);
        defer allocator.free(tiles);

        for (tiles) |t| {
            var tile = Av1Tile{
                .sh = &sh,
                .fh = &fh,
                .ec = Ec.init(t.data, fh.disable_cdf_update),
                .cdf = undefined,
                .y_plane = y_plane,
                .u_plane = u_plane,
                .v_plane = v_plane,
                .y_stride = y_stride,
                .c_stride = c_stride,
                .mi_x0 = fh.mi_col_starts[t.col],
                .mi_y0 = fh.mi_row_starts[t.row],
                .mi_x1 = fh.mi_col_starts[t.col + 1],
                .mi_y1 = fh.mi_row_starts[t.row + 1],
                .current_q_index = fh.base_q_idx,
                .mi_cols = fh.mi_cols,
                .mi_rows = fh.mi_rows,
                .y_mode = y_mode,
                .uv_mode_map = uv_mode_map,
                .decoded_y = decoded_y,
                .decoded_uv = decoded_uv,
                .skip = skip,
                .seg_id = seg_id,
                .tx_intra_w = tx_intra_w,
                .tx_intra_h = tx_intra_h,
                .part_l = part_l,
                .part_a = part_a,
                .lcoef = lcoef,
                .ccoef_u = ccoef_u,
                .ccoef_v = ccoef_v,
            };
            tile.resetTileContexts();
            try tile.decodeTile();
        }
    }

    var frame = try yuv.YuvFrame.init(allocator, fh.frame_width, fh.frame_height, sh.bit_depth);
    errdefer frame.deinit(allocator);

    for (0..fh.frame_height) |row| {
        @memcpy(frame.y[row * fh.frame_width ..][0..fh.frame_width], y_plane[row * y_stride ..][0..fh.frame_width]);
    }
    const dst_cw = (fh.frame_width + 1) / 2;
    const dst_ch = (fh.frame_height + 1) / 2;
    for (0..dst_ch) |row| {
        @memcpy(frame.u[row * dst_cw ..][0..dst_cw], u_plane[row * c_stride ..][0..dst_cw]);
        @memcpy(frame.v[row * dst_cw ..][0..dst_cw], v_plane[row * c_stride ..][0..dst_cw]);
    }

    return frame;
}
