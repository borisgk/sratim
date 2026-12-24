const std = @import("std");
const yuv = @import("video/yuv.zig");
const sampler = @import("video/keyframe_sampler.zig");
const h264 = @import("video/h264/decoder.zig");
const hevc = @import("video/hevc/decoder.zig");
const av1 = @import("video/av1/decoder.zig");
const selector = @import("image/selector.zig");
const scaler = @import("image/scaler.zig");
const jpeg = @import("image/jpeg_encoder.zig");

pub const TargetAspect = scaler.TargetAspect;

/// Bump this version whenever new codecs (e.g. Phase 2 AV1) or improved selection
/// algorithms are added so items that previously failed are retried automatically.
pub const CURRENT_THUMB_VERSION: u8 = 6;

pub const DEFAULT_SAMPLE_COUNT: usize = 10;
pub const DEFAULT_JPEG_QUALITY: u8 = 82;

/// Pure Zig smart video thumbnail extractor (zero external binaries).
/// 1. Samples up to 10 evenly-spaced IDR keyframes between 10% and 50% of duration.
/// 2. Decodes each keyframe using Pure Zig H.264, HEVC, or AV1 I-frame decoders.
/// 3. Converts to RGB24 and picks the most representative, sharp, non-black frame.
/// 4. Center-crops and scales to `aspect` (`poster_2_3` 684x1026 or `still_16_9` 960x540).
/// 5. Encodes a Baseline JFIF JPEG (quality 82) and atomically writes `out_jpeg_path`.
pub fn extractThumbnail(
    io: std.Io,
    allocator: std.mem.Allocator,
    media_path: [:0]const u8,
    aspect: TargetAspect,
    out_jpeg_path: []const u8,
) !void {
    return extractThumbnailToDir(io, allocator, media_path, aspect, std.Io.Dir.cwd(), out_jpeg_path);
}

pub fn extractThumbnailToDir(
    io: std.Io,
    allocator: std.mem.Allocator,
    media_path: [:0]const u8,
    aspect: TargetAspect,
    out_dir: std.Io.Dir,
    out_sub_path: []const u8,
) !void {
    var sampled = try sampler.sampleKeyframes(allocator, io, media_path, DEFAULT_SAMPLE_COUNT);
    defer sampled.deinit(allocator);

    if (sampled.packets.len == 0) return error.NoKeyframesFound;
    if (sampled.codec != .h264 and sampled.codec != .hevc and sampled.codec != .av1) return error.UnsupportedCodec;

    var rgb_candidates = std.ArrayList(yuv.RgbImage).empty;
    defer {
        for (rgb_candidates.items) |*img| img.deinit(allocator);
        rgb_candidates.deinit(allocator);
    }

    for (sampled.packets) |pkt| {
        var yuv_frame = switch (sampled.codec) {
            .h264 => h264.decodeIframe(allocator, sampled.extradata, pkt) catch continue,
            .hevc => hevc.decodeIframe(allocator, sampled.extradata, pkt) catch continue,
            .av1 => av1.decodeIframe(allocator, sampled.extradata, pkt) catch continue,
            else => unreachable,
        };
        defer yuv_frame.deinit(allocator);

        const rgb = yuv_frame.toRgb24(allocator) catch continue;
        try rgb_candidates.append(allocator, rgb);
    }

    if (rgb_candidates.items.len == 0) return error.DecodeFailed;

    const best_idx = try selector.selectBestFrameIndex(allocator, rgb_candidates.items);
    const dims = aspect.dimensions();
    var scaled = try scaler.cropAndScale(allocator, &rgb_candidates.items[best_idx], dims.width, dims.height);
    defer scaled.deinit(allocator);

    const jpeg_bytes = try jpeg.encodeBaselineJpeg(allocator, &scaled, DEFAULT_JPEG_QUALITY);
    defer allocator.free(jpeg_bytes);

    // Ensure parent directory exists, then atomically write via .tmp + rename
    if (std.fs.path.dirname(out_sub_path)) |dir_path| {
        try out_dir.createDirPath(io, dir_path);
    }

    const tmp_path = try std.fmt.allocPrint(allocator, "{s}.tmp", .{out_sub_path});
    defer allocator.free(tmp_path);

    try out_dir.writeFile(io, .{ .sub_path = tmp_path, .data = jpeg_bytes });
    errdefer out_dir.deleteFile(io, tmp_path) catch {};
    try std.Io.Dir.rename(out_dir, tmp_path, out_dir, out_sub_path, io);
}
