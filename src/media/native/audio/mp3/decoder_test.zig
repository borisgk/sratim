const std = @import("std");
const decoder = @import("decoder.zig");
const Mp3Decoder = decoder.Mp3Decoder;

test "Mp3Decoder initialization and reset" {
    var dec = Mp3Decoder.init();
    try std.testing.expectEqual(@as(u32, 44100), dec.sample_rate);
    try std.testing.expectEqual(@as(u16, 2), dec.channels);
    dec.reset();
}

test "Mp3Decoder decodeFrame valid MPEG-1 Layer III frame" {
    var dec = Mp3Decoder.init();
    var frame_bytes: [417]u8 = std.mem.zeroes([417]u8);
    // Standard 128kbps 44.1kHz Joint Stereo MPEG-1 Layer III header
    frame_bytes[0] = 0xFF;
    frame_bytes[1] = 0xFB;
    frame_bytes[2] = 0x90;
    frame_bytes[3] = 0x64;

    var out_pcm: [1152 * 2]f32 = undefined;
    const n_samples = try dec.decodeFrame(&frame_bytes, &out_pcm);
    try std.testing.expectEqual(@as(usize, 1152), n_samples);
    try std.testing.expectEqual(@as(u32, 44100), dec.sample_rate);
    try std.testing.expectEqual(@as(u16, 2), dec.channels);
    try std.testing.expectEqual(@as(u16, 128), dec.bitrate_kbps);
}

test "AUD-07 & AUD-08: mono mode-ext frame does not trigger i-stereo OOB and g_scf_mixed[1] sums to 576" {
    const header = @import("header.zig");
    const tables = @import("tables.zig");

    // Mono (0xC0) with mode_extension bit 0 set (0x10) must NOT report intensity stereo
    const mono_hdr = [_]u8{ 0xFF, 0xFB, 0x90, 0xD4 };
    try std.testing.expect(header.hdr_is_mono(&mono_hdr));
    try std.testing.expect(!header.hdr_test_i_stereo(&mono_hdr));

    // Joint stereo (0x40) with mode_extension bit 0 set (0x10) MUST report intensity stereo
    const js_hdr = [_]u8{ 0xFF, 0xFB, 0x90, 0x54 };
    try std.testing.expect(header.hdr_test_i_stereo(&js_hdr));

    // MPEG-2.5 8 kHz mixed-block table: 6 long SFBs = 72 samples, 30 short SFBs = 504 samples
    var long_sum: usize = 0;
    for (tables.g_scf_mixed[1][0..6]) |v| long_sum += v;
    try std.testing.expectEqual(@as(usize, 72), long_sum);

    var short_sum: usize = 0;
    for (tables.g_scf_mixed[1][6..]) |v| short_sum += v;
    try std.testing.expectEqual(@as(usize, 504), short_sum);
}
