const std = @import("std");
const ac3_dec = @import("ac3_dec.zig");
const Ac3Decoder = ac3_dec.Ac3Decoder;

test "Ac3Decoder decodes 10 frames from audio_ac3_51.ac3 with high correlation to reference" {
    const testing = std.testing;
    const file = try std.Io.Dir.cwd().openFile(testing.io, "tests/fixtures/audio_ac3_51.ac3", .{});
    defer file.close(testing.io);

    var buf: [15360]u8 = undefined;
    var reader_file = file.reader(testing.io, &buf);
    _ = try reader_file.interface.readSliceShort(&buf);

    var ac3_decoder = Ac3Decoder.init();
    var native_stereo_pcm: [10 * 1536 * 2]f32 = undefined;

    for (0..10) |f| {
        const in_frame = buf[f * 1536 .. (f + 1) * 1536];
        const out_slice = native_stereo_pcm[f * 1536 * 2 .. (f + 1) * 1536 * 2];
        const n_samples = try ac3_decoder.decodeFrame(in_frame, out_slice);
        try testing.expectEqual(@as(usize, 1536), n_samples);
    }

    const ref_file = try std.Io.Dir.cwd().openFile(testing.io, "tests/fixtures/audio_ac3_51_ref.pcm", .{});
    defer ref_file.close(testing.io);
    var ref_buf: [122880]u8 align(@alignOf(f32)) = undefined;
    var ref_reader = ref_file.reader(testing.io, &ref_buf);
    _ = try ref_reader.interface.readSliceShort(&ref_buf);
    const ref_floats: []const f32 = @as([*]const f32, @ptrCast(@alignCast(&ref_buf)))[0 .. 122880 / 4];

    // Check alignment (FFmpeg skips 256-sample = 512-float priming delay on some builds)
    var best_corr: f64 = -1.0;
    for ([_]usize{ 0, 512 }) |skip| {
        const nat_slice = native_stereo_pcm[skip..];
        const cmp_len = @min(nat_slice.len, ref_floats.len);
        var dot: f64 = 0.0;
        var norm_nat: f64 = 0.0;
        var norm_ref: f64 = 0.0;
        for (nat_slice[0..cmp_len], ref_floats[0..cmp_len]) |n, r| {
            dot += @as(f64, n) * @as(f64, r);
            norm_nat += @as(f64, n) * @as(f64, n);
            norm_ref += @as(f64, r) * @as(f64, r);
        }
        const corr = dot / (std.math.sqrt(norm_nat) * std.math.sqrt(norm_ref));
        if (corr > best_corr) best_corr = corr;
    }
    std.debug.print("\nNative Ac3Decoder correlation with reference: {d:.6}\n", .{best_corr});
    try testing.expect(best_corr > 0.99);
}

test "AC-3 downmixBlockToStereo respects cmixlev/surmixlev and prevents clipping" {
    const testing = std.testing;
    const dec_mod = ac3_dec.decoder;

    // Worst-case correlated 0.5 full-scale (imdct 0.5x peak) across all 5 full-bandwidth channels
    var blocks: [6][256]f32 = @splat(@splat(0.5));
    var out: [512]f32 = undefined;

    const c_lev = ac3_dec.tables.CMIXLEV_TAB[0]; // -3.0 dB (0.7071)
    const s_lev = ac3_dec.tables.SURMIXLEV_TAB[0]; // -3.0 dB (0.7071)
    const norm = dec_mod.downmixNormScale(7, c_lev, s_lev);
    dec_mod.downmixBlockToStereo(7, 5, c_lev, s_lev, &blocks, &out);

    const expected = 0.5 * (1.0 + c_lev + s_lev) * norm;
    try testing.expectApproxEqAbs(@as(f32, 1.0), expected, 1e-5);
    for (out) |v| {
        try testing.expect(v <= 1.0 and v >= -1.0);
        try testing.expectApproxEqAbs(expected, v, 1e-5);
    }

    // Muted surrounds (surmixlev = 2 -> 0.0) and -6 dB center (cmixlev = 2 -> 0.5)
    const c_low = ac3_dec.tables.CMIXLEV_TAB[2];
    const s_mute = ac3_dec.tables.SURMIXLEV_TAB[2];
    try testing.expectEqual(@as(f32, 0.0), s_mute);
    dec_mod.downmixBlockToStereo(7, 5, c_low, s_mute, &blocks, &out);
    const norm_low = dec_mod.downmixNormScale(7, c_low, s_mute);
    try testing.expectEqual(@as(f32, 1.0), norm_low);
    try testing.expectApproxEqAbs(@as(f32, 0.5 * (1.0 + 0.5)), out[0], 1e-5);
}

test "AC-3 bsid 9 and 10 halve and quarter sample rate" {
    const testing = std.testing;
    const cases = [_]struct { bsid: u8, expected_rate: u32 }{
        .{ .bsid = 9, .expected_rate = 24000 },
        .{ .bsid = 10, .expected_rate = 12000 },
    };

    for (cases) |tc| {
        var frame: [8192]u8 = @splat(0);
        frame[0] = 0x0B;
        frame[1] = 0x77;
        // crc1 = 0x0000 (bytes 2..3)
        // fscod = 0 (48kHz base), frmsizecod = 0 -> byte 4 = 0x00
        frame[4] = 0x00;
        // bsid (5 bits) | bsmod (3 bits = 0)
        frame[5] = tc.bsid << 3;
        // acmod = 2 (stereo, 3 bits = 010) | dsurmod (2 bits = 00) | lfeon (1 bit = 0) | dialnorm top 2 bits = 00
        frame[6] = 0b010_00_0_00;

        var dec = Ac3Decoder.init();
        var out_pcm: [1536 * 2]f32 = undefined;
        const n = try dec.decodeFrame(&frame, &out_pcm);
        try testing.expectEqual(@as(usize, 1536), n);
        try testing.expectEqual(tc.expected_rate, dec.sample_rate);
    }
}
