const std = @import("std");

/// MSB-first bit reader implementing AV1 §4.10.x primitives (`f`, `uvlc`, `leb128`, `su`, `ns`).
pub const BitReader = struct {
    data: []const u8,
    bit_pos: usize = 0,

    pub fn init(data: []const u8) BitReader {
        return .{ .data = data };
    }

    pub fn bitsLeft(self: *const BitReader) usize {
        const total = self.data.len * 8;
        return if (self.bit_pos >= total) 0 else total - self.bit_pos;
    }

    pub fn byteOffset(self: *const BitReader) usize {
        return (self.bit_pos + 7) >> 3;
    }

    pub fn byteAlign(self: *BitReader) void {
        self.bit_pos = (self.bit_pos + 7) & ~@as(usize, 7);
    }

    pub fn f(self: *BitReader, n: u6) !u64 {
        if (n == 0) return 0;
        if (self.bit_pos + n > self.data.len * 8) return error.UnexpectedEof;
        var val: u64 = 0;
        var rem: u6 = n;
        while (rem > 0) {
            const byte_idx = self.bit_pos >> 3;
            const bit_in_byte: u4 = @intCast(self.bit_pos & 7);
            const avail: u6 = @intCast(8 - bit_in_byte);
            const take: u6 = @min(rem, avail);
            const shift: u3 = @intCast(avail - take);
            const mask: u8 = @intCast((@as(u16, 1) << @intCast(take)) - 1);
            val = (val << take) | ((self.data[byte_idx] >> shift) & mask);
            self.bit_pos += take;
            rem -= take;
        }
        return val;
    }

    pub fn bit(self: *BitReader) !u1 {
        return @intCast(try self.f(1));
    }

    pub fn boolBit(self: *BitReader) !bool {
        return (try self.f(1)) != 0;
    }

    pub fn skip(self: *BitReader, n: usize) !void {
        if (self.bit_pos + n > self.data.len * 8) return error.UnexpectedEof;
        self.bit_pos += n;
    }

    pub fn uvlc(self: *BitReader) !u32 {
        var leading_zeros: u6 = 0;
        while (true) {
            if (try self.bit() == 1) break;
            leading_zeros += 1;
            if (leading_zeros >= 32) return 0xffffffff;
        }
        if (leading_zeros == 0) return 0;
        const val = try self.f(leading_zeros);
        return @intCast(val + (@as(u64, 1) << leading_zeros) - 1);
    }

    pub fn su(self: *BitReader, n: u6) !i32 {
        const val: i64 = @intCast(try self.f(n));
        const sign_mask: i64 = @as(i64, 1) << @intCast(n - 1);
        return @intCast(if ((val & sign_mask) != 0) val - (@as(i64, 1) << n) else val);
    }

    pub fn ns(self: *BitReader, n: u32) !u32 {
        if (n <= 1) return 0;
        const w: u6 = @intCast(32 - @clz(n - 1));
        const m: u32 = (@as(u32, 1) << @intCast(w)) - n;
        const v: u32 = @intCast(try self.f(w - 1));
        if (v < m) return v;
        const extra: u32 = @intCast(try self.f(1));
        return (v << 1) - m + extra;
    }

    /// Reads an AV1 `delta_q()` signed value (§5.9.13).
    pub fn readDeltaQ(self: *BitReader) !i32 {
        if (!try self.boolBit()) return 0;
        return try self.su(7);
    }

    /// Reads an AV1 `le(n)` little-endian unsigned value (byte-aligned).
    pub fn le(self: *BitReader, n_bytes: usize) !u32 {
        var val: u32 = 0;
        for (0..n_bytes) |i| {
            const b: u32 = @intCast(try self.f(8));
            val |= b << @intCast(i * 8);
        }
        return val;
    }
};

pub fn floorLog2(x: usize) usize {
    if (x == 0) return 0;
    return 63 - @clz(@as(u64, x));
}

pub fn ceilLog2(x: usize) usize {
    if (x <= 1) return 0;
    return 64 - @clz(@as(u64, x - 1));
}

pub fn tileLog2(blk_size: usize, target: usize) usize {
    var k: usize = 0;
    while ((blk_size << @intCast(k)) < target) : (k += 1) {}
    return k;
}

pub const ObuType = enum(u4) {
    sequence_header = 1,
    temporal_delimiter = 2,
    frame_header = 3,
    tile_group = 4,
    metadata = 5,
    frame = 6,
    redundant_frame_header = 7,
    tile_list = 8,
    padding = 15,
    _,
};

pub const ObuUnit = struct {
    obu_type: ObuType,
    payload: []const u8,
};

pub fn readLeb128(data: []const u8, pos: *usize) !u64 {
    var value: u64 = 0;
    var i: usize = 0;
    while (i < 8) : (i += 1) {
        if (pos.* >= data.len) return error.UnexpectedEof;
        const b = data[pos.*];
        pos.* += 1;
        value |= @as(u64, b & 0x7f) << @intCast(i * 7);
        if ((b & 0x80) == 0) return value;
    }
    return error.InvalidLeb128;
}

/// Splits an AV1 OBU stream (from `av1C` `configOBUs` or an MKV/MP4 sample packet) into OBU units.
pub fn parseObus(allocator: std.mem.Allocator, data: []const u8) ![]ObuUnit {
    var list = std.ArrayList(ObuUnit).empty;
    errdefer list.deinit(allocator);

    var pos: usize = 0;
    while (pos < data.len) {
        const hdr = data[pos];
        pos += 1;
        if ((hdr & 0x80) != 0) break; // forbidden bit
        const obu_type: ObuType = @enumFromInt((hdr >> 3) & 0x0f);
        const has_ext = (hdr & 0x04) != 0;
        const has_size = (hdr & 0x02) != 0;
        if (has_ext) {
            if (pos >= data.len) break;
            pos += 1;
        }
        const obu_size: usize = if (has_size) blk: {
            const sz = try readLeb128(data, &pos);
            if (sz > data.len - pos) return error.TruncatedObu;
            break :blk @intCast(sz);
        } else data.len - pos;

        try list.append(allocator, .{
            .obu_type = obu_type,
            .payload = data[pos .. pos + obu_size],
        });
        pos += obu_size;
    }
    return list.toOwnedSlice(allocator);
}

/// Extracts `configOBUs` from an `av1C` record (if `av1C.len >= 4`).
pub fn av1cConfigObus(av1c: []const u8) []const u8 {
    if (av1c.len <= 4) return &.{};
    if ((av1c[0] & 0x80) == 0) return &.{}; // marker bit must be 1
    return av1c[4..];
}

pub const SeqHeader = struct {
    seq_profile: u3 = 0,
    still_picture: bool = false,
    reduced_still_picture_header: bool = false,
    frame_id_numbers_present_flag: bool = false,
    additional_frame_id_length: u6 = 0,
    delta_frame_id_length: u6 = 0,
    frame_width_bits: u6 = 16,
    frame_height_bits: u6 = 16,
    max_frame_width: usize = 0,
    max_frame_height: usize = 0,
    use_128x128_superblock: bool = false,
    enable_filter_intra: bool = false,
    enable_intra_edge_filter: bool = false,
    enable_interintra_compound: bool = false,
    enable_masked_compound: bool = false,
    enable_warped_motion: bool = false,
    enable_dual_filter: bool = false,
    enable_order_hint: bool = false,
    enable_jnt_comp: bool = false,
    enable_ref_frame_mvs: bool = false,
    seq_force_screen_content_tools: u2 = 2,
    seq_force_integer_mv: u2 = 2,
    order_hint_bits: u6 = 0,
    enable_superres: bool = false,
    enable_cdef: bool = false,
    enable_restoration: bool = false,
    bit_depth: u8 = 8,
    mono_chrome: bool = false,
    subsampling_x: u1 = 1,
    subsampling_y: u1 = 1,
    separate_uv_delta_q: bool = false,
    film_grain_params_present: bool = false,

    pub fn sbSize(self: *const SeqHeader) usize {
        return if (self.use_128x128_superblock) 128 else 64;
    }

    pub fn sbSize4(self: *const SeqHeader) usize {
        return if (self.use_128x128_superblock) 32 else 16;
    }
};

pub fn parseSeqHeader(payload: []const u8) !SeqHeader {
    var br = BitReader.init(payload);
    var sh = SeqHeader{};

    sh.seq_profile = @intCast(try br.f(3));
    if (sh.seq_profile > 2) return error.UnsupportedAv1Profile;
    sh.still_picture = try br.boolBit();
    sh.reduced_still_picture_header = try br.boolBit();

    if (sh.reduced_still_picture_header) {
        _ = try br.f(5); // seq_level_idx[0]
    } else {
        const timing_info_present = try br.boolBit();
        if (timing_info_present) {
            try br.skip(64); // num_units_in_display_tick + time_scale
            if (try br.boolBit()) _ = try br.uvlc(); // equal_picture_interval
            const dec_model_present = try br.boolBit();
            if (dec_model_present) {
                const buf_delay_len: usize = @intCast((try br.f(5)) + 1);
                try br.skip(32); // num_units_in_decoding_tick
                const buf_removal_len: usize = @intCast((try br.f(5)) + 1);
                const frame_pres_len: usize = @intCast((try br.f(5)) + 1);
                _ = buf_delay_len;
                _ = buf_removal_len;
                _ = frame_pres_len;
            }
        }
        const initial_display_delay_present = try br.boolBit();
        const op_cnt: usize = @intCast((try br.f(5)) + 1);
        for (0..op_cnt) |_| {
            _ = try br.f(12); // operating_point_idc
            const level_idx = try br.f(5);
            if (level_idx > 7) _ = try br.f(1); // seq_tier
            if (timing_info_present and false) {} // dec_model omitted if rare
            if (initial_display_delay_present) {
                if (try br.boolBit()) _ = try br.f(4);
            }
        }
    }

    sh.frame_width_bits = @intCast((try br.f(4)) + 1);
    sh.frame_height_bits = @intCast((try br.f(4)) + 1);
    sh.max_frame_width = @intCast((try br.f(sh.frame_width_bits)) + 1);
    sh.max_frame_height = @intCast((try br.f(sh.frame_height_bits)) + 1);

    if (!sh.reduced_still_picture_header) {
        sh.frame_id_numbers_present_flag = try br.boolBit();
        if (sh.frame_id_numbers_present_flag) {
            sh.delta_frame_id_length = @intCast((try br.f(4)) + 2);
            sh.additional_frame_id_length = @intCast((try br.f(3)) + 1);
        }
    }

    sh.use_128x128_superblock = try br.boolBit();
    sh.enable_filter_intra = try br.boolBit();
    sh.enable_intra_edge_filter = try br.boolBit();

    if (!sh.reduced_still_picture_header) {
        sh.enable_interintra_compound = try br.boolBit();
        sh.enable_masked_compound = try br.boolBit();
        sh.enable_warped_motion = try br.boolBit();
        sh.enable_dual_filter = try br.boolBit();
        sh.enable_order_hint = try br.boolBit();
        if (sh.enable_order_hint) {
            sh.enable_jnt_comp = try br.boolBit();
            sh.enable_ref_frame_mvs = try br.boolBit();
        }
        const choose_sct = try br.boolBit();
        sh.seq_force_screen_content_tools = if (choose_sct) 2 else @intCast(try br.f(1));
        if (sh.seq_force_screen_content_tools > 0) {
            const choose_imv = try br.boolBit();
            sh.seq_force_integer_mv = if (choose_imv) 2 else @intCast(try br.f(1));
        } else {
            sh.seq_force_integer_mv = 2;
        }
        if (sh.enable_order_hint) {
            sh.order_hint_bits = @intCast((try br.f(3)) + 1);
        } else {
            sh.order_hint_bits = 0;
        }
    }

    sh.enable_superres = try br.boolBit();
    sh.enable_cdef = try br.boolBit();
    sh.enable_restoration = try br.boolBit();

    // color_config() (§5.5.2)
    const high_bitdepth = try br.boolBit();
    if (sh.seq_profile == 2 and high_bitdepth) {
        sh.bit_depth = if (try br.boolBit()) 12 else 10;
    } else {
        sh.bit_depth = if (high_bitdepth) 10 else 8;
    }
    sh.mono_chrome = if (sh.seq_profile == 1) false else try br.boolBit();
    const color_desc = try br.boolBit();
    var cp: u8 = 2;
    var tc: u8 = 2;
    var mc: u8 = 2;
    if (color_desc) {
        cp = @intCast(try br.f(8));
        tc = @intCast(try br.f(8));
        mc = @intCast(try br.f(8));
    }
    if (sh.mono_chrome) {
        _ = try br.boolBit(); // color_range
        sh.subsampling_x = 1;
        sh.subsampling_y = 1;
    } else if (cp == 1 and tc == 13 and mc == 0) {
        sh.subsampling_x = 0;
        sh.subsampling_y = 0;
    } else {
        _ = try br.boolBit(); // color_range
        if (sh.seq_profile == 0) {
            sh.subsampling_x = 1;
            sh.subsampling_y = 1;
        } else if (sh.seq_profile == 1) {
            sh.subsampling_x = 0;
            sh.subsampling_y = 0;
        } else {
            if (sh.bit_depth == 12) {
                sh.subsampling_x = try br.bit();
                sh.subsampling_y = if (sh.subsampling_x == 1) try br.bit() else 0;
            } else {
                sh.subsampling_x = 1;
                sh.subsampling_y = 0;
            }
        }
        if (sh.subsampling_x == 1 and sh.subsampling_y == 1) {
            _ = try br.f(2); // chroma_sample_position
        }
    }
    if (!sh.mono_chrome) sh.separate_uv_delta_q = try br.boolBit();
    sh.film_grain_params_present = try br.boolBit();

    return sh;
}

pub const FrameType = enum(u2) {
    key_frame = 0,
    inter_frame = 1,
    intra_only_frame = 2,
    switch_frame = 3,
};

pub const TxMode = enum(u2) {
    only_4x4 = 0,
    largest = 1,
    select = 2,
};

pub const MAX_SEGMENTS: usize = 8;
pub const MAX_TILE_COLS: usize = 64;
pub const MAX_TILE_ROWS: usize = 64;

pub const FrameHeader = struct {
    show_existing_frame: bool = false,
    frame_type: FrameType = .key_frame,
    show_frame: bool = true,
    error_resilient_mode: bool = false,
    disable_cdf_update: bool = false,
    allow_screen_content_tools: bool = false,
    force_integer_mv: bool = false,
    allow_intrabc: bool = false,
    frame_width: usize = 0,
    frame_height: usize = 0,
    upscaled_width: usize = 0,
    render_width: usize = 0,
    render_height: usize = 0,
    mi_cols: usize = 0,
    mi_rows: usize = 0,
    disable_frame_end_update_cdf: bool = false,

    // Tile grid (in 4x4 MI units)
    tile_cols: usize = 1,
    tile_rows: usize = 1,
    tile_cols_log2: usize = 0,
    tile_rows_log2: usize = 0,
    mi_col_starts: [MAX_TILE_COLS + 1]usize = @splat(0),
    mi_row_starts: [MAX_TILE_ROWS + 1]usize = @splat(0),
    context_update_tile_id: usize = 0,
    tile_size_bytes: usize = 0,

    // Quantization
    base_q_idx: u8 = 0,
    delta_q_y_dc: i32 = 0,
    delta_q_u_dc: i32 = 0,
    delta_q_u_ac: i32 = 0,
    delta_q_v_dc: i32 = 0,
    delta_q_v_ac: i32 = 0,
    using_qmatrix: bool = false,
    qm_y: u4 = 15,
    qm_u: u4 = 15,
    qm_v: u4 = 15,

    // Segmentation
    segmentation_enabled: bool = false,
    segmentation_update_map: bool = false,
    segmentation_temporal_update: bool = false,
    segmentation_update_data: bool = false,
    seg_feature_enabled: [MAX_SEGMENTS][8]bool = @splat(@splat(false)),
    seg_feature_data: [MAX_SEGMENTS][8]i32 = @splat(@splat(0)),
    last_active_seg_id: u3 = 0,
    seg_id_preskip: bool = false,

    // Delta Q / LF
    delta_q_present: bool = false,
    delta_q_res: u5 = 0,
    delta_lf_present: bool = false,
    delta_lf_res: u5 = 0,
    delta_lf_multi: bool = false,

    // CDEF
    cdef_bits: u5 = 0,

    // Loop Restoration (remapped AV1 §5.9.20: 0=NONE, 1=WIENER, 2=SGRPROJ, 3=SWITCHABLE)
    lr_type: [3]u2 = .{ 0, 0, 0 },
    lr_unit_size_log2: [2]u4 = .{ 0, 0 },

    // Transform mode
    tx_mode: TxMode = .select,
    reduced_tx_set: bool = false,

    // Header size in bytes (where tile_group payload begins for OBU_FRAME)
    header_bytes: usize = 0,

    pub fn isIntraOnly(self: *const FrameHeader) bool {
        return self.frame_type == .key_frame or self.frame_type == .intra_only_frame;
    }

    pub fn isLossless(self: *const FrameHeader, qidx: i32) bool {
        return qidx == 0 and self.delta_q_y_dc == 0 and self.delta_q_u_dc == 0 and
            self.delta_q_u_ac == 0 and self.delta_q_v_dc == 0 and self.delta_q_v_ac == 0;
    }
};

const SEG_LVL_BITS = [8]u6{ 8, 6, 6, 6, 6, 3, 0, 0 };
const SEG_LVL_SIGNED = [8]bool{ true, true, true, true, true, false, false, false };

pub fn parseFrameHeader(sh: *const SeqHeader, payload: []const u8) !FrameHeader {
    var br = BitReader.init(payload);
    var fh = FrameHeader{};

    if (sh.reduced_still_picture_header) {
        fh.frame_type = .key_frame;
        fh.show_frame = true;
        fh.error_resilient_mode = true;
        fh.disable_cdf_update = true;
    } else {
        fh.show_existing_frame = try br.boolBit();
        if (fh.show_existing_frame) return error.ShowExistingFrame;
        fh.frame_type = @enumFromInt(try br.f(2));
        fh.show_frame = try br.boolBit();
        if (!fh.isIntraOnly()) return error.NotAnIntraFrame;

        if (!fh.show_frame) {
            _ = try br.boolBit(); // showable_frame
        }
        if (fh.frame_type == .switch_frame or (fh.frame_type == .key_frame and fh.show_frame)) {
            fh.error_resilient_mode = true;
        } else {
            fh.error_resilient_mode = try br.boolBit();
        }
    }

    fh.disable_cdf_update = try br.boolBit();
    if (sh.seq_force_screen_content_tools == 2) {
        fh.allow_screen_content_tools = try br.boolBit();
    } else {
        fh.allow_screen_content_tools = sh.seq_force_screen_content_tools != 0;
    }

    if (fh.allow_screen_content_tools) {
        if (sh.seq_force_integer_mv == 2) {
            fh.force_integer_mv = try br.boolBit();
        } else {
            fh.force_integer_mv = sh.seq_force_integer_mv != 0;
        }
    } else {
        fh.force_integer_mv = false;
    }

    if (sh.frame_id_numbers_present_flag) {
        _ = try br.f(sh.additional_frame_id_length + sh.delta_frame_id_length + 3);
    }

    const frame_size_override: bool = if (sh.reduced_still_picture_header) false else try br.boolBit();
    if (sh.enable_order_hint) {
        _ = try br.f(sh.order_hint_bits);
    }

    if (fh.frame_type == .key_frame and !fh.show_frame) {
        _ = try br.f(8); // refresh_frame_flags
    } else if (fh.frame_type == .intra_only_frame) {
        _ = try br.f(8); // refresh_frame_flags
    }

    if (frame_size_override) {
        fh.frame_width = @intCast((try br.f(sh.frame_width_bits)) + 1);
        fh.frame_height = @intCast((try br.f(sh.frame_height_bits)) + 1);
    } else {
        fh.frame_width = sh.max_frame_width;
        fh.frame_height = sh.max_frame_height;
    }

    // superres_params()
    if (sh.enable_superres and try br.boolBit()) {
        _ = try br.f(3); // coded_denom
        return error.UnsupportedSuperres;
    }
    fh.upscaled_width = fh.frame_width;
    fh.mi_cols = 2 * ((fh.frame_width + 7) >> 3);
    fh.mi_rows = 2 * ((fh.frame_height + 7) >> 3);

    // render_size()
    if (try br.boolBit()) {
        fh.render_width = @intCast((try br.f(16)) + 1);
        fh.render_height = @intCast((try br.f(16)) + 1);
    } else {
        fh.render_width = fh.upscaled_width;
        fh.render_height = fh.frame_height;
    }

    if (fh.allow_screen_content_tools and fh.upscaled_width == fh.frame_width) {
        fh.allow_intrabc = try br.boolBit();
    }

    if (sh.reduced_still_picture_header or fh.disable_cdf_update) {
        fh.disable_frame_end_update_cdf = true;
    } else {
        fh.disable_frame_end_update_cdf = try br.boolBit();
    }

    // tile_info() (§5.9.15)
    try parseTileInfo(sh, &fh, &br);

    // quantization_params() (§5.9.12)
    fh.base_q_idx = @intCast(try br.f(8));
    fh.delta_q_y_dc = try br.readDeltaQ();
    if (!sh.mono_chrome) {
        const diff_uv_delta = if (sh.separate_uv_delta_q) try br.boolBit() else false;
        fh.delta_q_u_dc = try br.readDeltaQ();
        fh.delta_q_u_ac = try br.readDeltaQ();
        if (diff_uv_delta) {
            fh.delta_q_v_dc = try br.readDeltaQ();
            fh.delta_q_v_ac = try br.readDeltaQ();
        } else {
            fh.delta_q_v_dc = fh.delta_q_u_dc;
            fh.delta_q_v_ac = fh.delta_q_u_ac;
        }
    }
    fh.using_qmatrix = try br.boolBit();
    if (fh.using_qmatrix) {
        fh.qm_y = @intCast(try br.f(4));
        fh.qm_u = @intCast(try br.f(4));
        fh.qm_v = if (sh.separate_uv_delta_q) @intCast(try br.f(4)) else fh.qm_u;
    }

    // segmentation_params() (§5.9.14)
    fh.segmentation_enabled = try br.boolBit();
    if (fh.segmentation_enabled) {
        fh.segmentation_update_map = true;
        fh.segmentation_temporal_update = false;
        fh.segmentation_update_data = true;
        for (0..MAX_SEGMENTS) |i| {
            for (0..8) |j| {
                if (try br.boolBit()) {
                    fh.seg_feature_enabled[i][j] = true;
                    const bits = SEG_LVL_BITS[j];
                    const v: i32 = if (bits == 0) 0 else if (SEG_LVL_SIGNED[j]) try br.su(bits + 1) else @intCast(try br.f(bits));
                    fh.seg_feature_data[i][j] = v;
                    fh.last_active_seg_id = @intCast(i);
                    if (j >= 5) fh.seg_id_preskip = true;
                }
            }
        }
    }

    // delta_q_params() (§5.9.17)
    if (fh.base_q_idx > 0) {
        fh.delta_q_present = try br.boolBit();
    }
    if (fh.delta_q_present) {
        fh.delta_q_res = @intCast(try br.f(2));
    }

    // delta_lf_params() (§5.9.18)
    if (fh.delta_q_present and !fh.allow_intrabc) {
        fh.delta_lf_present = try br.boolBit();
        if (fh.delta_lf_present) {
            fh.delta_lf_res = @intCast(try br.f(2));
            fh.delta_lf_multi = try br.boolBit();
        }
    }

    // Skip loop_filter_params(), cdef_params(), lr_params() (not needed for thumbnail decode)
    const coded_lossless = fh.isLossless(fh.base_q_idx) and !fh.segmentation_enabled;
    if (!coded_lossless and !fh.allow_intrabc) {
        // loop_filter_params()
        _ = try br.f(6); // lf[0]
        _ = try br.f(6); // lf[1]
        if (!sh.mono_chrome) {
            // Note: we check if lf[0]>0 or lf[1]>0 — actually AV1 reads lf[2], lf[3] whenever num_planes > 1 && (lf[0] || lf[1])
            // Re-read the 2 bits we just read? Let's save them cleanly!
            br.bit_pos -= 12;
            const lf0 = try br.f(6);
            const lf1 = try br.f(6);
            if (lf0 != 0 or lf1 != 0) {
                _ = try br.f(6);
                _ = try br.f(6);
            }
        }
        _ = try br.f(3); // sharpness
        const lf_delta_en = try br.boolBit();
        if (lf_delta_en and try br.boolBit()) {
            for (0..8) |_| {
                if (try br.boolBit()) _ = try br.su(7);
            }
            for (0..2) |_| {
                if (try br.boolBit()) _ = try br.su(7);
            }
        }

        // cdef_params()
        if (sh.enable_cdef) {
            _ = try br.f(2); // damping_minus_3
            const cdef_bits: usize = @intCast(try br.f(2));
            fh.cdef_bits = @intCast(cdef_bits);
            const num_cdef: usize = @as(usize, 1) << @intCast(cdef_bits);
            for (0..num_cdef) |_| {
                _ = try br.f(4); // y_pri
                _ = try br.f(2); // y_sec
                if (!sh.mono_chrome) {
                    _ = try br.f(4); // uv_pri
                    _ = try br.f(2); // uv_sec
                }
            }
        }

        // lr_params() (§5.9.20)
        if (sh.enable_restoration) {
            const num_planes: usize = if (sh.mono_chrome) 1 else 3;
            var uses_lr = false;
            var uses_chroma_lr = false;
            const REMAP_LR_TYPE = [4]u2{ 0, 3, 1, 2 }; // raw -> 0=NONE, 3=SWITCHABLE, 1=WIENER, 2=SGRPROJ
            for (0..num_planes) |p| {
                const raw_t: u2 = @intCast(try br.f(2));
                const t = REMAP_LR_TYPE[raw_t];
                fh.lr_type[p] = t;
                if (t != 0) {
                    uses_lr = true;
                    if (p > 0) uses_chroma_lr = true;
                }
            }
            if (uses_lr) {
                var lr_unit_shift: u4 = 0;
                if (sh.use_128x128_superblock) {
                    lr_unit_shift = @as(u4, @intFromBool(try br.boolBit())) + 1;
                } else {
                    lr_unit_shift = @intFromBool(try br.boolBit());
                    if (lr_unit_shift == 1) {
                        lr_unit_shift += @intFromBool(try br.boolBit());
                    }
                }
                fh.lr_unit_size_log2[0] = 6 + lr_unit_shift;
                var lr_uv_shift: u4 = 0;
                if (sh.subsampling_x == 1 and sh.subsampling_y == 1 and uses_chroma_lr) {
                    lr_uv_shift = @intFromBool(try br.boolBit());
                }
                fh.lr_unit_size_log2[1] = fh.lr_unit_size_log2[0] - lr_uv_shift;
            }
        }
    }

    // read_tx_mode() (§5.9.21)
    if (coded_lossless) {
        fh.tx_mode = .only_4x4;
    } else {
        fh.tx_mode = if (try br.boolBit()) .select else .largest;
    }

    // reduced_tx_set
    fh.reduced_tx_set = try br.boolBit();

    // global_motion_params() omitted for intra-only frames
    // film_grain_params() — not needed for thumbnails; byteAlign ends frame header before tile_group

    // In AV1 OBU_FRAME, frame_header_obu() is followed by byte_alignment() (§5.9.1)
    // Wait: film_grain_params() is present only when film_grain_params_present && show_frame
    // Since we don't decode film grain, just byte-align right after skipping it if present!
    if (sh.film_grain_params_present and fh.show_frame) {
        try skipFilmGrainParams(sh, &br);
    }

    br.byteAlign();
    fh.header_bytes = br.byteOffset();
    return fh;
}

fn parseTileInfo(sh: *const SeqHeader, fh: *FrameHeader, br: *BitReader) !void {
    const sb_cols = if (sh.use_128x128_superblock) (fh.mi_cols + 31) >> 5 else (fh.mi_cols + 15) >> 4;
    const sb_rows = if (sh.use_128x128_superblock) (fh.mi_rows + 31) >> 5 else (fh.mi_rows + 15) >> 4;
    const sb_shift: u6 = if (sh.use_128x128_superblock) 5 else 4;
    const sb_size: usize = @as(usize, sb_shift) + 2;
    const max_tile_width_sb: usize = @as(usize, 4096) >> @intCast(sb_size);
    const max_tile_area_sb: usize = @as(usize, 4096 * 2304) >> @intCast(2 * sb_size);
    const min_log2_tile_cols = tileLog2(max_tile_width_sb, sb_cols);
    const max_log2_tile_cols = tileLog2(1, @min(sb_cols, MAX_TILE_COLS));
    const max_log2_tile_rows = tileLog2(1, @min(sb_rows, MAX_TILE_ROWS));
    const min_log2_tiles = @max(min_log2_tile_cols, tileLog2(max_tile_area_sb, sb_rows * sb_cols));

    const uniform = try br.boolBit();
    if (uniform) {
        var cols_log2 = min_log2_tile_cols;
        while (cols_log2 < max_log2_tile_cols) : (cols_log2 += 1) {
            if (!try br.boolBit()) break;
        }
        fh.tile_cols_log2 = cols_log2;
        const tile_width_sb = (sb_cols + (@as(usize, 1) << @intCast(cols_log2)) - 1) >> @intCast(cols_log2);
        var i: usize = 0;
        var start_sb: usize = 0;
        while (start_sb < sb_cols) : (i += 1) {
            fh.mi_col_starts[i] = start_sb << sb_shift;
            start_sb += tile_width_sb;
        }
        fh.mi_col_starts[i] = fh.mi_cols;
        fh.tile_cols = i;

        const min_log2_tile_rows = min_log2_tiles -| cols_log2;
        var rows_log2 = min_log2_tile_rows;
        while (rows_log2 < max_log2_tile_rows) : (rows_log2 += 1) {
            if (!try br.boolBit()) break;
        }
        fh.tile_rows_log2 = rows_log2;
        const tile_height_sb = (sb_rows + (@as(usize, 1) << @intCast(rows_log2)) - 1) >> @intCast(rows_log2);
        i = 0;
        start_sb = 0;
        while (start_sb < sb_rows) : (i += 1) {
            fh.mi_row_starts[i] = start_sb << sb_shift;
            start_sb += tile_height_sb;
        }
        fh.mi_row_starts[i] = fh.mi_rows;
        fh.tile_rows = i;
    } else {
        var widest_tile_sb: usize = 0;
        var start_sb: usize = 0;
        var i: usize = 0;
        while (start_sb < sb_cols) : (i += 1) {
            fh.mi_col_starts[i] = start_sb << sb_shift;
            const max_width = @min(sb_cols - start_sb, max_tile_width_sb);
            const size_sb = (try br.ns(@intCast(max_width))) + 1;
            widest_tile_sb = @max(widest_tile_sb, size_sb);
            start_sb += size_sb;
        }
        fh.mi_col_starts[i] = fh.mi_cols;
        fh.tile_cols = i;
        fh.tile_cols_log2 = tileLog2(1, fh.tile_cols);

        const max_tile_height_sb: usize = if (min_log2_tiles > 0)
            @max(1, max_tile_area_sb / widest_tile_sb)
        else
            sb_rows;
        start_sb = 0;
        i = 0;
        while (start_sb < sb_rows) : (i += 1) {
            fh.mi_row_starts[i] = start_sb << sb_shift;
            const max_height = @min(sb_rows - start_sb, max_tile_height_sb);
            const size_sb = (try br.ns(@intCast(max_height))) + 1;
            start_sb += size_sb;
        }
        fh.mi_row_starts[i] = fh.mi_rows;
        fh.tile_rows = i;
        fh.tile_rows_log2 = tileLog2(1, fh.tile_rows);
    }

    if (fh.tile_cols_log2 > 0 or fh.tile_rows_log2 > 0) {
        fh.context_update_tile_id = @intCast(try br.f(@intCast(fh.tile_cols_log2 + fh.tile_rows_log2)));
        fh.tile_size_bytes = @intCast((try br.f(2)) + 1);
    }
}

fn skipFilmGrainParams(sh: *const SeqHeader, br: *BitReader) !void {
    if (!try br.boolBit()) return; // apply_grain
    _ = try br.f(16); // grain_seed
    const num_y: usize = @intCast(try br.f(4));
    try br.skip(num_y * 14);
    const chroma_from_luma = if (sh.mono_chrome) false else try br.boolBit();
    const num_cb: usize = if (sh.mono_chrome or chroma_from_luma) 0 else @intCast(try br.f(4));
    const num_cr: usize = if (sh.mono_chrome or chroma_from_luma) 0 else @intCast(try br.f(4));
    try br.skip((num_cb + num_cr) * 14);
    const scaling_shift_minus_8 = try br.f(2);
    _ = scaling_shift_minus_8;
    const ar_coeff_lag: usize = @intCast(try br.f(2));
    const num_pos_luma = 2 * ar_coeff_lag * (ar_coeff_lag + 1);
    const num_pos_chroma = if (num_y > 0) num_pos_luma + 1 else num_pos_luma;
    if (num_y > 0) try br.skip(num_pos_luma * 8);
    if (chroma_from_luma or num_cb > 0) try br.skip(num_pos_chroma * 8);
    if (chroma_from_luma or num_cr > 0) try br.skip(num_pos_chroma * 8);
    _ = try br.f(2); // ar_coeff_shift_minus_6
    _ = try br.f(2); // grain_scale_shift
    if (num_cb > 0) try br.skip(8 + 9 + 9);
    if (num_cr > 0) try br.skip(8 + 9 + 9);
    _ = try br.boolBit(); // overlap_flag
    _ = try br.boolBit(); // clip_to_restricted_range
}

pub const TileSlice = struct {
    tile_idx: usize,
    row: usize,
    col: usize,
    data: []const u8,
};

/// Splits a `tile_group` payload into individual tile byte slices (§5.11.1).
pub fn parseTileGroup(allocator: std.mem.Allocator, fh: *const FrameHeader, payload: []const u8) ![]TileSlice {
    const num_tiles = fh.tile_rows * fh.tile_cols;
    var tg_start: usize = 0;
    var tg_end: usize = num_tiles - 1;
    var pos: usize = 0;

    if (num_tiles > 1) {
        const tile_start_and_end_present = (payload[0] & 0x80) != 0;
        var br = BitReader.init(payload);
        _ = try br.bit();
        if (tile_start_and_end_present) {
            const tile_bits: u6 = @intCast(fh.tile_cols_log2 + fh.tile_rows_log2);
            tg_start = @intCast(try br.f(tile_bits));
            tg_end = @intCast(try br.f(tile_bits));
        }
        br.byteAlign();
        pos = br.byteOffset();
    }

    var list = std.ArrayList(TileSlice).empty;
    errdefer list.deinit(allocator);

    var tile_num = tg_start;
    while (tile_num <= tg_end and tile_num < num_tiles) : (tile_num += 1) {
        const tile_size: usize = if (tile_num == tg_end)
            payload.len - pos
        else blk: {
            if (pos + fh.tile_size_bytes > payload.len) return error.TruncatedTile;
            var sz: usize = 0;
            for (0..fh.tile_size_bytes) |i| {
                sz |= @as(usize, payload[pos + i]) << @intCast(i * 8);
            }
            pos += fh.tile_size_bytes;
            sz += 1;
            if (pos + sz > payload.len) return error.TruncatedTile;
            break :blk sz;
        };

        try list.append(allocator, .{
            .tile_idx = tile_num,
            .row = tile_num / fh.tile_cols,
            .col = tile_num % fh.tile_cols,
            .data = payload[pos .. pos + tile_size],
        });
        pos += tile_size;
    }

    return list.toOwnedSlice(allocator);
}

test "AV1 OBU header parser decodes all 3 SVT-AV1 fixtures" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const sampler = @import("../keyframe_sampler.zig");

    const cases = [_]struct { path: [:0]const u8, w: usize, h: usize, bd: u8 }{
        .{ .path = "tests/fixtures/av1_10bit_aac.mkv", .w = 160, .h = 90, .bd = 10 },
        .{ .path = "tests/fixtures/thumb_av1_8bit.mkv", .w = 320, .h = 180, .bd = 8 },
        .{ .path = "tests/fixtures/thumb_av1_10bit.mkv", .w = 320, .h = 180, .bd = 10 },
    };

    for (cases) |c| {
        var sampled = try sampler.sampleKeyframes(allocator, io, c.path, 1);
        defer sampled.deinit(allocator);

        var sh: ?SeqHeader = null;
        if (av1cConfigObus(sampled.extradata).len > 0) {
            const cfg_obus = try parseObus(allocator, av1cConfigObus(sampled.extradata));
            defer allocator.free(cfg_obus);
            for (cfg_obus) |o| {
                if (o.obu_type == .sequence_header) sh = try parseSeqHeader(o.payload);
            }
        }
        const pkt_obus = try parseObus(allocator, sampled.packets[0]);
        defer allocator.free(pkt_obus);
        var fh: ?FrameHeader = null;
        for (pkt_obus) |o| {
            if (o.obu_type == .sequence_header) {
                sh = try parseSeqHeader(o.payload);
            } else if (o.obu_type == .frame) {
                fh = try parseFrameHeader(&sh.?, o.payload);
            } else if (o.obu_type == .frame_header) {
                fh = try parseFrameHeader(&sh.?, o.payload);
            }
        }
        try std.testing.expect(sh != null and fh != null);
        try std.testing.expectEqual(c.w, fh.?.frame_width);
        try std.testing.expectEqual(c.h, fh.?.frame_height);
        try std.testing.expectEqual(c.bd, sh.?.bit_depth);
    }
}
