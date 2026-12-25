const std = @import("std");
const yuv = @import("../yuv.zig");
const nal = @import("nal.zig");
const sps_pps = @import("sps_pps.zig");
const intra = @import("intra.zig");
const cavlc = @import("cavlc.zig");
const cabac_mod = @import("cabac.zig");

/// ITU-T H.264 Table 9-4: coded_block_pattern mapping for Intra_4x4 / Intra_8x8 (CAVLC me(v)).
const CBP_INTRA_TABLE = [48]u8{
    47, 31, 15, 0,  23, 27, 29, 30, 7,  11, 13, 14, 39, 43, 45, 46,
    16, 3,  5,  10, 12, 19, 21, 26, 28, 35, 37, 42, 44, 1,  2,  4,
    8,  17, 18, 20, 24, 6,  9,  22, 25, 32, 33, 34, 36, 40, 38, 41,
};

const MbState = struct {
    slice_id: u16 = 0xFFFF,
    mb_type: u8 = 0, // 0 = I_NxN, 1..24 = I_16x16_*, 25 = I_PCM
    transform_8x8: bool = false,
    intra_chroma_pred_mode: u8 = 0,
    cbp_luma: u4 = 0,
    cbp_chroma: u2 = 0,
    intra4x4_mode: [16]u8 = @splat(2), // indexed by raster y*4+x
    nz_luma: [16]u8 = @splat(0), // non-zero coeff count (CAVLC) or cbf (CABAC), indexed by raster y*4+x
    nz_cb: [4]u8 = @splat(0), // indexed by raster y*2+x
    nz_cr: [4]u8 = @splat(0), // indexed by raster y*2+x
    cbf_luma_dc: bool = false,
    cbf_cb_dc: bool = false,
    cbf_cr_dc: bool = false,
};

/// Decodes a single H.264 IDR/I-frame packet (AVCC length-prefixed) into a 4:2:0 YuvFrame.
pub fn decodeIframe(
    allocator: std.mem.Allocator,
    avcc: []const u8,
    packet: []const u8,
) !yuv.YuvFrame {
    var ps = sps_pps.ParamSets{};
    try ps.parseAvcc(allocator, avcc);

    const nals = try nal.splitAvccNals(allocator, packet, ps.nal_length_size);
    defer allocator.free(nals);

    // First pass: pick up any in-band SPS/PPS updates
    for (nals) |n| {
        if (n.nal_unit_type == 7) {
            const sps = sps_pps.parseSpsEbsp(allocator, n.ebsp) catch continue;
            if (sps.sps_id < 32) ps.sps_list[sps.sps_id] = sps;
        } else if (n.nal_unit_type == 8) {
            const pps = sps_pps.parsePpsEbsp(allocator, n.ebsp, &ps.sps_list) catch continue;
            ps.pps_list[pps.pps_id] = pps;
        }
    }

    var active_sps: ?*const sps_pps.Sps = null;
    var y_plane: []u8 = &.{};
    var u_plane: []u8 = &.{};
    var v_plane: []u8 = &.{};
    var mbs: []MbState = &.{};
    defer {
        if (y_plane.len > 0) allocator.free(y_plane);
        if (u_plane.len > 0) allocator.free(u_plane);
        if (v_plane.len > 0) allocator.free(v_plane);
        if (mbs.len > 0) allocator.free(mbs);
    }

    var slice_counter: u16 = 0;
    var decoded_any_slice = false;

    for (nals) |n| {
        if (n.nal_unit_type != 5 and n.nal_unit_type != 1) continue;

        const rbsp = try nal.rbspFromEbsp(allocator, n.ebsp);
        defer allocator.free(rbsp);
        var br = nal.BitReader.init(rbsp);

        const first_mb_in_slice: usize = @intCast(try br.readUe());
        const slice_type = try br.readUe();
        if (slice_type % 5 != 2) return error.NotAnISlice;

        const pps_id = try br.readUe();
        if (pps_id >= 256 or !ps.pps_list[pps_id].valid) return error.InvalidPps;
        const pps = &ps.pps_list[pps_id];
        if (pps.sps_id >= 32 or !ps.sps_list[pps.sps_id].valid) return error.InvalidSps;
        const sps = &ps.sps_list[pps.sps_id];

        if (sps.chroma_format_idc != 1 or sps.bit_depth_luma != 8 or sps.bit_depth_chroma != 8) {
            return error.UnsupportedH264Format;
        }

        // Allocate frame buffers on the first slice
        if (active_sps == null) {
            active_sps = sps;
            const cw = sps.codedWidth();
            const ch = sps.codedHeight();
            if (cw == 0 or ch == 0 or cw > 8192 or ch > 8192) return error.InvalidFrameDimensions;
            y_plane = try allocator.alloc(u8, cw * ch);
            @memset(y_plane, 16);
            u_plane = try allocator.alloc(u8, (cw / 2) * (ch / 2));
            @memset(u_plane, 128);
            v_plane = try allocator.alloc(u8, (cw / 2) * (ch / 2));
            @memset(v_plane, 128);
            mbs = try allocator.alloc(MbState, sps.mbWidth() * sps.mbHeight());
            @memset(mbs, MbState{});
        }

        // Finish parsing slice header
        const slice_qp = try parseSliceHeaderRemainder(sps, pps, n, &br);

        try decodeSliceData(
            sps,
            pps,
            rbsp,
            &br,
            first_mb_in_slice,
            slice_qp,
            slice_counter,
            mbs,
            y_plane,
            u_plane,
            v_plane,
        );
        slice_counter +%= 1;
        decoded_any_slice = true;
    }

    if (!decoded_any_slice or active_sps == null) return error.NoISliceFound;

    const sps = active_sps.?;
    const cw = sps.codedWidth();
    const ch = sps.codedHeight();
    const out_w = cw -| (sps.crop_left + sps.crop_right);
    const out_h = ch -| (sps.crop_top + sps.crop_bottom);
    if (out_w == 0 or out_h == 0) return error.InvalidFrameDimensions;

    var frame = try yuv.YuvFrame.init(allocator, out_w, out_h, 8);
    errdefer frame.deinit(allocator);

    // Copy cropped Y plane
    for (0..out_h) |row| {
        const src_off = (sps.crop_top + row) * cw + sps.crop_left;
        const dst_off = row * out_w;
        for (0..out_w) |col| frame.y[dst_off + col] = y_plane[src_off + col];
    }
    // Copy cropped U and V planes
    const c_crop_x = sps.crop_left / 2;
    const c_crop_y = sps.crop_top / 2;
    const src_cw = cw / 2;
    const dst_cw = (out_w + 1) / 2;
    const dst_ch = (out_h + 1) / 2;
    for (0..dst_ch) |row| {
        const src_off = (c_crop_y + row) * src_cw + c_crop_x;
        const dst_off = row * dst_cw;
        for (0..dst_cw) |col| {
            frame.u[dst_off + col] = u_plane[src_off + col];
            frame.v[dst_off + col] = v_plane[src_off + col];
        }
    }

    return frame;
}

fn parseSliceHeaderRemainder(
    sps: *const sps_pps.Sps,
    pps: *const sps_pps.Pps,
    n: nal.NalUnit,
    br: *nal.BitReader,
) !i32 {
    _ = try br.readBits(@intCast(sps.log2_max_frame_num)); // frame_num
    var field_pic_flag = false;
    if (!sps.frame_mbs_only_flag) {
        field_pic_flag = (try br.readBit()) != 0;
        if (field_pic_flag) _ = try br.readBit(); // bottom_field_flag
    }
    if (field_pic_flag) return error.UnsupportedInterlaced;

    if (n.nal_unit_type == 5) {
        _ = try br.readUe(); // idr_pic_id
    }
    if (sps.pic_order_cnt_type == 0) {
        _ = try br.readBits(@intCast(sps.log2_max_pic_order_cnt_lsb));
        if (pps.bottom_field_pic_order_in_frame_present_flag and !field_pic_flag) {
            _ = try br.readSe();
        }
    } else if (sps.pic_order_cnt_type == 1 and !sps.delta_pic_order_always_zero_flag) {
        _ = try br.readSe();
        if (pps.bottom_field_pic_order_in_frame_present_flag and !field_pic_flag) {
            _ = try br.readSe();
        }
    }
    if (pps.redundant_pic_cnt_present_flag) {
        _ = try br.readUe();
    }

    // dec_ref_pic_marking()
    if (n.nal_ref_idc != 0) {
        if (n.nal_unit_type == 5) {
            _ = try br.readBit(); // no_output_of_prior_pics_flag
            _ = try br.readBit(); // long_term_reference_flag
        } else {
            const adaptive = (try br.readBit()) != 0;
            if (adaptive) {
                while (true) {
                    const op = try br.readUe();
                    if (op == 0) break;
                    if (op == 1 or op == 3) _ = try br.readUe();
                    if (op == 2) _ = try br.readUe();
                    if (op == 3 or op == 6) _ = try br.readUe();
                    if (op == 4) _ = try br.readUe();
                }
            }
        }
    }

    const slice_qp_delta = try br.readSe();
    const slice_qp: i32 = 26 + pps.pic_init_qp_minus26 + slice_qp_delta;

    if (pps.deblocking_filter_control_present_flag) {
        const disable_deblock = try br.readUe();
        if (disable_deblock != 1) {
            _ = try br.readSe(); // slice_alpha_c0_offset_div2
            _ = try br.readSe(); // slice_beta_offset_div2
        }
    }

    return slice_qp;
}

const SliceDecoder = struct {
    sps: *const sps_pps.Sps,
    pps: *const sps_pps.Pps,
    rbsp: []const u8,
    br: *nal.BitReader,
    cabac: cabac_mod.CabacDecoder,
    mbs: []MbState,
    y_plane: []u8,
    u_plane: []u8,
    v_plane: []u8,
    mb_w: usize,
    mb_h: usize,
    y_stride: usize,
    c_stride: usize,
    slice_id: u16,
    cur_qp: i32,
    prev_qp_delta_nonzero: bool = false,

    /// Copies raw I_PCM macroblock samples and returns `true` if end-of-slice was reached.
    fn decodePcmMb(self: *SliceDecoder, mb_x: usize, mb_y: usize, mb: *MbState) !bool {
        var pcm_pos: usize = undefined;
        if (self.pps.entropy_coding_mode_flag) {
            pcm_pos = self.cabac.pcmBytePos();
        } else {
            self.br.byteAlign();
            pcm_pos = self.br.byteOffset();
        }
        if (pcm_pos + 256 + 64 + 64 > self.rbsp.len) return error.EndOfBitstream;
        for (0..16) |r| {
            @memcpy(self.y_plane[(mb_y * 16 + r) * self.y_stride + mb_x * 16 ..][0..16], self.rbsp[pcm_pos + r * 16 ..][0..16]);
        }
        pcm_pos += 256;
        for (0..8) |r| {
            @memcpy(self.u_plane[(mb_y * 8 + r) * self.c_stride + mb_x * 8 ..][0..8], self.rbsp[pcm_pos + r * 8 ..][0..8]);
        }
        pcm_pos += 64;
        for (0..8) |r| {
            @memcpy(self.v_plane[(mb_y * 8 + r) * self.c_stride + mb_x * 8 ..][0..8], self.rbsp[pcm_pos + r * 8 ..][0..8]);
        }
        pcm_pos += 64;

        @memset(&mb.nz_luma, 16);
        @memset(&mb.nz_cb, 16);
        @memset(&mb.nz_cr, 16);
        mb.cbf_luma_dc = true;
        mb.cbf_cb_dc = true;
        mb.cbf_cr_dc = true;
        mb.cbp_luma = 15;
        mb.cbp_chroma = 2;
        self.prev_qp_delta_nonzero = false;

        if (self.pps.entropy_coding_mode_flag) {
            self.cabac.restartAtByte(pcm_pos);
            return self.cabac.decodeTerminate() == 1;
        } else {
            self.br.bit_pos = pcm_pos * 8;
            return !self.br.moreRbspData();
        }
    }

    fn decodeINxNHeader(self: *SliceDecoder, mb: *MbState, left_mb: ?*const MbState, top_mb: ?*const MbState) !void {
        if (self.pps.transform_8x8_mode_flag) {
            if (self.pps.entropy_coding_mode_flag) {
                const l8 = if (left_mb) |l| l.transform_8x8 else false;
                const t8 = if (top_mb) |t| t.transform_8x8 else false;
                mb.transform_8x8 = self.cabac.decodeTransform8x8Flag(l8, t8);
            } else {
                mb.transform_8x8 = (try self.br.readBit()) != 0;
            }
        }

        if (mb.transform_8x8) {
            // 4 Intra_8x8 modes
            for (0..4) |b8| {
                const qx = b8 & 1;
                const qy = b8 >> 1;
                const bx = qx * 2;
                const by = qy * 2;
                const pred_mode = predictIntraMode(mb, left_mb, top_mb, bx, by);
                const mode = if (self.pps.entropy_coding_mode_flag)
                    self.cabac.decodeIntraPredMode(pred_mode)
                else
                    try readCavlcIntraMode(self.br, pred_mode);
                // Fill all 4 4x4 slots in this 8x8 quadrant
                mb.intra4x4_mode[by * 4 + bx] = mode;
                mb.intra4x4_mode[by * 4 + bx + 1] = mode;
                mb.intra4x4_mode[(by + 1) * 4 + bx] = mode;
                mb.intra4x4_mode[(by + 1) * 4 + bx + 1] = mode;
            }
        } else {
            // 16 Intra_4x4 modes in H.264 sub-block scan order
            for (0..16) |blk| {
                const bx = (blk & 1) | ((blk & 4) >> 1);
                const by = ((blk & 2) >> 1) | ((blk & 8) >> 2);
                const pred_mode = predictIntraMode(mb, left_mb, top_mb, bx, by);
                const mode = if (self.pps.entropy_coding_mode_flag)
                    self.cabac.decodeIntraPredMode(pred_mode)
                else
                    try readCavlcIntraMode(self.br, pred_mode);
                mb.intra4x4_mode[by * 4 + bx] = mode;
            }
        }

        // intra_chroma_pred_mode
        if (self.pps.entropy_coding_mode_flag) {
            const l_nz = if (left_mb) |l| (l.mb_type != 25 and l.intra_chroma_pred_mode != 0) else false;
            const t_nz = if (top_mb) |t| (t.mb_type != 25 and t.intra_chroma_pred_mode != 0) else false;
            mb.intra_chroma_pred_mode = self.cabac.decodeIntraChromaPredMode(l_nz, t_nz);
        } else {
            const cm = try self.br.readUe();
            if (cm > 3) return error.InvalidChromaPredMode;
            mb.intra_chroma_pred_mode = @intCast(cm);
        }

        // coded_block_pattern
        if (self.pps.entropy_coding_mode_flag) {
            var cbp_luma: u4 = 0;
            for (0..4) |b8| {
                const qx = b8 & 1;
                const qy = b8 >> 1;
                const cond_a: usize = if (qx > 0)
                    @intFromBool(((cbp_luma >> @intCast(b8 - 1)) & 1) == 0)
                else if (left_mb) |l|
                    (if (l.mb_type == 25) 0 else @intFromBool(((l.cbp_luma >> @intCast(qy * 2 + 1)) & 1) == 0))
                else
                    0;
                const cond_b: usize = if (qy > 0)
                    @intFromBool(((cbp_luma >> @intCast(b8 - 2)) & 1) == 0)
                else if (top_mb) |t|
                    (if (t.mb_type == 25) 0 else @intFromBool(((t.cbp_luma >> @intCast(2 + qx)) & 1) == 0))
                else
                    0;
                const bit = self.cabac.decodeDecision(73 + cond_a + 2 * cond_b);
                if (bit == 1) cbp_luma |= (@as(u4, 1) << @intCast(b8));
            }
            mb.cbp_luma = cbp_luma;

            const ca0: usize = if (left_mb) |l| @intFromBool(l.mb_type == 25 or l.cbp_chroma != 0) else 0;
            const cb0: usize = if (top_mb) |t| @intFromBool(t.mb_type == 25 or t.cbp_chroma != 0) else 0;
            if (self.cabac.decodeDecision(77 + ca0 + 2 * cb0) == 0) {
                mb.cbp_chroma = 0;
            } else {
                const ca1: usize = if (left_mb) |l| @intFromBool(l.mb_type == 25 or l.cbp_chroma == 2) else 0;
                const cb1: usize = if (top_mb) |t| @intFromBool(t.mb_type == 25 or t.cbp_chroma == 2) else 0;
                mb.cbp_chroma = if (self.cabac.decodeDecision(81 + ca1 + 2 * cb1) == 1) 2 else 1;
            }
        } else {
            const cbp_idx = try self.br.readUe();
            if (cbp_idx >= 48) return error.InvalidCbp;
            const cbp = CBP_INTRA_TABLE[cbp_idx];
            mb.cbp_luma = @intCast(cbp & 0x0F);
            mb.cbp_chroma = @intCast(cbp >> 4);
        }
    }

    fn decodeLuma16x16(
        self: *SliceDecoder,
        mb: *MbState,
        left_mb: ?*const MbState,
        top_mb: ?*const MbState,
        top_left_avail: bool,
        mb_px: usize,
        mb_py: usize,
        pred_mode: u8,
    ) !void {
        intra.predictIntra16x16(
            self.y_plane,
            self.y_stride,
            mb_px,
            mb_py,
            pred_mode,
            left_mb != null,
            top_mb != null,
            top_left_avail,
        );

        // Luma DC 4x4
        var dc_scan: [16]i32 = @splat(0);
        if (self.pps.entropy_coding_mode_flag) {
            const cbf_a = if (left_mb) |l| (if (l.mb_type == 0) false else l.cbf_luma_dc) else true;
            const cbf_b = if (top_mb) |t| (if (t.mb_type == 0) false else t.cbf_luma_dc) else true;
            mb.cbf_luma_dc = self.cabac.decodeResidualBlock(0, &dc_scan, 16, cbf_a, cbf_b);
        } else {
            const nc = computeNcLuma(mb, left_mb, top_mb, 0, 0);
            const tc = try cavlc.decodeResidualBlock(self.br, &dc_scan, 16, nc);
            mb.cbf_luma_dc = tc > 0;
        }

        var dc_grid: [16]i32 = @splat(0);
        for (0..16) |k| dc_grid[sps_pps.ZIGZAG_4X4[k]] = dc_scan[k];
        intra.invHadamard4x4Dequant(&dc_grid, self.cur_qp, self.pps.scaling_list_4x4[0][0]);

        // 16 Luma AC 4x4 blocks
        for (0..16) |blk| {
            const bx = (blk & 1) | ((blk & 4) >> 1);
            const by = ((blk & 2) >> 1) | ((blk & 8) >> 2);
            var ac_coeffs: [16]i32 = @splat(0);

            if (mb.cbp_luma != 0) {
                var ac_scan: [15]i32 = @splat(0);
                if (self.pps.entropy_coding_mode_flag) {
                    const cbf_a = getCabacCbfLuma(mb, left_mb, bx, by, true);
                    const cbf_b = getCabacCbfLuma(mb, top_mb, bx, by, false);
                    const nz = self.cabac.decodeResidualBlock(1, &ac_scan, 15, cbf_a, cbf_b);
                    mb.nz_luma[by * 4 + bx] = @intFromBool(nz);
                } else {
                    const nc = computeNcLuma(mb, left_mb, top_mb, bx, by);
                    mb.nz_luma[by * 4 + bx] = try cavlc.decodeResidualBlock(self.br, &ac_scan, 15, nc);
                }
                for (0..15) |k| {
                    ac_coeffs[sps_pps.ZIGZAG_4X4[k + 1]] = ac_scan[k];
                }
            }

            intra.dequantAndInvDct4x4Add(
                &ac_coeffs,
                dc_grid[by * 4 + bx],
                self.cur_qp,
                &self.pps.scaling_list_4x4[0],
                self.y_plane,
                self.y_stride,
                mb_px + bx * 4,
                mb_py + by * 4,
            );
        }
    }

    fn decodeLuma8x8(
        self: *SliceDecoder,
        mb: *MbState,
        left_mb: ?*const MbState,
        top_mb: ?*const MbState,
        top_right_avail: bool,
        top_left_avail: bool,
        mb_px: usize,
        mb_py: usize,
    ) !void {
        for (0..4) |b8| {
            const qx = b8 & 1;
            const qy = b8 >> 1;
            const bx = qx * 2;
            const by = qy * 2;
            const avail_l = (qx > 0) or (left_mb != null);
            const avail_t = (qy > 0) or (top_mb != null);
            const avail_tr = switch (b8) {
                0 => top_mb != null,
                1 => top_right_avail,
                2 => true,
                3 => false,
                else => false,
            };
            const avail_tl = if (qx > 0 and qy > 0)
                true
            else if (qx > 0)
                (top_mb != null)
            else if (qy > 0)
                (left_mb != null)
            else
                top_left_avail;

            intra.predictIntra8x8(
                self.y_plane,
                self.y_stride,
                mb_px + qx * 8,
                mb_py + qy * 8,
                mb.intra4x4_mode[by * 4 + bx],
                avail_l,
                avail_t,
                avail_tr,
                avail_tl,
            );

            if (((mb.cbp_luma >> @intCast(b8)) & 1) != 0) {
                var scan8: [64]i32 = @splat(0);
                if (self.pps.entropy_coding_mode_flag) {
                    const nz = self.cabac.decodeResidualBlock(5, &scan8, 64, false, false);
                    const v: u8 = @intFromBool(nz);
                    mb.nz_luma[by * 4 + bx] = v;
                    mb.nz_luma[by * 4 + bx + 1] = v;
                    mb.nz_luma[(by + 1) * 4 + bx] = v;
                    mb.nz_luma[(by + 1) * 4 + bx + 1] = v;
                } else {
                    // CAVLC 8x8: 4 interleaved 4x4 sub-blocks
                    for (0..4) |sub| {
                        const sbx = bx + (sub & 1);
                        const sby = by + (sub >> 1);
                        const nc = computeNcLuma(mb, left_mb, top_mb, sbx, sby);
                        var sub_scan: [16]i32 = @splat(0);
                        mb.nz_luma[sby * 4 + sbx] = try cavlc.decodeResidualBlock(self.br, &sub_scan, 16, nc);
                        for (0..16) |k| scan8[k * 4 + sub] = sub_scan[k];
                    }
                }

                var coeffs8: [64]i32 = @splat(0);
                for (0..64) |k| coeffs8[sps_pps.ZIGZAG_8X8[k]] = scan8[k];
                intra.dequantAndInvDct8x8Add(
                    &coeffs8,
                    self.cur_qp,
                    &self.pps.scaling_list_8x8[0],
                    self.y_plane,
                    self.y_stride,
                    mb_px + qx * 8,
                    mb_py + qy * 8,
                );
            }
        }
    }

    fn decodeLuma4x4(
        self: *SliceDecoder,
        mb: *MbState,
        left_mb: ?*const MbState,
        top_mb: ?*const MbState,
        top_right_avail: bool,
        top_left_avail: bool,
        mb_px: usize,
        mb_py: usize,
    ) !void {
        for (0..16) |blk| {
            const bx = (blk & 1) | ((blk & 4) >> 1);
            const by = ((blk & 2) >> 1) | ((blk & 8) >> 2);
            const b8 = (by / 2) * 2 + (bx / 2);

            const avail_l = (bx > 0) or (left_mb != null);
            const avail_t = (by > 0) or (top_mb != null);
            const avail_tr = switch (blk) {
                3, 7, 11, 13, 15 => false,
                5 => top_right_avail,
                0, 1, 4 => top_mb != null,
                else => true,
            };
            const avail_tl = if (bx > 0 and by > 0)
                true
            else if (bx > 0)
                (top_mb != null)
            else if (by > 0)
                (left_mb != null)
            else
                top_left_avail;

            intra.predictIntra4x4(
                self.y_plane,
                self.y_stride,
                mb_px + bx * 4,
                mb_py + by * 4,
                mb.intra4x4_mode[by * 4 + bx],
                avail_l,
                avail_t,
                avail_tr,
                avail_tl,
            );

            if (((mb.cbp_luma >> @intCast(b8)) & 1) != 0) {
                var scan4: [16]i32 = @splat(0);
                var has_nz = false;
                if (self.pps.entropy_coding_mode_flag) {
                    const cbf_a = getCabacCbfLuma(mb, left_mb, bx, by, true);
                    const cbf_b = getCabacCbfLuma(mb, top_mb, bx, by, false);
                    has_nz = self.cabac.decodeResidualBlock(2, &scan4, 16, cbf_a, cbf_b);
                    mb.nz_luma[by * 4 + bx] = @intFromBool(has_nz);
                } else {
                    const nc = computeNcLuma(mb, left_mb, top_mb, bx, by);
                    const tc = try cavlc.decodeResidualBlock(self.br, &scan4, 16, nc);
                    mb.nz_luma[by * 4 + bx] = tc;
                    has_nz = tc > 0;
                }
                if (has_nz) {
                    var coeffs4: [16]i32 = @splat(0);
                    for (0..16) |k| coeffs4[sps_pps.ZIGZAG_4X4[k]] = scan4[k];
                    intra.dequantAndInvDct4x4Add(
                        &coeffs4,
                        null,
                        self.cur_qp,
                        &self.pps.scaling_list_4x4[0],
                        self.y_plane,
                        self.y_stride,
                        mb_px + bx * 4,
                        mb_py + by * 4,
                    );
                }
            }
        }
    }

    fn decodeChroma(
        self: *SliceDecoder,
        mb: *MbState,
        left_mb: ?*const MbState,
        top_mb: ?*const MbState,
        top_left_avail: bool,
        c_px: usize,
        c_py: usize,
    ) !void {
        intra.predictIntraChroma8x8(self.u_plane, self.c_stride, c_px, c_py, mb.intra_chroma_pred_mode, left_mb != null, top_mb != null, top_left_avail);
        intra.predictIntraChroma8x8(self.v_plane, self.c_stride, c_px, c_py, mb.intra_chroma_pred_mode, left_mb != null, top_mb != null, top_left_avail);

        const qpc_cb = intra.chromaQp(self.cur_qp, self.pps.chroma_qp_index_offset);
        const qpc_cr = intra.chromaQp(self.cur_qp, self.pps.second_chroma_qp_index_offset);

        var cb_dc: [4]i32 = @splat(0);
        var cr_dc: [4]i32 = @splat(0);
        if (mb.cbp_chroma >= 1) {
            if (self.pps.entropy_coding_mode_flag) {
                const cbf_a = if (left_mb) |l| l.cbf_cb_dc else true;
                const cbf_b = if (top_mb) |t| t.cbf_cb_dc else true;
                mb.cbf_cb_dc = self.cabac.decodeResidualBlock(3, &cb_dc, 4, cbf_a, cbf_b);
            } else {
                const tc = try cavlc.decodeResidualBlock(self.br, &cb_dc, 4, -1);
                mb.cbf_cb_dc = tc > 0;
            }
            intra.invHadamard2x2Dequant(&cb_dc, qpc_cb, self.pps.scaling_list_4x4[1][0]);

            if (self.pps.entropy_coding_mode_flag) {
                const cbf_a = if (left_mb) |l| l.cbf_cr_dc else true;
                const cbf_b = if (top_mb) |t| t.cbf_cr_dc else true;
                mb.cbf_cr_dc = self.cabac.decodeResidualBlock(3, &cr_dc, 4, cbf_a, cbf_b);
            } else {
                const tc = try cavlc.decodeResidualBlock(self.br, &cr_dc, 4, -1);
                mb.cbf_cr_dc = tc > 0;
            }
            intra.invHadamard2x2Dequant(&cr_dc, qpc_cr, self.pps.scaling_list_4x4[2][0]);
        }

        for (0..2) |plane_idx| {
            const c_plane = if (plane_idx == 0) self.u_plane else self.v_plane;
            const c_dc = if (plane_idx == 0) &cb_dc else &cr_dc;
            const qpc = if (plane_idx == 0) qpc_cb else qpc_cr;
            const scale_list = if (plane_idx == 0) &self.pps.scaling_list_4x4[1] else &self.pps.scaling_list_4x4[2];

            for (0..4) |blk| {
                const bx = blk & 1;
                const by = blk >> 1;
                var ac_coeffs: [16]i32 = @splat(0);
                var has_ac = false;

                if (mb.cbp_chroma == 2) {
                    var ac_scan: [15]i32 = @splat(0);
                    if (self.pps.entropy_coding_mode_flag) {
                        const cbf_a = getCabacCbfChroma(mb, left_mb, plane_idx, bx, by, true);
                        const cbf_b = getCabacCbfChroma(mb, top_mb, plane_idx, bx, by, false);
                        has_ac = self.cabac.decodeResidualBlock(4, &ac_scan, 15, cbf_a, cbf_b);
                        if (plane_idx == 0) mb.nz_cb[blk] = @intFromBool(has_ac) else mb.nz_cr[blk] = @intFromBool(has_ac);
                    } else {
                        const nc = computeNcChroma(mb, left_mb, top_mb, plane_idx, bx, by);
                        const tc = try cavlc.decodeResidualBlock(self.br, &ac_scan, 15, nc);
                        if (plane_idx == 0) mb.nz_cb[blk] = tc else mb.nz_cr[blk] = tc;
                        has_ac = tc > 0;
                    }
                    for (0..15) |k| ac_coeffs[sps_pps.ZIGZAG_4X4[k + 1]] = ac_scan[k];
                }

                if (mb.cbp_chroma >= 1 and (c_dc[blk] != 0 or has_ac)) {
                    intra.dequantAndInvDct4x4Add(
                        &ac_coeffs,
                        c_dc[blk],
                        qpc,
                        scale_list,
                        c_plane,
                        self.c_stride,
                        c_px + bx * 4,
                        c_py + by * 4,
                    );
                }
            }
        }
    }
};

fn decodeSliceData(
    sps: *const sps_pps.Sps,
    pps: *const sps_pps.Pps,
    rbsp: []const u8,
    br: *nal.BitReader,
    first_mb: usize,
    slice_qp: i32,
    slice_id: u16,
    mbs: []MbState,
    y_plane: []u8,
    u_plane: []u8,
    v_plane: []u8,
) !void {
    const mb_w = sps.mbWidth();
    const mb_h = sps.mbHeight();
    const total_mbs = mb_w * mb_h;

    var cabac: cabac_mod.CabacDecoder = undefined;
    if (pps.entropy_coding_mode_flag) {
        br.byteAlign();
        cabac = try cabac_mod.CabacDecoder.init(rbsp, br.byteOffset(), slice_qp);
    }

    var dec = SliceDecoder{
        .sps = sps,
        .pps = pps,
        .rbsp = rbsp,
        .br = br,
        .cabac = cabac,
        .mbs = mbs,
        .y_plane = y_plane,
        .u_plane = u_plane,
        .v_plane = v_plane,
        .mb_w = mb_w,
        .mb_h = mb_h,
        .y_stride = mb_w * 16,
        .c_stride = mb_w * 8,
        .slice_id = slice_id,
        .cur_qp = slice_qp,
    };

    var mb_idx: usize = first_mb;
    while (mb_idx < total_mbs) {
        const mb_x = mb_idx % mb_w;
        const mb_y = mb_idx / mb_w;

        const left_mb: ?*const MbState = if (mb_x > 0 and mbs[mb_idx - 1].slice_id == slice_id) &mbs[mb_idx - 1] else null;
        const top_mb: ?*const MbState = if (mb_y > 0 and mbs[mb_idx - mb_w].slice_id == slice_id) &mbs[mb_idx - mb_w] else null;
        const top_right_avail = (mb_y > 0 and mb_x + 1 < mb_w and mbs[mb_idx - mb_w + 1].slice_id == slice_id);
        const top_left_avail = (mb_x > 0 and mb_y > 0 and mbs[mb_idx - mb_w - 1].slice_id == slice_id);

        const mb = &mbs[mb_idx];
        mb.* = MbState{ .slice_id = slice_id };

        // 1. Decode mb_type
        if (pps.entropy_coding_mode_flag) {
            const left_not_inxn = if (left_mb) |l| l.mb_type != 0 else false;
            const top_not_inxn = if (top_mb) |t| t.mb_type != 0 else false;
            mb.mb_type = dec.cabac.decodeMbTypeI(left_not_inxn, top_not_inxn);
        } else {
            const mt = try br.readUe();
            if (mt > 25) return error.InvalidMbType;
            mb.mb_type = @intCast(mt);
        }

        // 2. Handle I_PCM (mb_type == 25)
        if (mb.mb_type == 25) {
            if (try dec.decodePcmMb(mb_x, mb_y, mb)) break;
            mb_idx += 1;
            continue;
        }

        // 3. I_NxN (mb_type == 0) vs I_16x16 (mb_type 1..24)
        var i16_pred_mode: u8 = 0;
        if (mb.mb_type == 0) {
            try dec.decodeINxNHeader(mb, left_mb, top_mb);
        } else {
            const t_idx = mb.mb_type - 1;
            i16_pred_mode = t_idx & 3;
            mb.cbp_chroma = @intCast((t_idx >> 2) % 3);
            mb.cbp_luma = if (t_idx >= 12) 15 else 0;

            if (pps.entropy_coding_mode_flag) {
                const l_nz = if (left_mb) |l| (l.mb_type != 25 and l.intra_chroma_pred_mode != 0) else false;
                const t_nz = if (top_mb) |t| (t.mb_type != 25 and t.intra_chroma_pred_mode != 0) else false;
                mb.intra_chroma_pred_mode = dec.cabac.decodeIntraChromaPredMode(l_nz, t_nz);
            } else {
                const cm = try br.readUe();
                if (cm > 3) return error.InvalidChromaPredMode;
                mb.intra_chroma_pred_mode = @intCast(cm);
            }
        }

        // 4. mb_qp_delta
        const has_residual = (mb.cbp_luma != 0) or (mb.cbp_chroma != 0) or (mb.mb_type >= 1 and mb.mb_type <= 24);
        if (has_residual) {
            const qp_delta = if (pps.entropy_coding_mode_flag)
                dec.cabac.decodeMbQpDelta(dec.prev_qp_delta_nonzero)
            else
                try br.readSe();
            dec.cur_qp = @mod(dec.cur_qp + qp_delta + 52, 52);
            dec.prev_qp_delta_nonzero = (qp_delta != 0);
        } else {
            dec.prev_qp_delta_nonzero = false;
        }

        // 5. Decode Luma residual + reconstruct Luma
        const mb_px = mb_x * 16;
        const mb_py = mb_y * 16;
        if (mb.mb_type >= 1 and mb.mb_type <= 24) {
            try dec.decodeLuma16x16(mb, left_mb, top_mb, top_left_avail, mb_px, mb_py, i16_pred_mode);
        } else if (mb.transform_8x8) {
            try dec.decodeLuma8x8(mb, left_mb, top_mb, top_right_avail, top_left_avail, mb_px, mb_py);
        } else {
            try dec.decodeLuma4x4(mb, left_mb, top_mb, top_right_avail, top_left_avail, mb_px, mb_py);
        }

        // 6. Decode Chroma residual + reconstruct Chroma
        try dec.decodeChroma(mb, left_mb, top_mb, top_left_avail, mb_x * 8, mb_y * 8);

        mb_idx += 1;

        // 7. End-of-slice check
        if (pps.entropy_coding_mode_flag) {
            if (dec.cabac.decodeTerminate() == 1) break;
        } else {
            if (!br.moreRbspData()) break;
        }
    }
}

fn predictIntraMode(mb: *const MbState, left_mb: ?*const MbState, top_mb: ?*const MbState, bx: usize, by: usize) u8 {
    const mode_a: ?u8 = if (bx > 0)
        mb.intra4x4_mode[by * 4 + (bx - 1)]
    else if (left_mb) |l|
        (if (l.mb_type == 0) l.intra4x4_mode[by * 4 + 3] else 2)
    else
        null;

    const mode_b: ?u8 = if (by > 0)
        mb.intra4x4_mode[(by - 1) * 4 + bx]
    else if (top_mb) |t|
        (if (t.mb_type == 0) t.intra4x4_mode[3 * 4 + bx] else 2)
    else
        null;

    if (mode_a == null or mode_b == null) return 2;
    return @min(mode_a.?, mode_b.?);
}

fn readCavlcIntraMode(br: *nal.BitReader, pred_mode: u8) !u8 {
    if (try br.readBit() == 1) return pred_mode;
    const rem: u8 = @intCast(try br.readBits(3));
    return if (rem < pred_mode) rem else rem + 1;
}

fn computeNcLuma(mb: *const MbState, left_mb: ?*const MbState, top_mb: ?*const MbState, bx: usize, by: usize) i32 {
    const na: ?u8 = if (bx > 0)
        mb.nz_luma[by * 4 + (bx - 1)]
    else if (left_mb) |l|
        l.nz_luma[by * 4 + 3]
    else
        null;

    const nb: ?u8 = if (by > 0)
        mb.nz_luma[(by - 1) * 4 + bx]
    else if (top_mb) |t|
        t.nz_luma[3 * 4 + bx]
    else
        null;

    if (na != null and nb != null) return @intCast((@as(u16, na.?) + @as(u16, nb.?) + 1) >> 1);
    if (na != null) return @intCast(na.?);
    if (nb != null) return @intCast(nb.?);
    return 0;
}

fn computeNcChroma(mb: *const MbState, left_mb: ?*const MbState, top_mb: ?*const MbState, plane: usize, bx: usize, by: usize) i32 {
    const na: ?u8 = if (bx > 0)
        (if (plane == 0) mb.nz_cb[by * 2 + (bx - 1)] else mb.nz_cr[by * 2 + (bx - 1)])
    else if (left_mb) |l|
        (if (plane == 0) l.nz_cb[by * 2 + 1] else l.nz_cr[by * 2 + 1])
    else
        null;

    const nb: ?u8 = if (by > 0)
        (if (plane == 0) mb.nz_cb[(by - 1) * 2 + bx] else mb.nz_cr[(by - 1) * 2 + bx])
    else if (top_mb) |t|
        (if (plane == 0) t.nz_cb[2 + bx] else t.nz_cr[2 + bx])
    else
        null;

    if (na != null and nb != null) return @intCast((@as(u16, na.?) + @as(u16, nb.?) + 1) >> 1);
    if (na != null) return @intCast(na.?);
    if (nb != null) return @intCast(nb.?);
    return 0;
}

fn getCabacCbfLuma(mb: *const MbState, neighbor_mb: ?*const MbState, bx: usize, by: usize, is_left: bool) bool {
    if (is_left) {
        if (bx > 0) return mb.nz_luma[by * 4 + (bx - 1)] != 0;
        if (neighbor_mb) |l| return l.nz_luma[by * 4 + 3] != 0;
        return true; // I-slice unavailable neighbor defaults to 1
    } else {
        if (by > 0) return mb.nz_luma[(by - 1) * 4 + bx] != 0;
        if (neighbor_mb) |t| return t.nz_luma[3 * 4 + bx] != 0;
        return true;
    }
}

fn getCabacCbfChroma(mb: *const MbState, neighbor_mb: ?*const MbState, plane: usize, bx: usize, by: usize, is_left: bool) bool {
    if (is_left) {
        if (bx > 0) return (if (plane == 0) mb.nz_cb[by * 2 + (bx - 1)] else mb.nz_cr[by * 2 + (bx - 1)]) != 0;
        if (neighbor_mb) |l| return (if (plane == 0) l.nz_cb[by * 2 + 1] else l.nz_cr[by * 2 + 1]) != 0;
        return true;
    } else {
        if (by > 0) return (if (plane == 0) mb.nz_cb[(by - 1) * 2 + bx] else mb.nz_cr[(by - 1) * 2 + bx]) != 0;
        if (neighbor_mb) |t| return (if (plane == 0) t.nz_cb[2 + bx] else t.nz_cr[2 + bx]) != 0;
        return true;
    }
}

test "H.264 I-frame decoder decodes test fixtures" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const sampler = @import("../keyframe_sampler.zig");

    // 1. MKV H.264 High Profile (CABAC + 8x8 transform) fixture
    var mkv = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_h264_high.mkv", 2);
    defer mkv.deinit(allocator);
    var frame_mkv = try decodeIframe(allocator, mkv.extradata, mkv.packets[0]);
    defer frame_mkv.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 320), frame_mkv.width);
    try std.testing.expectEqual(@as(usize, 180), frame_mkv.height);

    // 2. MP4 H.264 Constrained Baseline (CAVLC) fixture
    var mp4 = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/subs_movtext.mp4", 2);
    defer mp4.deinit(allocator);
    var frame_mp4 = try decodeIframe(allocator, mp4.extradata, mp4.packets[0]);
    defer frame_mp4.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 160), frame_mp4.width);
    try std.testing.expectEqual(@as(usize, 90), frame_mp4.height);
}
