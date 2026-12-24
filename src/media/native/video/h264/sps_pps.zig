const std = @import("std");
const nal = @import("nal.zig");

pub const ZIGZAG_4X4 = [16]u8{
    0, 1, 4, 8,
    5, 2, 3, 6,
    9, 12, 13, 10,
    7, 11, 14, 15,
};

pub const ZIGZAG_8X8 = [64]u8{
    0,  1,  8,  16, 9,  2,  3,  10,
    17, 24, 32, 25, 18, 11, 4,  5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
};

pub const DEFAULT_SCALING_4X4_INTRA = [16]u8{
    6,  13, 13, 20,
    20, 20, 28, 28,
    28, 28, 32, 32,
    32, 37, 37, 42,
};

pub const DEFAULT_SCALING_4X4_INTER = [16]u8{
    10, 14, 14, 20,
    20, 20, 24, 24,
    24, 24, 27, 27,
    27, 30, 30, 34,
};

pub const DEFAULT_SCALING_8X8_INTRA = [64]u8{
    6,  10, 10, 13, 11, 13, 16, 16,
    16, 16, 18, 18, 18, 18, 18, 23,
    23, 23, 23, 23, 23, 25, 25, 25,
    25, 25, 25, 25, 27, 27, 27, 27,
    27, 27, 27, 27, 29, 29, 29, 29,
    29, 29, 29, 31, 31, 31, 31, 31,
    31, 33, 33, 33, 33, 33, 36, 36,
    36, 36, 38, 38, 38, 40, 40, 42,
};

pub const DEFAULT_SCALING_8X8_INTER = [64]u8{
    9,  13, 13, 15, 13, 15, 17, 17,
    17, 17, 19, 19, 19, 19, 19, 21,
    21, 21, 21, 21, 21, 22, 22, 22,
    22, 22, 22, 22, 24, 24, 24, 24,
    24, 24, 24, 24, 25, 25, 25, 25,
    25, 25, 25, 27, 27, 27, 27, 27,
    27, 28, 28, 28, 28, 28, 30, 30,
    30, 30, 32, 32, 32, 33, 33, 35,
};

pub const FLAT_SCALING_4X4: [16]u8 = @splat(16);
pub const FLAT_SCALING_8X8: [64]u8 = @splat(16);

pub const Sps = struct {
    valid: bool = false,
    profile_idc: u8 = 0,
    sps_id: u8 = 0,
    chroma_format_idc: u8 = 1,
    bit_depth_luma: u8 = 8,
    bit_depth_chroma: u8 = 8,
    qpprime_y_zero_transform_bypass: bool = false,
    seq_scaling_matrix_present: bool = false,
    scaling_list_4x4: [6][16]u8 = @splat(FLAT_SCALING_4X4),
    scaling_list_8x8: [2][64]u8 = @splat(FLAT_SCALING_8X8),
    log2_max_frame_num: u8 = 4,
    pic_order_cnt_type: u8 = 0,
    log2_max_pic_order_cnt_lsb: u8 = 4,
    delta_pic_order_always_zero_flag: bool = false,
    pic_width_in_mbs: usize = 0,
    pic_height_in_map_units: usize = 0,
    frame_mbs_only_flag: bool = true,
    crop_left: usize = 0,
    crop_right: usize = 0,
    crop_top: usize = 0,
    crop_bottom: usize = 0,

    pub fn mbWidth(self: *const Sps) usize {
        return self.pic_width_in_mbs;
    }

    pub fn mbHeight(self: *const Sps) usize {
        return (2 - @as(usize, @intFromBool(self.frame_mbs_only_flag))) * self.pic_height_in_map_units;
    }

    pub fn codedWidth(self: *const Sps) usize {
        return self.mbWidth() * 16;
    }

    pub fn codedHeight(self: *const Sps) usize {
        return self.mbHeight() * 16;
    }
};

pub const Pps = struct {
    valid: bool = false,
    pps_id: u8 = 0,
    sps_id: u8 = 0,
    entropy_coding_mode_flag: bool = false, // false = CAVLC, true = CABAC
    bottom_field_pic_order_in_frame_present_flag: bool = false,
    num_slice_groups_minus1: u32 = 0,
    num_ref_idx_l0_default_active_minus1: u32 = 0,
    num_ref_idx_l1_default_active_minus1: u32 = 0,
    weighted_pred_flag: bool = false,
    weighted_bipred_idc: u8 = 0,
    pic_init_qp_minus26: i32 = 0,
    pic_init_qs_minus26: i32 = 0,
    chroma_qp_index_offset: i32 = 0,
    second_chroma_qp_index_offset: i32 = 0,
    deblocking_filter_control_present_flag: bool = false,
    constrained_intra_pred_flag: bool = false,
    redundant_pic_cnt_present_flag: bool = false,
    transform_8x8_mode_flag: bool = false,
    pic_scaling_matrix_present: bool = false,
    scaling_list_4x4: [6][16]u8 = @splat(FLAT_SCALING_4X4),
    scaling_list_8x8: [2][64]u8 = @splat(FLAT_SCALING_8X8),
};

pub const ParamSets = struct {
    nal_length_size: u8 = 4,
    sps_list: [32]Sps = @splat(Sps{}),
    pps_list: [256]Pps = @splat(Pps{}),

    pub fn parseAvcc(self: *ParamSets, allocator: std.mem.Allocator, avcc: []const u8) !void {
        if (avcc.len < 7 or avcc[0] != 1) return error.InvalidAvcc;
        self.nal_length_size = (avcc[4] & 0x03) + 1;
        const num_sps: usize = avcc[5] & 0x1F;
        var pos: usize = 6;

        for (0..num_sps) |_| {
            if (pos + 2 > avcc.len) return error.InvalidAvcc;
            const len = std.mem.readInt(u16, avcc[pos..][0..2], .big);
            pos += 2;
            if (len == 0 or pos + len > avcc.len) return error.InvalidAvcc;
            // Skip 1-byte NAL header
            if (len > 1) {
                const sps = try parseSpsEbsp(allocator, avcc[pos + 1 .. pos + len]);
                if (sps.sps_id < 32) self.sps_list[sps.sps_id] = sps;
            }
            pos += len;
        }

        if (pos >= avcc.len) return;
        const num_pps: usize = avcc[pos];
        pos += 1;
        for (0..num_pps) |_| {
            if (pos + 2 > avcc.len) return error.InvalidAvcc;
            const len = std.mem.readInt(u16, avcc[pos..][0..2], .big);
            pos += 2;
            if (len == 0 or pos + len > avcc.len) return error.InvalidAvcc;
            if (len > 1) {
                const pps = try parsePpsEbsp(allocator, avcc[pos + 1 .. pos + len], &self.sps_list);
                self.pps_list[pps.pps_id] = pps;
            }
            pos += len;
        }
    }
};

fn readScalingList(br: *nal.BitReader, comptime size: usize, default_list: *const [size]u8) ![size]u8 {
    var list: [size]u8 = undefined;
    var last_scale: i32 = 8;
    var next_scale: i32 = 8;
    var use_default = false;
    const scan = if (size == 16) &ZIGZAG_4X4 else &ZIGZAG_8X8;

    for (0..size) |j| {
        if (next_scale != 0) {
            const delta_scale = try br.readSe();
            next_scale = @mod(last_scale + delta_scale + 256, 256);
            if (j == 0 and next_scale == 0) {
                use_default = true;
            }
        }
        const val: u8 = @intCast(if (next_scale == 0) last_scale else next_scale);
        list[scan[j]] = val;
        last_scale = val;
    }

    if (use_default) {
        // Default tables are stored in scan order in H.264 Table 7-3/7-4
        for (0..size) |j| {
            list[scan[j]] = default_list[j];
        }
    }
    return list;
}

fn fillDefaultScaling(comptime size: usize, default_list: *const [size]u8) [size]u8 {
    var out: [size]u8 = undefined;
    const scan = if (size == 16) &ZIGZAG_4X4 else &ZIGZAG_8X8;
    for (0..size) |j| {
        out[scan[j]] = default_list[j];
    }
    return out;
}

pub fn parseSpsEbsp(allocator: std.mem.Allocator, ebsp: []const u8) !Sps {
    const rbsp = try nal.rbspFromEbsp(allocator, ebsp);
    defer allocator.free(rbsp);

    var br = nal.BitReader.init(rbsp);
    var sps = Sps{};

    sps.profile_idc = @intCast(try br.readBits(8));
    _ = try br.readBits(8); // constraint_set flags + reserved
    _ = try br.readBits(8); // level_idc
    const sps_id = try br.readUe();
    if (sps_id >= 32) return error.InvalidSps;
    sps.sps_id = @intCast(sps_id);

    const is_high_profile = switch (sps.profile_idc) {
        100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134 => true,
        else => false,
    };

    if (is_high_profile) {
        sps.chroma_format_idc = @intCast(try br.readUe());
        if (sps.chroma_format_idc == 3) {
            _ = try br.readBit(); // separate_colour_plane_flag
        }
        sps.bit_depth_luma = @intCast((try br.readUe()) + 8);
        sps.bit_depth_chroma = @intCast((try br.readUe()) + 8);
        sps.qpprime_y_zero_transform_bypass = (try br.readBit()) != 0;
        sps.seq_scaling_matrix_present = (try br.readBit()) != 0;
        if (sps.seq_scaling_matrix_present) {
            const count: usize = if (sps.chroma_format_idc != 3) 8 else 12;
            for (0..count) |i| {
                const present = (try br.readBit()) != 0;
                if (i < 6) {
                    const def = if (i < 3) &DEFAULT_SCALING_4X4_INTRA else &DEFAULT_SCALING_4X4_INTER;
                    if (present) {
                        sps.scaling_list_4x4[i] = try readScalingList(&br, 16, def);
                    } else {
                        // Fallback rule A (Table 7-2)
                        sps.scaling_list_4x4[i] = switch (i) {
                            0 => fillDefaultScaling(16, &DEFAULT_SCALING_4X4_INTRA),
                            3 => fillDefaultScaling(16, &DEFAULT_SCALING_4X4_INTER),
                            else => sps.scaling_list_4x4[i - 1],
                        };
                    }
                } else {
                    const idx = i - 6;
                    const def = if ((idx & 1) == 0) &DEFAULT_SCALING_8X8_INTRA else &DEFAULT_SCALING_8X8_INTER;
                    if (present) {
                        const list8 = try readScalingList(&br, 64, def);
                        if (idx < 2) sps.scaling_list_8x8[idx] = list8;
                    } else if (idx < 2) {
                        sps.scaling_list_8x8[idx] = if (idx == 0)
                            fillDefaultScaling(64, &DEFAULT_SCALING_8X8_INTRA)
                        else
                            fillDefaultScaling(64, &DEFAULT_SCALING_8X8_INTER);
                    }
                }
            }
        }
    }

    sps.log2_max_frame_num = @intCast((try br.readUe()) + 4);
    sps.pic_order_cnt_type = @intCast(try br.readUe());
    if (sps.pic_order_cnt_type == 0) {
        sps.log2_max_pic_order_cnt_lsb = @intCast((try br.readUe()) + 4);
    } else if (sps.pic_order_cnt_type == 1) {
        sps.delta_pic_order_always_zero_flag = (try br.readBit()) != 0;
        _ = try br.readSe(); // offset_for_non_ref_pic
        _ = try br.readSe(); // offset_for_top_to_bottom_field
        const num_ref = try br.readUe();
        for (0..num_ref) |_| _ = try br.readSe();
    }

    _ = try br.readUe(); // max_num_ref_frames
    _ = try br.readBit(); // gaps_in_frame_num_value_allowed_flag
    sps.pic_width_in_mbs = @intCast((try br.readUe()) + 1);
    sps.pic_height_in_map_units = @intCast((try br.readUe()) + 1);
    sps.frame_mbs_only_flag = (try br.readBit()) != 0;
    if (!sps.frame_mbs_only_flag) {
        _ = try br.readBit(); // mb_adaptive_frame_field_flag
    }
    _ = try br.readBit(); // direct_8x8_inference_flag

    const frame_cropping_flag = (try br.readBit()) != 0;
    if (frame_cropping_flag) {
        const crop_unit_x: usize = if (sps.chroma_format_idc == 0) 1 else 2;
        const crop_unit_y: usize = (if (sps.chroma_format_idc == 1) @as(usize, 2) else 1) *
            (2 - @as(usize, @intFromBool(sps.frame_mbs_only_flag)));
        sps.crop_left = @as(usize, try br.readUe()) * crop_unit_x;
        sps.crop_right = @as(usize, try br.readUe()) * crop_unit_x;
        sps.crop_top = @as(usize, try br.readUe()) * crop_unit_y;
        sps.crop_bottom = @as(usize, try br.readUe()) * crop_unit_y;
    }

    sps.valid = true;
    return sps;
}

pub fn parsePpsEbsp(allocator: std.mem.Allocator, ebsp: []const u8, sps_list: *const [32]Sps) !Pps {
    const rbsp = try nal.rbspFromEbsp(allocator, ebsp);
    defer allocator.free(rbsp);

    var br = nal.BitReader.init(rbsp);
    var pps = Pps{};

    const pps_id = try br.readUe();
    if (pps_id >= 256) return error.InvalidPps;
    pps.pps_id = @intCast(pps_id);

    const sps_id = try br.readUe();
    if (sps_id >= 32) return error.InvalidPps;
    pps.sps_id = @intCast(sps_id);

    const sps = &sps_list[pps.sps_id];
    if (sps.valid) {
        pps.scaling_list_4x4 = sps.scaling_list_4x4;
        pps.scaling_list_8x8 = sps.scaling_list_8x8;
    }

    pps.entropy_coding_mode_flag = (try br.readBit()) != 0;
    pps.bottom_field_pic_order_in_frame_present_flag = (try br.readBit()) != 0;
    pps.num_slice_groups_minus1 = try br.readUe();
    if (pps.num_slice_groups_minus1 > 0) return error.UnsupportedSliceGroups;

    pps.num_ref_idx_l0_default_active_minus1 = try br.readUe();
    pps.num_ref_idx_l1_default_active_minus1 = try br.readUe();
    pps.weighted_pred_flag = (try br.readBit()) != 0;
    pps.weighted_bipred_idc = @intCast(try br.readBits(2));
    pps.pic_init_qp_minus26 = try br.readSe();
    pps.pic_init_qs_minus26 = try br.readSe();
    pps.chroma_qp_index_offset = try br.readSe();
    pps.second_chroma_qp_index_offset = pps.chroma_qp_index_offset;
    pps.deblocking_filter_control_present_flag = (try br.readBit()) != 0;
    pps.constrained_intra_pred_flag = (try br.readBit()) != 0;
    pps.redundant_pic_cnt_present_flag = (try br.readBit()) != 0;

    if (br.moreRbspData()) {
        pps.transform_8x8_mode_flag = (try br.readBit()) != 0;
        pps.pic_scaling_matrix_present = (try br.readBit()) != 0;
        if (pps.pic_scaling_matrix_present) {
            const count: usize = 6 + (if (pps.transform_8x8_mode_flag) @as(usize, 2) else 0);
            for (0..count) |i| {
                const present = (try br.readBit()) != 0;
                if (i < 6) {
                    const def = if (i < 3) &DEFAULT_SCALING_4X4_INTRA else &DEFAULT_SCALING_4X4_INTER;
                    if (present) {
                        pps.scaling_list_4x4[i] = try readScalingList(&br, 16, def);
                    } else if (sps.valid and sps.seq_scaling_matrix_present) {
                        // Fallback rule B
                        pps.scaling_list_4x4[i] = switch (i) {
                            0 => sps.scaling_list_4x4[0],
                            3 => sps.scaling_list_4x4[3],
                            else => pps.scaling_list_4x4[i - 1],
                        };
                    } else {
                        // Fallback rule A
                        pps.scaling_list_4x4[i] = switch (i) {
                            0 => fillDefaultScaling(16, &DEFAULT_SCALING_4X4_INTRA),
                            3 => fillDefaultScaling(16, &DEFAULT_SCALING_4X4_INTER),
                            else => pps.scaling_list_4x4[i - 1],
                        };
                    }
                } else {
                    const idx = i - 6;
                    const def = if (idx == 0) &DEFAULT_SCALING_8X8_INTRA else &DEFAULT_SCALING_8X8_INTER;
                    if (present) {
                        pps.scaling_list_8x8[idx] = try readScalingList(&br, 64, def);
                    } else if (sps.valid and sps.seq_scaling_matrix_present) {
                        pps.scaling_list_8x8[idx] = sps.scaling_list_8x8[idx];
                    } else {
                        pps.scaling_list_8x8[idx] = fillDefaultScaling(64, def);
                    }
                }
            }
        }
        pps.second_chroma_qp_index_offset = try br.readSe();
    }

    pps.valid = true;
    return pps;
}
