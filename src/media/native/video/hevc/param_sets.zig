const std = @import("std");
const h264_nal = @import("../h264/nal.zig");

pub const BitReader = h264_nal.BitReader;
pub const rbspFromEbsp = h264_nal.rbspFromEbsp;

pub const HevcNalUnit = struct {
    nal_unit_type: u6,
    layer_id: u6,
    temporal_id_plus1: u3,
    ebsp: []const u8, // Payload after the 2-byte HEVC NAL header
};

/// Splits an HVCC length-prefixed packet into HEVC NAL units.
pub fn splitHvccNals(allocator: std.mem.Allocator, packet: []const u8, nal_length_size: u8) ![]HevcNalUnit {
    if (nal_length_size != 1 and nal_length_size != 2 and nal_length_size != 4) {
        return error.InvalidNalLengthSize;
    }
    var list = std.ArrayList(HevcNalUnit).empty;
    errdefer list.deinit(allocator);

    var pos: usize = 0;
    while (pos + nal_length_size <= packet.len) {
        const nal_len: usize = switch (nal_length_size) {
            1 => packet[pos],
            2 => std.mem.readInt(u16, packet[pos..][0..2], .big),
            4 => std.mem.readInt(u32, packet[pos..][0..4], .big),
            else => unreachable,
        };
        pos += nal_length_size;
        if (nal_len < 2) {
            pos += nal_len;
            continue;
        }
        if (pos + nal_len > packet.len) break;

        const h0 = packet[pos];
        const h1 = packet[pos + 1];
        try list.append(allocator, .{
            .nal_unit_type = @intCast((h0 >> 1) & 0x3F),
            .layer_id = @intCast(((h0 & 1) << 5) | (h1 >> 3)),
            .temporal_id_plus1 = @intCast(h1 & 0x07),
            .ebsp = packet[pos + 2 .. pos + nal_len],
        });
        pos += nal_len;
    }
    return list.toOwnedSlice(allocator);
}

pub const HevcSps = struct {
    valid: bool = false,
    sps_id: u8 = 0,
    chroma_format_idc: u8 = 1,
    separate_colour_plane_flag: bool = false,
    pic_width_in_luma_samples: usize = 0,
    pic_height_in_luma_samples: usize = 0,
    crop_left: usize = 0,
    crop_right: usize = 0,
    crop_top: usize = 0,
    crop_bottom: usize = 0,
    bit_depth_luma: u8 = 8,
    bit_depth_chroma: u8 = 8,
    log2_max_pic_order_cnt_lsb: u8 = 8,
    log2_min_luma_cb_size: u5 = 3,
    log2_diff_max_min_luma_cb_size: u5 = 3,
    log2_min_tb_size: u5 = 2,
    log2_diff_max_min_tb_size: u5 = 3,
    max_transform_hierarchy_depth_intra: u8 = 0,
    scaling_list_enabled_flag: bool = false,
    amp_enabled_flag: bool = false,
    sao_enabled_flag: bool = false,
    pcm_enabled_flag: bool = false,
    pcm_bit_depth_luma: u8 = 8,
    pcm_bit_depth_chroma: u8 = 8,
    log2_min_pcm_cb_size: u5 = 3,
    log2_max_pcm_cb_size: u5 = 5,
    pcm_loop_filter_disabled_flag: bool = false,
    num_short_term_ref_pic_sets: u32 = 0,
    st_rps_num_delta_pocs: [65]u32 = @splat(0),
    long_term_ref_pics_present_flag: bool = false,
    num_long_term_ref_pics_sps: u32 = 0,
    sps_temporal_mvp_enabled_flag: bool = false,
    strong_intra_smoothing_enabled_flag: bool = false,

    pub fn ctbLog2Size(self: *const HevcSps) u5 {
        return self.log2_min_luma_cb_size + self.log2_diff_max_min_luma_cb_size;
    }

    pub fn ctbSize(self: *const HevcSps) usize {
        return @as(usize, 1) << self.ctbLog2Size();
    }

    pub fn minCbSize(self: *const HevcSps) usize {
        return @as(usize, 1) << self.log2_min_luma_cb_size;
    }

    pub fn maxTbLog2Size(self: *const HevcSps) u5 {
        return self.log2_min_tb_size + self.log2_diff_max_min_tb_size;
    }

    pub fn picWidthInCtbs(self: *const HevcSps) usize {
        const ctb = self.ctbSize();
        return (self.pic_width_in_luma_samples + ctb - 1) / ctb;
    }

    pub fn picHeightInCtbs(self: *const HevcSps) usize {
        const ctb = self.ctbSize();
        return (self.pic_height_in_luma_samples + ctb - 1) / ctb;
    }
};

pub const HevcPps = struct {
    valid: bool = false,
    pps_id: u8 = 0,
    sps_id: u8 = 0,
    dependent_slice_segments_enabled_flag: bool = false,
    output_flag_present_flag: bool = false,
    num_extra_slice_header_bits: u8 = 0,
    sign_data_hiding_enabled_flag: bool = false,
    cabac_init_present_flag: bool = false,
    num_ref_idx_l0_default_active_minus1: u32 = 0,
    num_ref_idx_l1_default_active_minus1: u32 = 0,
    init_qp_minus26: i32 = 0,
    constrained_intra_pred_flag: bool = false,
    transform_skip_enabled_flag: bool = false,
    cu_qp_delta_enabled_flag: bool = false,
    diff_cu_qp_delta_depth: u5 = 0,
    cb_qp_offset: i32 = 0,
    cr_qp_offset: i32 = 0,
    pps_slice_chroma_qp_offsets_present_flag: bool = false,
    weighted_pred_flag: bool = false,
    weighted_bipred_flag: bool = false,
    transquant_bypass_enabled_flag: bool = false,
    tiles_enabled_flag: bool = false,
    entropy_coding_sync_enabled_flag: bool = false,
    num_tile_columns: usize = 1,
    num_tile_rows: usize = 1,
    uniform_spacing_flag: bool = true,
    col_width_minus1: [64]usize = @splat(0),
    row_height_minus1: [64]usize = @splat(0),
    loop_filter_across_tiles_enabled_flag: bool = true,
    pps_loop_filter_across_slices_enabled_flag: bool = true,
    deblocking_filter_control_present_flag: bool = false,
    deblocking_filter_override_enabled_flag: bool = false,
    pps_deblocking_filter_disabled_flag: bool = false,
    pps_scaling_list_data_present_flag: bool = false,
    lists_modification_present_flag: bool = false,
    log2_parallel_merge_level_minus2: u32 = 0,
    slice_segment_header_extension_present_flag: bool = false,
};

pub const HevcParamSets = struct {
    nal_length_size: u8 = 4,
    sps_list: [16]HevcSps = @splat(HevcSps{}),
    pps_list: [64]HevcPps = @splat(HevcPps{}),

    pub fn parseHvcc(self: *HevcParamSets, allocator: std.mem.Allocator, hvcc: []const u8) !void {
        if (hvcc.len < 23) return error.InvalidHvcc;
        self.nal_length_size = (hvcc[21] & 0x03) + 1;
        const num_arrays: usize = hvcc[22];
        var pos: usize = 23;

        for (0..num_arrays) |_| {
            if (pos + 3 > hvcc.len) break;
            const nal_type: u6 = @intCast(hvcc[pos] & 0x3F);
            const num_nals = std.mem.readInt(u16, hvcc[pos + 1 ..][0..2], .big);
            pos += 3;

            for (0..num_nals) |_| {
                if (pos + 2 > hvcc.len) return error.InvalidHvcc;
                const nal_len = std.mem.readInt(u16, hvcc[pos..][0..2], .big);
                pos += 2;
                if (pos + nal_len > hvcc.len) return error.InvalidHvcc;
                if (nal_len > 2) {
                    const ebsp = hvcc[pos + 2 .. pos + nal_len];
                    if (nal_type == 33) {
                        const sps = try parseSpsEbsp(allocator, ebsp);
                        if (sps.sps_id < 16) self.sps_list[sps.sps_id] = sps;
                    } else if (nal_type == 34) {
                        const pps = try parsePpsEbsp(allocator, ebsp);
                        if (pps.pps_id < 64) self.pps_list[pps.pps_id] = pps;
                    }
                }
                pos += nal_len;
            }
        }
    }
};

fn skipProfileTierLevel(br: *BitReader, max_sub_layers_minus1: usize) !void {
    try br.skipBits(2 + 1 + 5 + 32 + 48 + 8); // general_profile_space..general_level_idc (96 bits = 12 bytes)
    var sub_profile: [8]bool = @splat(false);
    var sub_level: [8]bool = @splat(false);
    for (0..max_sub_layers_minus1) |i| {
        sub_profile[i] = (try br.readBit()) != 0;
        sub_level[i] = (try br.readBit()) != 0;
    }
    if (max_sub_layers_minus1 > 0) {
        for (max_sub_layers_minus1..8) |_| try br.skipBits(2);
    }
    for (0..max_sub_layers_minus1) |i| {
        if (sub_profile[i]) try br.skipBits(88);
        if (sub_level[i]) try br.skipBits(8);
    }
}

fn skipScalingListData(br: *BitReader) !void {
    for (0..4) |size_id| {
        const num_matrices: usize = if (size_id == 3) 2 else 6;
        for (0..num_matrices) |_| {
            const pred_mode = (try br.readBit()) != 0;
            if (!pred_mode) {
                _ = try br.readUe(); // scaling_list_pred_matrix_id_delta
            } else {
                const coef_num: usize = @min(64, @as(usize, 1) << @intCast(4 + (size_id << 1)));
                if (size_id > 1) _ = try br.readSe(); // scaling_list_dc_coef_minus8
                for (0..coef_num) |_| _ = try br.readSe();
            }
        }
    }
}

/// Skips an ITU-T H.265 §7.3.7 `st_ref_pic_set(stRpsIdx)` structure and records
/// `num_delta_pocs[st_rps_idx]` so subsequent inter-predicted RPS entries can reference it.
pub fn skipShortTermRefPicSet(
    br: *BitReader,
    st_rps_idx: usize,
    num_st_rps: usize,
    num_delta_pocs: *[65]u32,
) !void {
    if (st_rps_idx > 64) return error.InvalidRps;
    const inter_pred = if (st_rps_idx != 0) (try br.readBit()) != 0 else false;
    if (inter_pred) {
        const delta_idx_minus1: usize = if (st_rps_idx == num_st_rps) @intCast(try br.readUe()) else 0;
        if (delta_idx_minus1 >= st_rps_idx) return error.InvalidRps;
        const ref_rps_idx = st_rps_idx - 1 - delta_idx_minus1;
        _ = try br.readBit(); // delta_rps_sign
        _ = try br.readUe(); // abs_delta_rps_minus1
        const ref_num = num_delta_pocs[ref_rps_idx];
        if (ref_num > 64) return error.InvalidRps;
        var cur_num: u32 = 0;
        for (0..ref_num + 1) |_| {
            const used = (try br.readBit()) != 0;
            const use_delta = if (!used) (try br.readBit()) != 0 else true;
            if (used or use_delta) cur_num += 1;
        }
        num_delta_pocs[st_rps_idx] = cur_num;
    } else {
        const num_neg = try br.readUe();
        const num_pos = try br.readUe();
        if (num_neg > 64 or num_pos > 64) return error.InvalidRps;
        for (0..num_neg) |_| {
            _ = try br.readUe(); // delta_poc_s0_minus1
            _ = try br.readBit(); // used_by_curr_pic_s0_flag
        }
        for (0..num_pos) |_| {
            _ = try br.readUe(); // delta_poc_s1_minus1
            _ = try br.readBit(); // used_by_curr_pic_s1_flag
        }
        num_delta_pocs[st_rps_idx] = num_neg + num_pos;
    }
}

pub fn parseSpsEbsp(allocator: std.mem.Allocator, ebsp: []const u8) !HevcSps {
    const rbsp = try rbspFromEbsp(allocator, ebsp);
    defer allocator.free(rbsp);

    var br = BitReader.init(rbsp);
    var sps = HevcSps{};

    _ = try br.readBits(4); // sps_video_parameter_set_id
    const max_sub_layers_minus1: usize = @intCast(try br.readBits(3));
    _ = try br.readBit(); // sps_temporal_id_nesting_flag
    try skipProfileTierLevel(&br, max_sub_layers_minus1);

    const sps_id = try br.readUe();
    if (sps_id >= 16) return error.InvalidSps;
    sps.sps_id = @intCast(sps_id);

    sps.chroma_format_idc = @intCast(try br.readUe());
    if (sps.chroma_format_idc == 3) {
        sps.separate_colour_plane_flag = (try br.readBit()) != 0;
    }
    sps.pic_width_in_luma_samples = @intCast(try br.readUe());
    sps.pic_height_in_luma_samples = @intCast(try br.readUe());

    const conformance_window_flag = (try br.readBit()) != 0;
    if (conformance_window_flag) {
        const sub_w: usize = if (sps.chroma_format_idc == 1 or sps.chroma_format_idc == 2) 2 else 1;
        const sub_h: usize = if (sps.chroma_format_idc == 1) 2 else 1;
        sps.crop_left = @as(usize, try br.readUe()) * sub_w;
        sps.crop_right = @as(usize, try br.readUe()) * sub_w;
        sps.crop_top = @as(usize, try br.readUe()) * sub_h;
        sps.crop_bottom = @as(usize, try br.readUe()) * sub_h;
    }

    sps.bit_depth_luma = @intCast((try br.readUe()) + 8);
    sps.bit_depth_chroma = @intCast((try br.readUe()) + 8);
    sps.log2_max_pic_order_cnt_lsb = @intCast((try br.readUe()) + 4);

    const ordering_info_present = (try br.readBit()) != 0;
    const start_layer: usize = if (ordering_info_present) 0 else max_sub_layers_minus1;
    for (start_layer..max_sub_layers_minus1 + 1) |_| {
        _ = try br.readUe(); // sps_max_dec_pic_buffering_minus1
        _ = try br.readUe(); // sps_max_num_reorder_pics
        _ = try br.readUe(); // sps_max_latency_increase_plus1
    }

    sps.log2_min_luma_cb_size = @intCast((try br.readUe()) + 3);
    sps.log2_diff_max_min_luma_cb_size = @intCast(try br.readUe());
    sps.log2_min_tb_size = @intCast((try br.readUe()) + 2);
    sps.log2_diff_max_min_tb_size = @intCast(try br.readUe());
    _ = try br.readUe(); // max_transform_hierarchy_depth_inter
    sps.max_transform_hierarchy_depth_intra = @intCast(try br.readUe());

    sps.scaling_list_enabled_flag = (try br.readBit()) != 0;
    if (sps.scaling_list_enabled_flag) {
        const sps_scaling_present = (try br.readBit()) != 0;
        if (sps_scaling_present) try skipScalingListData(&br);
    }

    sps.amp_enabled_flag = (try br.readBit()) != 0;
    sps.sao_enabled_flag = (try br.readBit()) != 0;
    sps.pcm_enabled_flag = (try br.readBit()) != 0;
    if (sps.pcm_enabled_flag) {
        sps.pcm_bit_depth_luma = @intCast((try br.readBits(4)) + 1);
        sps.pcm_bit_depth_chroma = @intCast((try br.readBits(4)) + 1);
        sps.log2_min_pcm_cb_size = @intCast((try br.readUe()) + 3);
        const diff_pcm: u5 = @intCast(try br.readUe());
        sps.log2_max_pcm_cb_size = sps.log2_min_pcm_cb_size + diff_pcm;
        sps.pcm_loop_filter_disabled_flag = (try br.readBit()) != 0;
    }

    sps.num_short_term_ref_pic_sets = try br.readUe();
    if (sps.num_short_term_ref_pic_sets > 64) return error.InvalidSps;
    const num_st_rps: usize = @intCast(sps.num_short_term_ref_pic_sets);
    for (0..num_st_rps) |st_idx| {
        try skipShortTermRefPicSet(&br, st_idx, num_st_rps, &sps.st_rps_num_delta_pocs);
    }

    sps.long_term_ref_pics_present_flag = (try br.readBit()) != 0;
    if (sps.long_term_ref_pics_present_flag) {
        const num_lt = try br.readUe();
        if (num_lt > 32) return error.InvalidSps;
        sps.num_long_term_ref_pics_sps = num_lt;
        for (0..num_lt) |_| {
            _ = try br.readBits(@intCast(sps.log2_max_pic_order_cnt_lsb));
            _ = try br.readBit();
        }
    }

    sps.sps_temporal_mvp_enabled_flag = (try br.readBit()) != 0;
    sps.strong_intra_smoothing_enabled_flag = (try br.readBit()) != 0;

    sps.valid = true;
    return sps;
}

pub fn parsePpsEbsp(allocator: std.mem.Allocator, ebsp: []const u8) !HevcPps {
    const rbsp = try rbspFromEbsp(allocator, ebsp);
    defer allocator.free(rbsp);

    var br = BitReader.init(rbsp);
    var pps = HevcPps{};

    const pps_id = try br.readUe();
    if (pps_id >= 64) return error.InvalidPps;
    pps.pps_id = @intCast(pps_id);

    const sps_id = try br.readUe();
    if (sps_id >= 16) return error.InvalidPps;
    pps.sps_id = @intCast(sps_id);

    pps.dependent_slice_segments_enabled_flag = (try br.readBit()) != 0;
    pps.output_flag_present_flag = (try br.readBit()) != 0;
    pps.num_extra_slice_header_bits = @intCast(try br.readBits(3));
    pps.sign_data_hiding_enabled_flag = (try br.readBit()) != 0;
    pps.cabac_init_present_flag = (try br.readBit()) != 0;
    pps.num_ref_idx_l0_default_active_minus1 = try br.readUe();
    pps.num_ref_idx_l1_default_active_minus1 = try br.readUe();
    pps.init_qp_minus26 = try br.readSe();
    pps.constrained_intra_pred_flag = (try br.readBit()) != 0;
    pps.transform_skip_enabled_flag = (try br.readBit()) != 0;
    pps.cu_qp_delta_enabled_flag = (try br.readBit()) != 0;
    if (pps.cu_qp_delta_enabled_flag) {
        pps.diff_cu_qp_delta_depth = @intCast(try br.readUe());
    }
    pps.cb_qp_offset = try br.readSe();
    pps.cr_qp_offset = try br.readSe();
    pps.pps_slice_chroma_qp_offsets_present_flag = (try br.readBit()) != 0;
    pps.weighted_pred_flag = (try br.readBit()) != 0;
    pps.weighted_bipred_flag = (try br.readBit()) != 0;
    pps.transquant_bypass_enabled_flag = (try br.readBit()) != 0;
    pps.tiles_enabled_flag = (try br.readBit()) != 0;
    pps.entropy_coding_sync_enabled_flag = (try br.readBit()) != 0;

    if (pps.tiles_enabled_flag) {
        pps.num_tile_columns = @intCast((try br.readUe()) + 1);
        pps.num_tile_rows = @intCast((try br.readUe()) + 1);
        if (pps.num_tile_columns > 64 or pps.num_tile_rows > 64) return error.TooManyTiles;
        pps.uniform_spacing_flag = (try br.readBit()) != 0;
        if (!pps.uniform_spacing_flag) {
            for (0..pps.num_tile_columns - 1) |i| {
                pps.col_width_minus1[i] = @intCast(try br.readUe());
            }
            for (0..pps.num_tile_rows - 1) |i| {
                pps.row_height_minus1[i] = @intCast(try br.readUe());
            }
        }
        pps.loop_filter_across_tiles_enabled_flag = (try br.readBit()) != 0;
    }

    pps.pps_loop_filter_across_slices_enabled_flag = (try br.readBit()) != 0;
    pps.deblocking_filter_control_present_flag = (try br.readBit()) != 0;
    if (pps.deblocking_filter_control_present_flag) {
        pps.deblocking_filter_override_enabled_flag = (try br.readBit()) != 0;
        pps.pps_deblocking_filter_disabled_flag = (try br.readBit()) != 0;
        if (!pps.pps_deblocking_filter_disabled_flag) {
            _ = try br.readSe(); // pps_beta_offset_div2
            _ = try br.readSe(); // pps_tc_offset_div2
        }
    }

    pps.pps_scaling_list_data_present_flag = (try br.readBit()) != 0;
    if (pps.pps_scaling_list_data_present_flag) try skipScalingListData(&br);

    pps.lists_modification_present_flag = (try br.readBit()) != 0;
    pps.log2_parallel_merge_level_minus2 = try br.readUe();
    pps.slice_segment_header_extension_present_flag = (try br.readBit()) != 0;

    pps.valid = true;
    return pps;
}

pub const RbspWithMap = struct {
    rbsp: []u8,
    ebsp_to_rbsp: []usize,
    rbsp_to_ebsp: []usize,

    pub fn deinit(self: *RbspWithMap, allocator: std.mem.Allocator) void {
        allocator.free(self.rbsp);
        allocator.free(self.ebsp_to_rbsp);
        allocator.free(self.rbsp_to_ebsp);
    }
};

/// Removes `0x00 0x00 0x03` emulation prevention bytes from `ebsp` while recording
/// bidirectional byte-offset maps between EBSP (used by HEVC entry_point_offsets) and RBSP.
pub fn rbspFromEbspWithMap(allocator: std.mem.Allocator, ebsp: []const u8) !RbspWithMap {
    var rbsp = std.ArrayList(u8).empty;
    errdefer rbsp.deinit(allocator);
    try rbsp.ensureTotalCapacity(allocator, ebsp.len);

    const ebsp_to_rbsp = try allocator.alloc(usize, ebsp.len + 1);
    errdefer allocator.free(ebsp_to_rbsp);

    var rbsp_to_ebsp = std.ArrayList(usize).empty;
    errdefer rbsp_to_ebsp.deinit(allocator);
    try rbsp_to_ebsp.ensureTotalCapacity(allocator, ebsp.len + 1);

    var zeros: usize = 0;
    for (ebsp, 0..) |b, i| {
        ebsp_to_rbsp[i] = rbsp.items.len;
        if (zeros >= 2 and b == 0x03) {
            zeros = 0;
            continue;
        }
        try rbsp.append(allocator, b);
        try rbsp_to_ebsp.append(allocator, i);
        if (b == 0x00) {
            zeros += 1;
        } else {
            zeros = 0;
        }
    }
    ebsp_to_rbsp[ebsp.len] = rbsp.items.len;
    try rbsp_to_ebsp.append(allocator, ebsp.len);

    const rbsp_slice = try rbsp.toOwnedSlice(allocator);
    errdefer allocator.free(rbsp_slice);
    const r2e_slice = try rbsp_to_ebsp.toOwnedSlice(allocator);

    return .{
        .rbsp = rbsp_slice,
        .ebsp_to_rbsp = ebsp_to_rbsp,
        .rbsp_to_ebsp = r2e_slice,
    };
}

test "skipShortTermRefPicSet skips inline CRA and inter-predicted RPS" {
    // Bit stream matching Вальпургиева ночь Юго-Запад.mkv CRA (st_rps_idx == 0, num_st_rps == 0):
    // num_neg=4 (00101), num_pos=0 (1),
    // s0[0]: delta=2 (011), used=0 (0)
    // s0[1]: delta=0 (1), used=0 (0)
    // s0[2]: delta=1 (010), used=0 (0)
    // s0[3]: delta=0 (1), used=0 (0)
    // Total = 5 + 1 + 3 + 1 + 1 + 1 + 3 + 1 + 1 + 1 = 18 bits, followed by marker bit 1
    // Bits: 00101 1 011 0 1 0 010 0 1 0 | 1 00000
    // Bytes: 00101101 (0x2D), 10100100 (0xA4), 10100000 (0xA0)
    const inline_bytes = [_]u8{ 0x2D, 0xA4, 0xA0 };
    var br1 = BitReader.init(&inline_bytes);
    var num_delta_pocs1: [65]u32 = @splat(0);
    try skipShortTermRefPicSet(&br1, 0, 0, &num_delta_pocs1);
    try std.testing.expectEqual(@as(u32, 4), num_delta_pocs1[0]);
    try std.testing.expectEqual(@as(u1, 1), try br1.readBit());

    // Inter-predicted RPS in slice header (st_rps_idx == 2 == num_st_rps, referencing idx 0):
    // inter_pred=1 (1), delta_idx_minus1=1 (010), delta_rps_sign=0 (0), abs_delta_rps_minus1=0 (1),
    // ref_num = num_delta_pocs[0] = 2 -> 3 entries:
    //   [0]: used=1 (1)
    //   [1]: used=0 (0), use_delta=1 (1)
    //   [2]: used=0 (0), use_delta=0 (0)
    // Followed by marker bit 1
    // Bits: 1 010 0 1 1 01 00 1 000
    // Bytes: 10100110 (0xA6), 10010000 (0x90)
    const inter_bytes = [_]u8{ 0xA6, 0x90 };
    var br2 = BitReader.init(&inter_bytes);
    var num_delta_pocs2: [65]u32 = @splat(0);
    num_delta_pocs2[0] = 2;
    num_delta_pocs2[1] = 1;
    try skipShortTermRefPicSet(&br2, 2, 2, &num_delta_pocs2);
    try std.testing.expectEqual(@as(u32, 2), num_delta_pocs2[2]);
    try std.testing.expectEqual(@as(u1, 1), try br2.readBit());
}
