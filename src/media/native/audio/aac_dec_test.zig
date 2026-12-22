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
