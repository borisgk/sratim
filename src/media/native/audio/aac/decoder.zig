const std = @import("std");
const tables = @import("tables.zig");
const huffman = @import("huffman.zig");
const mdct = @import("../mdct.zig");
const dsp = @import("../dsp.zig");
const bit_reader = @import("../bit_reader.zig");

pub const config = @import("config.zig");
pub const tns_mod = @import("tns.zig");

pub const BitReader = bit_reader.BitReader;
pub const AudioSpecificConfig = config.AudioSpecificConfig;
pub const parseAudioSpecificConfig = config.parseAudioSpecificConfig;
pub const IcsInfo = tns_mod.IcsInfo;
pub const TnsData = tns_mod.TnsData;

pub const AacDecoder = struct {
    sample_rate: u32 = 48000,
    sample_rate_idx: u4 = 3,
    channels: u32 = 6,
    sbr_present: bool = false,
    ext_sample_rate: ?u32 = null,

    // Overlap-add delay buffers for up to 8 channels (7.1):
    // 0: Left, 1: Right, 2: Center, 3: LFE, 4: Ls, 5: Rs, 6: Lb/Cs, 7: Rb
    delay: [8][1024]f32 = @splat(@splat(0.0)),
    last_ch_pcm: [8][1024]f32 = @splat(@splat(0.0)),
    prev_window_shape: [8]u1 = @splat(0),
    seed: u32 = 0x31415926,
    lcg_state: u32 = 0x38181449,
    frame_count: usize = 0,
    trace_first_error: bool = true, // enable bit-trace for the first failing frame

    pub fn init() AacDecoder {
        return .{};
    }

    pub fn setSampleRate(self: *AacDecoder, rate: u32) void {
        self.sample_rate = rate;
        self.sample_rate_idx = tables.getSampleRateIndex(rate);
    }

    pub fn configureFromAudioSpecificConfig(self: *AacDecoder, bytes: []const u8) !void {
        const cfg = try parseAudioSpecificConfig(bytes);
        self.sample_rate = cfg.sample_rate;
        self.sample_rate_idx = cfg.sample_rate_idx;
        if (cfg.channel_configuration > 0) {
            self.channels = cfg.channel_configuration;
        }
        self.sbr_present = cfg.sbr_present;
        self.ext_sample_rate = cfg.ext_sample_rate;
    }

    pub fn reset(self: *AacDecoder) void {
        for (&self.delay) |*ch_delay| @memset(ch_delay, 0.0);
        @memset(&self.prev_window_shape, 0);
    }

    /// Decodes a single AAC-LC raw data block (or ADTS frame) into 1024 stereo interleaved float PCM samples.
    /// out_stereo_pcm must have capacity for at least 2048 f32 samples.
    /// Returns 1024 on success.
    pub fn decodeFrame(self: *AacDecoder, bytes: []const u8, out_stereo_pcm: []f32) !usize {
        if (bytes.len == 0) return error.InputBufferTooSmall;
        if (out_stereo_pcm.len < 2048) return error.OutputBufferTooSmall;

        self.frame_count += 1;
        self.sample_rate_idx = tables.getSampleRateIndex(self.sample_rate);

        var raw_bytes = bytes;
        // Check if prefixed by ADTS syncword (0xFFF)
        if (raw_bytes.len >= 7 and raw_bytes[0] == 0xFF and (raw_bytes[1] & 0xF0) == 0xF0) {
            const protection_absent = raw_bytes[1] & 1;
            const header_size: usize = if (protection_absent == 1) 7 else 9;
            if (raw_bytes.len < header_size) return error.InputBufferTooSmall;
            const sf_idx: u4 = @intCast((raw_bytes[2] >> 2) & 0x0F);
            if (sf_idx < tables.FREQ_INDICES.len) {
                self.sample_rate_idx = sf_idx;
                self.sample_rate = tables.FREQ_INDICES[sf_idx];
            }
            const ch_cfg: u16 = ((@as(u16, raw_bytes[2] & 0x01)) << 2) | (raw_bytes[3] >> 6);
            if (ch_cfg > 0) {
                self.channels = if (ch_cfg == 7) 8 else ch_cfg;
            }
            const frame_len = (@as(usize, raw_bytes[3] & 0x03) << 11) | (@as(usize, raw_bytes[4]) << 3) | (@as(usize, raw_bytes[5] >> 5));
            if (frame_len < header_size) return error.InvalidAdtsFrameLength;
            const actual_len = @min(frame_len, raw_bytes.len);
            if (actual_len < header_size) return error.InputBufferTooSmall;
            raw_bytes = raw_bytes[header_size..actual_len];
        }

        var reader = BitReader.init(raw_bytes);

        // Buffers for up to 8 channels (1024 time samples each)
        // 0: Left, 1: Right, 2: Center, 3: LFE, 4: Ls, 5: Rs, 6: Lb/Cs, 7: Rb
        var ch_pcm: [8][1024]f32 = @splat(@splat(0.0));
        var has_ch: [8]bool = @splat(false);

        var sce_count: usize = 0;
        var cpe_count: usize = 0;

        while (reader.bitsLeft() >= 3) {
            const elem_type = reader.readBits(u3, 3) catch |err| {
                if (err == error.EndOfBitstream and (has_ch[0] or has_ch[2])) break;
                return err;
            };

            if (elem_type == 7) {
                break; // ID_END terminates raw_data_block
            }

            const tag: u4 = if (elem_type != 6) reader.readBits(u4, 4) catch |err| {
                if (err == error.EndOfBitstream and (has_ch[0] or has_ch[2])) break;
                return err;
            } else 0;
            _ = tag;
            switch (elem_type) {
                0 => { // ID_SCE (Single Channel Element)
                    // Collision-free slot mapping for 1ch, 3ch, 4ch, 5ch, 5.1, and 7.1 (AUD-13)
                    const ch_idx: usize = if (self.channels <= 1)
                        0
                    else if (sce_count == 0)
                        2
                    else if (sce_count == 1)
                        6
                    else
                        7;
                    self.decodeChannel(&reader, &ch_pcm[ch_idx], ch_idx) catch |err| {
                        if (err == error.EndOfBitstream and (has_ch[0] or has_ch[2])) break;
                        return err;
                    };
                    has_ch[ch_idx] = true;
                    sce_count += 1;
                },
                1 => { // ID_CPE (Channel Pair Element)
                    const ch_l: usize = switch (cpe_count) {
                        0 => 0,
                        1 => 4,
                        else => 6,
                    };
                    const ch_r: usize = switch (cpe_count) {
                        0 => 1,
                        1 => 5,
                        else => 7,
                    };
                    self.decodeCpe(&reader, &ch_pcm[ch_l], &ch_pcm[ch_r], ch_l, ch_r) catch |err| {
                        if (err == error.EndOfBitstream and (has_ch[0] or has_ch[2])) break;
                        return err;
                    };
                    has_ch[ch_l] = true;
                    has_ch[ch_r] = true;
                    cpe_count += 1;
                },
                2 => { // ID_CCE (Coupling Channel Element - ISO/IEC 14496-3 Table 4.8)
                    // Note: `element_instance_tag` (4 bits) was already consumed above as `tag`.
                    self.skipCouplingChannelElement(&reader) catch |err| {
                        if (err == error.EndOfBitstream and (has_ch[0] or has_ch[2])) break;
                        return err;
                    };
                },
                3 => { // ID_LFE (Low Frequency Enhancement Element - ISO/IEC 14496-3 Table 4.9)
                    const ch_lfe: usize = 3;
                    self.decodeChannel(&reader, &ch_pcm[ch_lfe], ch_lfe) catch |err| {
                        if (err == error.EndOfBitstream and (has_ch[0] or has_ch[2])) break;
                        return err;
                    };
                    has_ch[ch_lfe] = true;
                },
                4 => { // ID_DSE (Data Stream Element - ISO/IEC 14496-3 Table 4.10)
                    const data_byte_align_flag = try reader.readBit();
                    var count = try reader.readBits(usize, 8);
                    if (count == 255) count += try reader.readBits(usize, 8);
                    if (data_byte_align_flag == 1) {
                        reader.byteAlign();
                    }
                    try reader.skipBits(count * 8);
                },
                5 => { // ID_PCE (Program Config Element - ISO/IEC 14496-3 Table 4.2)
                    _ = try reader.readBits(u2, 2); // object_type
                    _ = try reader.readBits(u4, 4); // sampling_frequency_index
                    const num_front = try reader.readBits(usize, 4);
                    const num_side = try reader.readBits(usize, 4);
                    const num_back = try reader.readBits(usize, 4);
                    const num_lfe = try reader.readBits(usize, 2);
                    const num_assoc = try reader.readBits(usize, 3);
                    const num_cc = try reader.readBits(usize, 4);

                    if ((try reader.readBit()) == 1) _ = try reader.readBits(u4, 4); // mono_mixdown
                    if ((try reader.readBit()) == 1) _ = try reader.readBits(u4, 4); // stereo_mixdown
                    if ((try reader.readBit()) == 1) { // matrix_mixdown
                        _ = try reader.readBits(u2, 2);
                        _ = try reader.readBit();
                    }

                    for (0..num_front) |_| {
                        _ = try reader.readBit(); // is_cpe
                        _ = try reader.readBits(u4, 4); // tag
                    }
                    for (0..num_side) |_| {
                        _ = try reader.readBit();
                        _ = try reader.readBits(u4, 4);
                    }
                    for (0..num_back) |_| {
                        _ = try reader.readBit();
                        _ = try reader.readBits(u4, 4);
                    }
                    for (0..num_lfe) |_| {
                        _ = try reader.readBits(u4, 4);
                    }
                    for (0..num_assoc) |_| {
                        _ = try reader.readBits(u4, 4);
                    }
                    for (0..num_cc) |_| {
                        _ = try reader.readBit(); // is_ind_sw
                        _ = try reader.readBits(u4, 4);
                    }
                    reader.byteAlign();
                    const comment_len = try reader.readBits(usize, 8);
                    try reader.skipBits(comment_len * 8);
                },
                6 => { // ID_FIL (Fill Element - ISO/IEC 14496-3 Table 4.11)
                    var count = try reader.readBits(usize, 4);
                    if (count == 15) {
                        const ext = try reader.readBits(usize, 8);
                        if (ext > 0) {
                            count += ext - 1;
                        } else {
                            count = 14;
                        }
                    }
                    try reader.skipBits(count * 8);
                },
                else => {
                    break;
                },
            }
        }

        // Downmixing / Mapping into Stereo Interleaved Float PCM (normalized to [-1.0, 1.0])
        const INV_PCM_SCALE: f32 = 1.0 / 65536.0;
        self.last_ch_pcm = ch_pcm;

        if (self.channels >= 3 and (has_ch[0] or has_ch[2])) {
            // Multichannel (3ch/4ch/5ch/5.1/7.1) Downmixing to Stereo (ITU-R BS.775 / FFmpeg SWR normalization)
            const has_back_pair = has_ch[6] and has_ch[7];
            const has_cs = has_ch[6] and !has_ch[7];
            const NORM_51: f32 = 1.0 / (1.0 + 2.0 * tables.LEVEL_3DB);
            const scale = INV_PCM_SCALE * NORM_51;
            const v_scale: @Vector(8, f32) = @splat(scale);
            const v_3db: @Vector(8, f32) = @splat(tables.LEVEL_3DB);
            var s: usize = 0;
            while (s < 1024) : (s += 8) {
                const l: @Vector(8, f32) = ch_pcm[0][s..][0..8].*;
                const r: @Vector(8, f32) = ch_pcm[1][s..][0..8].*;
                const c: @Vector(8, f32) = ch_pcm[2][s..][0..8].*;
                var ls: @Vector(8, f32) = ch_pcm[4][s..][0..8].*;
                var rs: @Vector(8, f32) = ch_pcm[5][s..][0..8].*;
                if (has_back_pair) {
                    ls += ch_pcm[6][s..][0..8].*;
                    rs += ch_pcm[7][s..][0..8].*;
                } else if (has_cs) {
                    const cs: @Vector(8, f32) = ch_pcm[6][s..][0..8].*;
                    ls += cs;
                    rs += cs;
                }
                const l_out = dsp.mulAdd(@Vector(8, f32), c + ls, v_3db, l) * v_scale;
                const r_out = dsp.mulAdd(@Vector(8, f32), c + rs, v_3db, r) * v_scale;
                out_stereo_pcm[s * 2 ..][0..16].* = @shuffle(
                    f32,
                    l_out,
                    r_out,
                    [16]i32{ 0, -1, 1, -2, 2, -3, 3, -4, 4, -5, 5, -6, 6, -7, 7, -8 },
                );
            }
        } else if (has_ch[0] and has_ch[1]) {
            // Stereo
            const v_scale: @Vector(8, f32) = @splat(INV_PCM_SCALE);
            var s: usize = 0;
            while (s < 1024) : (s += 8) {
                const l = @as(@Vector(8, f32), ch_pcm[0][s..][0..8].*) * v_scale;
                const r = @as(@Vector(8, f32), ch_pcm[1][s..][0..8].*) * v_scale;
                out_stereo_pcm[s * 2 ..][0..16].* = @shuffle(
                    f32,
                    l,
                    r,
                    [16]i32{ 0, -1, 1, -2, 2, -3, 3, -4, 4, -5, 5, -6, 6, -7, 7, -8 },
                );
            }
        } else if (has_ch[0]) {
            // Mono
            const v_scale: @Vector(8, f32) = @splat(INV_PCM_SCALE);
            var s: usize = 0;
            while (s < 1024) : (s += 8) {
                const m = @as(@Vector(8, f32), ch_pcm[0][s..][0..8].*) * v_scale;
                out_stereo_pcm[s * 2 ..][0..16].* = @shuffle(
                    f32,
                    m,
                    m,
                    [16]i32{ 0, -1, 1, -2, 2, -3, 3, -4, 4, -5, 5, -6, 6, -7, 7, -8 },
                );
            }
        } else {
            // Zero fill
            @memset(out_stereo_pcm[0..2048], 0.0);
        }

        return 1024;
    }

    fn decodeIcsInfo(reader: *BitReader, ics: *IcsInfo) !void {
        _ = try reader.readBit(); // ics_reserved_bit
        ics.window_sequence = try reader.readBits(u2, 2);
        ics.window_shape = try reader.readBit();

        if (ics.window_sequence == 2) { // EIGHT_SHORT_SEQUENCE
            ics.max_sfb = try reader.readBits(usize, 4);
            const grouping = try reader.readBits(u7, 7);
            ics.num_windows = 8;
            ics.num_window_groups = 1;
            ics.group_len[0] = 1;
            for (0..7) |i| {
                const bit = (grouping >> @intCast(6 - i)) & 1;
                if (bit == 1) {
                    ics.group_len[ics.num_window_groups - 1] += 1;
                } else {
                    ics.num_window_groups += 1;
                    ics.group_len[ics.num_window_groups - 1] = 1;
                }
            }
        } else {
            ics.max_sfb = try reader.readBits(usize, 6);
            const predictor_data_present = (try reader.readBit()) == 1;
            if (predictor_data_present) {
                return error.PredictorNotSupportedInAacLc;
            }
            ics.num_windows = 1;
            ics.num_window_groups = 1;
            ics.group_len[0] = 1;
        }
    }

    /// Parses and skips an ISO/IEC 14496-3 Table 4.8 `coupling_channel_element` payload
    /// (after the 4-bit `element_instance_tag` has already been read) so subsequent elements stay bit-aligned.
    fn skipCouplingChannelElement(self: *AacDecoder, reader: *BitReader) !void {
        const ind_sw_cce_flag = try reader.readBit();
        const num_coupled_elements = try reader.readBits(usize, 3);
        var num_gain_element_lists: usize = 0;

        for (0..num_coupled_elements + 1) |_| {
            num_gain_element_lists += 1;
            const cc_target_is_cpe = try reader.readBit();
            _ = try reader.readBits(u4, 4); // cc_target_tag_select
            if (cc_target_is_cpe == 1) {
                const cc_l = try reader.readBit();
                const cc_r = try reader.readBit();
                if (cc_l == 1 and cc_r == 1) {
                    num_gain_element_lists += 1;
                }
            }
        }

        _ = try reader.readBit(); // cc_domain
        _ = try reader.readBit(); // gain_element_sign
        _ = try reader.readBits(u2, 2); // gain_element_scale

        // Decode coupling channel's individual_channel_stream(0)
        var ics = IcsInfo{};
        const global_gain = try reader.readBits(u8, 8);
        try decodeIcsInfo(reader, &ics);

        var cce_spec: [1024]f32 = @splat(0.0);
        var cce_cb: [8][64]u4 = @splat(@splat(0));
        try self.decodeIcsPayload(reader, &ics, global_gain, &cce_spec, null, &cce_cb, null);

        // Consume gain element lists (c = 1 .. num_gain_element_lists - 1)
        for (1..num_gain_element_lists) |_| {
            const cge: u1 = if (ind_sw_cce_flag == 1) 1 else try reader.readBit();
            if (cge == 1) {
                _ = try huffman.decodeSymbol(reader, &huffman.SF_TRIE); // common_gain_element
            } else {
                for (0..ics.num_window_groups) |g| {
                    for (0..ics.max_sfb) |sfb| {
                        if (cce_cb[g][sfb] != 0) {
                            _ = try huffman.decodeSymbol(reader, &huffman.SF_TRIE); // dpcm_gain_element
                        }
                    }
                }
            }
        }
    }

    fn decodeChannel(self: *AacDecoder, reader: *BitReader, out_pcm: *[1024]f32, ch_idx: usize) !void {
        var ics = IcsInfo{};
        const global_gain = try reader.readBits(u8, 8);
        try decodeIcsInfo(reader, &ics);

        var spectrum: [1024]f32 = @splat(0.0);
        var tns = TnsData{};
        try self.decodeIcsPayload(reader, &ics, global_gain, &spectrum, &tns, null, null);
        self.applyTns(&spectrum, &ics, &tns);

        self.applyImdctAndWindow(&ics, &spectrum, out_pcm, ch_idx);
    }

    fn decodeCpe(
        self: *AacDecoder,
        reader: *BitReader,
        out_l: *[1024]f32,
        out_r: *[1024]f32,
        ch_l: usize,
        ch_r: usize,
    ) !void {
        const common_window = (try reader.readBit()) == 1;
        var ics_l = IcsInfo{};
        var ics_r = IcsInfo{};

        var ms_mask: [8][64]bool = @splat(@splat(false));

        if (common_window) {
            try decodeIcsInfo(reader, &ics_l);
            ics_r = ics_l;

            const ms_mask_present = try reader.readBits(u2, 2);
            if (ms_mask_present == 1) {
                for (0..ics_l.num_window_groups) |g| {
                    for (0..ics_l.max_sfb) |sfb| {
                        ms_mask[g][sfb] = (try reader.readBit()) == 1;
                    }
                }
            } else if (ms_mask_present == 2) {
                for (0..ics_l.num_window_groups) |g| {
                    for (0..ics_l.max_sfb) |sfb| {
                        ms_mask[g][sfb] = true;
                    }
                }
            }
        }

        const global_gain_l = try reader.readBits(u8, 8);
        if (!common_window) {
            try decodeIcsInfo(reader, &ics_l);
        }
        var spec_l: [1024]f32 = @splat(0.0);
        var tns_l = TnsData{};
        try self.decodeIcsPayload(reader, &ics_l, global_gain_l, &spec_l, &tns_l, null, null);

        const global_gain_r = try reader.readBits(u8, 8);
        if (!common_window) {
            try decodeIcsInfo(reader, &ics_r);
        }
        var spec_r: [1024]f32 = @splat(0.0);
        var tns_r = TnsData{};
        var sfb_cb_r: [8][64]u4 = undefined;
        var sfb_sf_r: [8][64]i32 = undefined;
        try self.decodeIcsPayload(reader, &ics_r, global_gain_r, &spec_r, &tns_r, &sfb_cb_r, &sfb_sf_r);

        // Apply Mid/Side (M/S) stereo and Intensity Stereo if common window
        if (common_window) {
            const swb_offset = if (ics_l.window_sequence == 2) tables.SWB_OFFSETS_128[self.sample_rate_idx] else tables.SWB_OFFSETS_1024[self.sample_rate_idx];
            const win_len: usize = 1024 / ics_l.num_windows;
            var g_win_start: usize = 0;
            for (0..ics_l.num_window_groups) |g| {
                for (0..ics_l.max_sfb) |sfb| {
                    if (sfb + 1 >= swb_offset.len) continue;
                    const cb_r = sfb_cb_r[g][sfb];
                    const invert: f32 = if (cb_r == 14) -1.0 else 1.0;
                    const ms_invert: f32 = if (ms_mask[g][sfb]) -1.0 else 1.0;
                    const is_scale = @exp2(-@as(f32, @floatFromInt(sfb_sf_r[g][sfb])) * 0.25) * invert * ms_invert;

                    for (0..ics_l.group_len[g]) |w| {
                        const w_idx = g_win_start + w;
                        const w_base = w_idx * win_len;
                        const start = w_base + swb_offset[sfb];
                        const end = w_base + swb_offset[sfb + 1];

                        if (cb_r == 14 or cb_r == 15) {
                            // Intensity Stereo (SWB offsets are multiples of 4)
                            const v_is_scale: @Vector(4, f32) = @splat(is_scale);
                            var k: usize = start;
                            while (k < end) : (k += 4) {
                                const vl: @Vector(4, f32) = spec_l[k..][0..4].*;
                                spec_r[k..][0..4].* = vl * v_is_scale;
                            }
                        } else if (ms_mask[g][sfb] and cb_r != 13) {
                            // Mid/Side (M/S) stereo (skip PNS bands; SWB offsets are multiples of 4)
                            var k: usize = start;
                            while (k < end) : (k += 4) {
                                const vm: @Vector(4, f32) = spec_l[k..][0..4].*;
                                const vs: @Vector(4, f32) = spec_r[k..][0..4].*;
                                spec_l[k..][0..4].* = vm + vs;
                                spec_r[k..][0..4].* = vm - vs;
                            }
                        }
                    }
                }
                g_win_start += ics_l.group_len[g];
            }
        }

        self.applyTns(&spec_l, &ics_l, &tns_l);
        self.applyTns(&spec_r, &ics_r, &tns_r);

        self.applyImdctAndWindow(&ics_l, &spec_l, out_l, ch_l);
        self.applyImdctAndWindow(&ics_r, &spec_r, out_r, ch_r);
    }

    fn decodeIcsPayload(
        self: *AacDecoder,
        reader: *BitReader,
        ics: *IcsInfo,
        global_gain: u8,
        spectrum: *[1024]f32,
        out_tns: ?*TnsData,
        out_cb: ?*[8][64]u4,
        out_sf: ?*[8][64]i32,
    ) !void {
        var sfb_cb: [8][64]u4 = @splat(@splat(0));
        var sfb_sf: [8][64]i32 = @splat(@splat(0));

        const bits_len: usize = if (ics.window_sequence == 2) 3 else 5;
        const max_incr: usize = (@as(usize, 1) << @as(u5, @intCast(bits_len))) - 1;

        // 1. Section data
        for (0..ics.num_window_groups) |g| {
            var k: usize = 0;
            while (k < ics.max_sfb) {
                const sect_cb = try reader.readBits(u4, 4);
                if (sect_cb == 12) return error.ReservedCodebook;
                var sect_len: usize = 0;
                while (true) {
                    const incr = try reader.readBits(usize, bits_len);
                    sect_len += incr;
                    if (incr != max_incr) break;
                }
                if (sect_len == 0) return error.InvalidSectionLength;
                const end_k = @min(ics.max_sfb, k + sect_len);
                while (k < end_k) : (k += 1) {
                    sfb_cb[g][k] = sect_cb;
                }
            }
        }

        // 2. Scale factor data (ISO/IEC 14496-3 Section 4.5.2.3.2)
        var sf: i32 = global_gain;
        var is_pos: i32 = 0;
        var noise_nrg: i32 = @as(i32, global_gain) - 90;
        var noise_pcm_flag: bool = true;

        for (0..ics.num_window_groups) |g| {
            for (0..ics.max_sfb) |sfb| {
                const cb = sfb_cb[g][sfb];
                if (cb == 0) {
                    sfb_sf[g][sfb] = 0;
                } else if (cb == 14 or cb == 15) {
                    // Intensity stereo position (clamped to prevent Inf/NaN delay poisoning, AUD-12)
                    const sym = try huffman.decodeSymbol(reader, &huffman.SF_TRIE);
                    is_pos = std.math.clamp(is_pos + (@as(i32, @intCast(sym)) - 60), -128, 128);
                    sfb_sf[g][sfb] = is_pos;
                } else if (cb == 13) {
                    // PNS noise energy
                    if (noise_pcm_flag) {
                        noise_pcm_flag = false;
                        const pcm_bits = try reader.readBits(usize, 9);
                        noise_nrg = (@as(i32, global_gain) - 90 - 256) + @as(i32, @intCast(pcm_bits));
                    } else {
                        const sym = try huffman.decodeSymbol(reader, &huffman.SF_TRIE);
                        noise_nrg += @as(i32, @intCast(sym)) - 60;
                    }
                    noise_nrg = std.math.clamp(noise_nrg, -256, 255);
                    sfb_sf[g][sfb] = noise_nrg;
                } else {
                    // Normal scale factor (cb 1..11; ISO/IEC 14496-3 range 0..255, AUD-12)
                    const sym = try huffman.decodeSymbol(reader, &huffman.SF_TRIE);
                    sf = std.math.clamp(sf + (@as(i32, @intCast(sym)) - 60), 0, 255);
                    sfb_sf[g][sfb] = sf;
                }
            }
        }

        if (out_cb) |c| c.* = sfb_cb;
        if (out_sf) |s| s.* = sfb_sf;

        // 3. Pulse data (ISO/IEC 14496-3 Table 4.50)
        const pulse_present = (try reader.readBit()) == 1;
        if (pulse_present) {
            if (ics.window_sequence == 2) {
                return error.PulseNotAllowedInEightShortSequence;
            }
            const number_pulse = try reader.readBits(usize, 2);
            _ = try reader.readBits(usize, 6); // pulse_start_sfb
            for (0..number_pulse + 1) |_| {
                _ = try reader.readBits(u5, 5); // pulse_offset
                _ = try reader.readBits(u4, 4); // pulse_amp
            }
        }

        var dummy_tns = TnsData{};
        const tns_target = out_tns orelse &dummy_tns;
        try parseTnsData(reader, ics, tns_target);

        // 5. Gain control data present flag (1 bit in individual_channel_stream; SSR only, ignored in AAC-LC)
        _ = try reader.readBit();

        // 6. Spectral data decoding & Dequantization (ISO/IEC 14496-3 Table 4.56)
        const swb_offset = if (ics.window_sequence == 2) tables.SWB_OFFSETS_128[self.sample_rate_idx] else tables.SWB_OFFSETS_1024[self.sample_rate_idx];
        const win_len: usize = 1024 / ics.num_windows;
        var g_win_start: usize = 0;
        var q_buf: [1024]i32 = @splat(0);

        for (0..ics.num_window_groups) |g| {
            for (0..ics.max_sfb) |sfb| {
                if (sfb + 1 >= swb_offset.len) break;
                const cb = sfb_cb[g][sfb];
                const start = swb_offset[sfb];
                const end = swb_offset[sfb + 1];
                const len = end - start;

                for (0..ics.group_len[g]) |w| {
                    const w_idx = g_win_start + w;
                    const w_base = w_idx * win_len;

                    if (cb > 0 and cb <= 11) {
                        _ = try huffman.decodeSpectralBins(reader, cb, q_buf[0..len]);
                        const cur_sf = sfb_sf[g][sfb];
                        const sf_scale = if (cur_sf >= 0 and cur_sf < 256)
                            tables.SF_DEQUANT_TAB[@intCast(cur_sf)]
                        else
                            @exp2(@as(f32, @floatFromInt(cur_sf - 100)) * 0.25);
                        const v_sf_scale: @Vector(4, f32) = @splat(sf_scale);

                        var i: usize = 0;
                        while (i < len) : (i += 4) {
                            const q_vec: @Vector(4, i32) = q_buf[i..][0..4].*;
                            const abs_vec: @Vector(4, u32) = @abs(q_vec);
                            const clamped_abs = @min(abs_vec, @as(@Vector(4, u32), @splat(8191)));
                            const v43 = @Vector(4, f32){
                                tables.POW43[clamped_abs[0]],
                                tables.POW43[clamped_abs[1]],
                                tables.POW43[clamped_abs[2]],
                                tables.POW43[clamped_abs[3]],
                            };
                            const is_neg = q_vec < @as(@Vector(4, i32), @splat(0));
                            const signed_v = @select(f32, is_neg, -v43, v43);
                            spectrum[w_base + start + i ..][0..4].* = signed_v * v_sf_scale;
                        }
                    } else if (cb == 13) {
                        // Perceptual Noise Substitution (PNS) - zeroed to prevent amplitude distortion
                        @memset(spectrum[w_base + start .. w_base + end], 0.0);
                    } else {
                        @memset(spectrum[w_base + start .. w_base + end], 0.0);
                    }
                }
            }
            g_win_start += ics.group_len[g];
        }
    }

    fn applyTns(self: *const AacDecoder, spectrum: *[1024]f32, ics: *const IcsInfo, tns_data: *const TnsData) void {
        tns_mod.applyTns(spectrum, ics, tns_data, self.sample_rate_idx);
    }

    fn parseTnsData(reader: *BitReader, ics: *const IcsInfo, tns_data: *TnsData) !void {
        try tns_mod.parseTnsData(reader, ics, tns_data);
    }

    /// Synthesis windowing and IMDCT per ISO/IEC 14496-3 Subclause 4.5.2.8.2.
    fn applyImdctAndWindow(
        self: *AacDecoder,
        ics: *IcsInfo,
        spectrum: *const [1024]f32,
        out_pcm: *[1024]f32,
        ch: usize,
    ) void {
        const win_prev_long = if (self.prev_window_shape[ch] == 1) &tables.KBD_WINDOW_2048 else &tables.SINE_WINDOW_2048;
        const win_curr_long = if (ics.window_shape == 1) &tables.KBD_WINDOW_2048 else &tables.SINE_WINDOW_2048;
        const win_prev_short = if (self.prev_window_shape[ch] == 1) &tables.KBD_WINDOW_256 else &tables.SINE_WINDOW_256;
        const win_curr_short = if (ics.window_shape == 1) &tables.KBD_WINDOW_256 else &tables.SINE_WINDOW_256;



        switch (ics.window_sequence) {
            0 => { // ONLY_LONG_SEQUENCE
                var time_2048: [2048]f32 = undefined;
                mdct.MdctEngine.imdct(1024, spectrum, &time_2048);

                var i: usize = 0;
                while (i < 1024) : (i += 8) {
                    const t0: @Vector(8, f32) = time_2048[i..][0..8].*;
                    const w0: @Vector(8, f32) = win_prev_long[i..][0..8].*;
                    const d0: @Vector(8, f32) = self.delay[ch][i..][0..8].*;
                    out_pcm[i..][0..8].* = dsp.mulAdd(@Vector(8, f32), t0, w0, d0);

                    const t1: @Vector(8, f32) = time_2048[1024 + i ..][0..8].*;
                    const w1: @Vector(8, f32) = win_curr_long[1024 + i ..][0..8].*;
                    self.delay[ch][i..][0..8].* = t1 * w1;
                }
            },
            1 => { // LONG_START_SEQUENCE
                var time_2048: [2048]f32 = undefined;
                mdct.MdctEngine.imdct(1024, spectrum, &time_2048);

                // Left half (0..1024): long window + overlap-add
                var i: usize = 0;
                while (i < 1024) : (i += 8) {
                    const t0: @Vector(8, f32) = time_2048[i..][0..8].*;
                    const w0: @Vector(8, f32) = win_prev_long[i..][0..8].*;
                    const d0: @Vector(8, f32) = self.delay[ch][i..][0..8].*;
                    out_pcm[i..][0..8].* = dsp.mulAdd(@Vector(8, f32), t0, w0, d0);
                }
                // Right half (1024..2048): 448 ones, 128 short window (falling half), 448 zeros
                @memcpy(self.delay[ch][0..448], time_2048[1024..1472]);
                i = 0;
                while (i < 128) : (i += 8) {
                    const t1: @Vector(8, f32) = time_2048[1472 + i ..][0..8].*;
                    const w1: @Vector(8, f32) = win_curr_short[128 + i ..][0..8].*;
                    self.delay[ch][448 + i ..][0..8].* = t1 * w1;
                }
                @memset(self.delay[ch][576..1024], 0.0);
            },
            2 => { // EIGHT_SHORT_SEQUENCE
                var short_buf: [2048]f32 = @splat(0.0);

                for (0..8) |w| {
                    var time_256: [256]f32 = undefined;
                    mdct.MdctEngine.imdct(128, spectrum[w * 128 .. (w + 1) * 128], &time_256);
                    const win_left = if (w == 0) win_prev_short else win_curr_short;
                    const offset = 448 + w * 128;

                    var i: usize = 0;
                    while (i < 128) : (i += 8) {
                        const tl: @Vector(8, f32) = time_256[i..][0..8].*;
                        const wl: @Vector(8, f32) = win_left[i..][0..8].*;
                        const sl: @Vector(8, f32) = short_buf[offset + i ..][0..8].*;
                        short_buf[offset + i ..][0..8].* = dsp.mulAdd(@Vector(8, f32), tl, wl, sl);

                        const tr: @Vector(8, f32) = time_256[128 + i ..][0..8].*;
                        const wr: @Vector(8, f32) = win_curr_short[128 + i ..][0..8].*;
                        const sr: @Vector(8, f32) = short_buf[offset + 128 + i ..][0..8].*;
                        short_buf[offset + 128 + i ..][0..8].* = dsp.mulAdd(@Vector(8, f32), tr, wr, sr);
                    }
                }

                var i: usize = 0;
                while (i < 1024) : (i += 8) {
                    const d0: @Vector(8, f32) = self.delay[ch][i..][0..8].*;
                    const s0: @Vector(8, f32) = short_buf[i..][0..8].*;
                    out_pcm[i..][0..8].* = d0 + s0;
                    self.delay[ch][i..][0..8].* = short_buf[1024 + i ..][0..8].*;
                }
            },
            3 => { // LONG_STOP_SEQUENCE
                var time_2048: [2048]f32 = undefined;
                mdct.MdctEngine.imdct(1024, spectrum, &time_2048);

                // Left half (0..1024): 448 zeros, 128 short window (rising half), 448 ones
                @memcpy(out_pcm[0..448], self.delay[ch][0..448]);
                var i: usize = 0;
                while (i < 128) : (i += 8) {
                    const t0: @Vector(8, f32) = time_2048[448 + i ..][0..8].*;
                    const w0: @Vector(8, f32) = win_prev_short[i..][0..8].*;
                    const d0: @Vector(8, f32) = self.delay[ch][448 + i ..][0..8].*;
                    out_pcm[448 + i ..][0..8].* = dsp.mulAdd(@Vector(8, f32), t0, w0, d0);
                }
                i = 576;
                while (i < 1024) : (i += 8) {
                    const t0: @Vector(8, f32) = time_2048[i..][0..8].*;
                    const d0: @Vector(8, f32) = self.delay[ch][i..][0..8].*;
                    out_pcm[i..][0..8].* = d0 + t0;
                }
                // Right half (1024..2048): long window
                i = 0;
                while (i < 1024) : (i += 8) {
                    const t1: @Vector(8, f32) = time_2048[1024 + i ..][0..8].*;
                    const w1: @Vector(8, f32) = win_curr_long[1024 + i ..][0..8].*;
                    self.delay[ch][i..][0..8].* = t1 * w1;
                }
            },
        }
        self.prev_window_shape[ch] = ics.window_shape;
    }
};
