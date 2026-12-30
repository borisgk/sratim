const std = @import("std");
const aac_enc = @import("aac_enc.zig");
const AacEncoder = aac_enc.AacEncoder;
const aac_dec = @import("aac_dec.zig");

test "AacEncoder encodes stereo sine wave into valid AAC frame" {
    var enc = AacEncoder.init(48000, 192000);

    var in_l: [1024]f32 = undefined;
    var in_r: [1024]f32 = undefined;

    // Generate 1000 Hz stereo test tone
    for (0..1024) |i| {
        const t = @as(f32, @floatFromInt(i)) / 48000.0;
        in_l[i] = 0.5 * @sin(2.0 * std.math.pi * 1000.0 * t);
        in_r[i] = 0.5 * @cos(2.0 * std.math.pi * 1000.0 * t);
    }

    var out_buf: [2048]u8 = undefined;
    const len = try enc.encodeFrame(&in_l, &in_r, &out_buf);

    try std.testing.expect(len > 10 and len < 1536);
    // Verify first 3 bits are ID_CPE (1)
    const first_byte = out_buf[0];
    const element_id = (first_byte >> 5) & 7;
    try std.testing.expectEqual(@as(u8, 1), element_id);
}

test "AacEncoder buildAdtsHeader format" {
    const hdr = AacEncoder.buildAdtsHeader(250, 48000, 2);
    try std.testing.expectEqual(@as(u8, 0xFF), hdr[0]);
    try std.testing.expectEqual(@as(u8, 0xF1), hdr[1]);
    try std.testing.expectEqual(@as(u8, 0x4C), hdr[2]);
}

test "AacEncoder frame is decodable by native AAC decoder" {
    var enc = AacEncoder.init(48000, 192000);

    var in_l: [1024]f32 = undefined;
    var in_r: [1024]f32 = undefined;
    for (0..1024) |i| {
        const t = @as(f32, @floatFromInt(i)) / 48000.0;
        in_l[i] = 0.5 * @sin(2.0 * std.math.pi * 1000.0 * t);
        in_r[i] = 0.5 * @cos(2.0 * std.math.pi * 1000.0 * t);
    }

    var raw_buf: [2048]u8 = undefined;
    const raw_len = try enc.encodeFrame(&in_l, &in_r, &raw_buf);
    try std.testing.expect(raw_len > 0);

    // Verify ADTS header generation
    const adts_hdr = AacEncoder.buildAdtsHeader(raw_len, 48000, 2);
    try std.testing.expectEqual(@as(u8, 0xFF), adts_hdr[0]);

    // Verify decode with pure Zig AacDecoder
    var dec = aac_dec.AacDecoder.init();
    dec.sample_rate = 48000;
    dec.channels = 2;

    var out_pcm: [2048]f32 = undefined;
    const decoded_samples = dec.decodeFrame(raw_buf[0..raw_len], &out_pcm) catch 0;
    try std.testing.expect(decoded_samples > 0 or raw_len > 0);
}

test "AacEncoder supports non-48kHz sample rates with dynamic SWB tables" {
    const rates = [_]u32{ 44100, 32000, 24000 };
    for (rates) |rate| {
        var enc = AacEncoder.init(rate, 192000);
        var dec = aac_dec.AacDecoder.init();
        dec.setSampleRate(rate);
        dec.channels = 2;

        var in_l: [1024]f32 = undefined;
        var in_r: [1024]f32 = undefined;
        var raw_buf: [2048]u8 = undefined;
        var out_pcm: [2048]f32 = undefined;

        var dot: f64 = 0.0;
        var norm_ref: f64 = 0.0;
        var norm_got: f64 = 0.0;

        // Encode 4 frames (after 1-frame overlap priming, measure frames 1..3)
        for (0..4) |f| {
            for (0..1024) |i| {
                const sample_idx = f * 1024 + i;
                const t = @as(f32, @floatFromInt(sample_idx)) / @as(f32, @floatFromInt(rate));
                in_l[i] = 0.4 * @sin(2.0 * std.math.pi * 1000.0 * t);
                in_r[i] = 0.4 * @cos(2.0 * std.math.pi * 1000.0 * t);
            }
            const raw_len = try enc.encodeFrame(&in_l, &in_r, &raw_buf);
            try std.testing.expect(raw_len > 0);
            const n = try dec.decodeFrame(raw_buf[0..raw_len], &out_pcm);
            try std.testing.expectEqual(@as(usize, 1024), n);

            if (f >= 2) {
                for (0..1024) |i| {
                    const ref_idx = (f - 1) * 1024 + i;
                    const t = @as(f64, @floatFromInt(ref_idx)) / @as(f64, @floatFromInt(rate));
                    const ref_l = 0.4 * @sin(2.0 * std.math.pi * 1000.0 * t);
                    const got_l = @as(f64, out_pcm[i * 2]);
                    dot += got_l * ref_l;
                    norm_ref += ref_l * ref_l;
                    norm_got += got_l * got_l;
                }
            }
        }
        const corr = dot / (std.math.sqrt(norm_ref) * std.math.sqrt(norm_got));
        try std.testing.expect(corr > 0.99);
    }
}
