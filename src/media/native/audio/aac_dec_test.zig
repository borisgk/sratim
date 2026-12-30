const std = @import("std");
const aac_dec = @import("aac_dec.zig");
const AacDecoder = aac_dec.AacDecoder;

test "AacDecoder initialization and reset" {
    var dec = AacDecoder.init();
    try std.testing.expectEqual(@as(u32, 48000), dec.sample_rate);
    try std.testing.expectEqual(@as(u32, 6), dec.channels);
    dec.reset();
}

test "AUD-02: ADTS frame_length smaller than header_size returns error instead of panicking" {
    var dec = AacDecoder.init();
    // ADTS syncword 0xFFF, protection_absent=1 (header_size=7), frame_length=3 (< 7)
    const bad_adts = [_]u8{ 0xFF, 0xF1, 0x50, 0x80, 0x00, 0x7F, 0xFC, 0x00, 0x00 };
    var out_pcm: [2048]f32 = undefined;
    try std.testing.expectError(error.InvalidAdtsFrameLength, dec.decodeFrame(&bad_adts, &out_pcm));
}

test "AUD-25: AacDecoder parses ID_CCE (Table 4.8) without losing bit alignment before ID_CPE" {
    const aac_enc = @import("aac_enc.zig");
    const BitWriter = aac_enc.BitWriter;
    const huffman = @import("aac/huffman.zig");

    // 1. Encode a real stereo CPE frame using AacEncoder to append right after ID_CCE
    var enc = aac_enc.AacEncoder.init(48000, 192000);
    var in_l: [1024]f32 = undefined;
    var in_r: [1024]f32 = undefined;
    for (0..1024) |i| {
        const t = @as(f32, @floatFromInt(i)) / 48000.0;
        in_l[i] = 0.5 * @sin(2.0 * std.math.pi * 1000.0 * t);
        in_r[i] = 0.5 * @cos(2.0 * std.math.pi * 1000.0 * t);
    }
    var cpe_buf: [2048]u8 = undefined;
    const cpe_len = try enc.encodeFrame(&in_l, &in_r, &cpe_buf);

    // 2. Test both ind_sw_cce_flag = 0 (explicit cge=0 DPCM gain list) and ind_sw_cce_flag = 1
    for ([_]u1{ 0, 1 }) |ind_sw| {
        var combined: [4096]u8 = undefined;
        var bw = BitWriter.init(&combined);

        // ID_CCE (2) + element_instance_tag (0)
        try bw.writeBits(2, 3);
        try bw.writeBits(0, 4);
        // ind_sw_cce_flag
        try bw.writeBit(ind_sw);
        // num_coupled_elements = 0 (1 target element)
        try bw.writeBits(0, 3);
        // target: CPE tag 0, cc_l=1, cc_r=1 -> num_gain_element_lists = 2
        try bw.writeBit(1);
        try bw.writeBits(0, 4);
        try bw.writeBit(1);
        try bw.writeBit(1);
        // cc_domain (1b), gain_element_sign (1b), gain_element_scale (2b)
        try bw.writeBit(0);
        try bw.writeBit(0);
        try bw.writeBits(0, 2);

        // Coupling channel individual_channel_stream(0):
        // global_gain = 128 (8b)
        try bw.writeBits(128, 8);
        // ics_info: reserved(0), ONLY_LONG(00), sine(0), max_sfb=2 (6b), predictor(0)
        try bw.writeBit(0);
        try bw.writeBits(0, 2);
        try bw.writeBit(0);
        try bw.writeBits(2, 6);
        try bw.writeBit(0);
        // section_data: cb=1 (4b), sect_len=2 (5b) -> 2 active sfbs (cb != 0)
        try bw.writeBits(1, 4);
        try bw.writeBits(2, 5);
        // scale_factor_data: 2 zero deltas (SF_CODES[60] = 0, 1 bit)
        try bw.writeBits(huffman.SF_CODES[60], huffman.SF_BITS[60]);
        try bw.writeBits(huffman.SF_CODES[60], huffman.SF_BITS[60]);
        // pulse(0), tns(0), gain_control(0)
        try bw.writeBit(0);
        try bw.writeBit(0);
        try bw.writeBit(0);
        // spectral_data: cb=1, 2 sfbs = 8 bins = 2 quads of zeros (CB1_CODES[40] = 0, 1 bit)
        try bw.writeBits(huffman.CB1_CODES[40], huffman.CB1_BITS[40]);
        try bw.writeBits(huffman.CB1_CODES[40], huffman.CB1_BITS[40]);

        // Gain element list c=1:
        if (ind_sw == 0) {
            try bw.writeBit(0); // cge = 0 -> per-sfb dpcm_gain_element for each cb != 0
            try bw.writeBits(huffman.SF_CODES[60], huffman.SF_BITS[60]);
            try bw.writeBits(huffman.SF_CODES[60], huffman.SF_BITS[60]);
        } else {
            // ind_sw_cce_flag == 1 implies cge = 1 (no cge bit, single common_gain_element)
            try bw.writeBits(huffman.SF_CODES[60], huffman.SF_BITS[60]);
        }

        // Append exact bit stream of the encoded ID_CPE + ID_END frame
        for (0..cpe_len * 8) |bi| {
            const bit: u1 = @intCast((cpe_buf[bi >> 3] >> @intCast(7 - (bi & 7))) & 1);
            try bw.writeBit(bit);
        }

        var dec = AacDecoder.init();
        dec.sample_rate = 48000;
        dec.channels = 2;
        var out_pcm: [2048]f32 = undefined;
        const n = try dec.decodeFrame(combined[0..bw.byteCount()], &out_pcm);
        try std.testing.expectEqual(@as(usize, 1024), n);

        // Verify the trailing ID_CPE decoded cleanly into non-zero audio
        var max_abs: f32 = 0.0;
        for (out_pcm) |s| max_abs = @max(max_abs, @abs(s));
        try std.testing.expect(max_abs > 0.01);
    }
}
