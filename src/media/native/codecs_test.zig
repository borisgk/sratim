const std = @import("std");
const codecs = @import("codecs.zig");
const isobmff_stsd = @import("isobmff/stsd.zig");

test "getVideoCodecString for AVC, HEVC, AV1, VP9" {
    const allocator = std.testing.allocator;

    const avc = try codecs.getVideoCodecString(allocator, "V_MPEG4/ISO/AVC", 1920, 1080, null);
    try std.testing.expectEqualStrings("video/mp4; codecs=\"avc1.4d401e, mp4a.40.2\"", avc.getStr().?);

    const hevc_4k = try codecs.getVideoCodecString(allocator, "V_MPEGH/ISO/HEVC", 3840, 2160, null);
    defer if (hevc_4k.dynamic_str) |s| allocator.free(s);
    try std.testing.expectEqualStrings("video/mp4; codecs=\"hev1.2.4.L150.B0, mp4a.40.2\"", hevc_4k.getStr().?);

    // AV1 fallback without av1C (1080p => level 4.0 = 08)
    const av1_fallback_1080 = try codecs.getVideoCodecString(allocator, "V_AV1", 1920, 1080, null);
    defer if (av1_fallback_1080.dynamic_str) |s| allocator.free(s);
    try std.testing.expectEqualStrings("video/mp4; codecs=\"av01.0.08M.08, mp4a.40.2\"", av1_fallback_1080.getStr().?);

    // AV1 10-bit 1080p Main Level 4.0 (exact av1C from Pride & Prejudice AV1 10-bit sample)
    const av1c_10bit_1080p = [_]u8{ 0x81, 0x08, 0x4D, 0x00, 0x0A, 0x0B };
    const av1_10bit = try codecs.getVideoCodecString(allocator, "V_AV1", 1920, 1080, &av1c_10bit_1080p);
    defer if (av1_10bit.dynamic_str) |s| allocator.free(s);
    try std.testing.expectEqualStrings("video/mp4; codecs=\"av01.0.08M.10, mp4a.40.2\"", av1_10bit.getStr().?);

    // AV1 10-bit 4K High Tier Level 5.0 (seq_profile=0, seq_level_idx_0=12, seq_tier_0=1, high_bitdepth=1)
    const av1c_4k_high = [_]u8{ 0x81, 0x0C, 0xCC, 0x00 };
    const av1_4k = try codecs.getVideoCodecString(allocator, "V_AV1", 3840, 2160, &av1c_4k_high);
    defer if (av1_4k.dynamic_str) |s| allocator.free(s);
    try std.testing.expectEqualStrings("video/mp4; codecs=\"av01.0.12H.10, mp4a.40.2\"", av1_4k.getStr().?);

    // AV1 12-bit Professional Profile (seq_profile=2, seq_level_idx_0=12, high_bitdepth=1, twelve_bit=1)
    const av1c_12bit = [_]u8{ 0x81, (2 << 5) | 12, 0x60, 0x00 };
    const av1_12bit = try codecs.getVideoCodecString(allocator, "V_AV1", 3840, 2160, &av1c_12bit);
    defer if (av1_12bit.dynamic_str) |s| allocator.free(s);
    try std.testing.expectEqualStrings("video/mp4; codecs=\"av01.2.12M.12, mp4a.40.2\"", av1_12bit.getStr().?);

    // MP4 FourCC path with av1C embedded inside stsd
    const av1_stsd = try isobmff_stsd.buildAv1Stsd(allocator, &av1c_10bit_1080p, 1920, 1080);
    defer allocator.free(av1_stsd);
    const av1_mp4 = try codecs.getVideoCodecStringFromFourCC(allocator, "av01".*, 1920, 1080, av1_stsd);
    defer if (av1_mp4.dynamic_str) |s| allocator.free(s);
    try std.testing.expectEqualStrings("video/mp4; codecs=\"av01.0.08M.10, mp4a.40.2\"", av1_mp4.getStr().?);

    try std.testing.expectEqualStrings("AC-3 (Dolby Digital)", codecs.getAudioCodecDisplayName("A_AC3"));
    try std.testing.expectEqualStrings("E-AC-3 (Dolby Digital Plus)", codecs.getAudioCodecDisplayName("A_EAC3"));
    try std.testing.expectEqualStrings("MP3", codecs.getAudioCodecDisplayName("A_MPEG/L3"));
    try std.testing.expectEqualStrings("AAC-LC", codecs.getAudioCodecDisplayName("mp4a"));
}
