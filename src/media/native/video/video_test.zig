const std = @import("std");
const yuv = @import("yuv.zig");
const sampler = @import("keyframe_sampler.zig");
const h264 = @import("h264/decoder.zig");
const hevc = @import("hevc/decoder.zig");
const av1 = @import("av1/decoder.zig");
const thumbnailer = @import("../thumbnailer.zig");
const selector = @import("../image/selector.zig");
const scaler = @import("../image/scaler.zig");
const jpeg = @import("../image/jpeg_encoder.zig");

const Metrics = struct {
    psnr_y: f64,
    corr_y: f64,
    psnr_u: f64,
    psnr_v: f64,
};

fn computePlaneMetrics(decoded: []const u16, ref_u8: []const u8, bit_depth: u8) struct { psnr: f64, corr: f64 } {
    const n = @min(decoded.len, ref_u8.len);
    var mse_sum: f64 = 0.0;
    var sum_a: f64 = 0.0;
    var sum_b: f64 = 0.0;
    const shift: u4 = if (bit_depth > 8) @intCast(bit_depth - 8) else 0;

    for (0..n) |i| {
        const a: f64 = @floatFromInt(decoded[i] >> shift);
        const b: f64 = @floatFromInt(ref_u8[i]);
        const d = a - b;
        mse_sum += d * d;
        sum_a += a;
        sum_b += b;
    }

    const nf: f64 = @floatFromInt(n);
    const mse = mse_sum / nf;
    const psnr = if (mse < 1e-9) 99.99 else 10.0 * @log10((255.0 * 255.0) / mse);

    const mean_a = sum_a / nf;
    const mean_b = sum_b / nf;
    var num: f64 = 0.0;
    var da2: f64 = 0.0;
    var db2: f64 = 0.0;
    for (0..n) |i| {
        const a: f64 = @as(f64, @floatFromInt(decoded[i] >> shift)) - mean_a;
        const b: f64 = @as(f64, @floatFromInt(ref_u8[i])) - mean_b;
        num += a * b;
        da2 += a * a;
        db2 += b * b;
    }
    const denom = @sqrt(da2 * db2);
    const corr = if (denom > 1e-9) num / denom else 1.0;

    return .{ .psnr = psnr, .corr = corr };
}

fn extractFfmpegRefYuv(allocator: std.mem.Allocator, io: std.Io, media_path: []const u8) ![]u8 {
    const res = try std.process.run(allocator, io, .{
        .argv = &.{
            "ffmpeg",   "-v",       "error",
            "-i",       media_path, "-vframes",
            "1",        "-f",       "rawvideo",
            "-pix_fmt", "yuv420p",  "pipe:1",
        },
        .stdout_limit = .limited(16 * 1024 * 1024),
    });
    defer allocator.free(res.stderr);
    switch (res.term) {
        .exited => |code| if (code != 0) {
            allocator.free(res.stdout);
            return error.FfmpegFailed;
        },
        else => {
            allocator.free(res.stdout);
            return error.FfmpegFailed;
        },
    }
    return res.stdout;
}

fn compareFrameAgainstFfmpeg(
    allocator: std.mem.Allocator,
    io: std.Io,
    media_path: [:0]const u8,
    frame: *const yuv.YuvFrame,
) !Metrics {
    const ref_yuv = try extractFfmpegRefYuv(allocator, io, media_path);
    defer allocator.free(ref_yuv);

    const y_size = frame.width * frame.height;
    const c_size = ((frame.width + 1) / 2) * ((frame.height + 1) / 2);
    try std.testing.expectEqual(y_size + c_size * 2, ref_yuv.len);

    const my = computePlaneMetrics(frame.y, ref_yuv[0..y_size], frame.bit_depth);
    const mu = computePlaneMetrics(frame.u, ref_yuv[y_size .. y_size + c_size], frame.bit_depth);
    const mv = computePlaneMetrics(frame.v, ref_yuv[y_size + c_size .. y_size + c_size * 2], frame.bit_depth);
    return .{
        .psnr_y = my.psnr,
        .corr_y = my.corr,
        .psnr_u = mu.psnr,
        .psnr_v = mv.psnr,
    };
}

/// Parses a Baseline JPEG's SOF0 marker to verify width & height.
fn parseJpegSof0Dimensions(bytes: []const u8) !struct { width: u16, height: u16 } {
    if (bytes.len < 4 or bytes[0] != 0xFF or bytes[1] != 0xD8) return error.NotJpeg;
    if (bytes[bytes.len - 2] != 0xFF or bytes[bytes.len - 1] != 0xD9) return error.MissingEoi;
    var i: usize = 2;
    while (i + 4 <= bytes.len) {
        if (bytes[i] != 0xFF) return error.BadMarker;
        const marker = bytes[i + 1];
        i += 2;
        if (marker == 0xD9 or marker == 0xDA) break;
        const seg_len = std.mem.readInt(u16, bytes[i..][0..2], .big);
        if (seg_len < 2 or i + seg_len > bytes.len) return error.TruncatedSegment;
        if (marker == 0xC0 and seg_len >= 9) {
            const h = std.mem.readInt(u16, bytes[i + 3 ..][0..2], .big);
            const w = std.mem.readInt(u16, bytes[i + 5 ..][0..2], .big);
            return .{ .width = w, .height = h };
        }
        i += seg_len;
    }
    return error.MissingSof0;
}

test "Video H.264 Baseline (CAVLC) pixel accuracy vs FFmpeg" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/subs_movtext.mp4", 1);
    defer sampled.deinit(allocator);
    var frame = try h264.decodeIframe(allocator, sampled.extradata, sampled.packets[0]);
    defer frame.deinit(allocator);

    const m = try compareFrameAgainstFfmpeg(allocator, io, "tests/fixtures/subs_movtext.mp4", &frame);
    std.debug.print("\n[H.264 Baseline CAVLC] Y PSNR={d:.2} dB (r={d:.6}), U PSNR={d:.2} dB, V PSNR={d:.2} dB\n", .{
        m.psnr_y, m.corr_y, m.psnr_u, m.psnr_v,
    });
    try std.testing.expect(m.psnr_y > 38.0);
    try std.testing.expect(m.corr_y > 0.995);
}

test "Video H.264 High (CABAC + 8x8) pixel accuracy vs FFmpeg" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_h264_high.mkv", 1);
    defer sampled.deinit(allocator);
    var frame = try h264.decodeIframe(allocator, sampled.extradata, sampled.packets[0]);
    defer frame.deinit(allocator);

    const m = try compareFrameAgainstFfmpeg(allocator, io, "tests/fixtures/thumb_h264_high.mkv", &frame);
    std.debug.print("\n[H.264 High CABAC] Y PSNR={d:.2} dB (r={d:.6}), U PSNR={d:.2} dB, V PSNR={d:.2} dB\n", .{
        m.psnr_y, m.corr_y, m.psnr_u, m.psnr_v,
    });
    try std.testing.expect(m.psnr_y > 38.0);
    try std.testing.expect(m.corr_y > 0.995);
}

test "Video HEVC Main (8-bit) pixel accuracy vs FFmpeg" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_hevc_main.mkv", 1);
    defer sampled.deinit(allocator);
    var frame = try hevc.decodeIframe(allocator, sampled.extradata, sampled.packets[0]);
    defer frame.deinit(allocator);

    const m = try compareFrameAgainstFfmpeg(allocator, io, "tests/fixtures/thumb_hevc_main.mkv", &frame);
    std.debug.print("\n[HEVC Main 8-bit] Y PSNR={d:.2} dB (r={d:.6}), U PSNR={d:.2} dB, V PSNR={d:.2} dB\n", .{
        m.psnr_y, m.corr_y, m.psnr_u, m.psnr_v,
    });
    try std.testing.expect(m.psnr_y > 38.0);
    try std.testing.expect(m.corr_y > 0.995);
}

test "Video HEVC Main 10 (10-bit) pixel accuracy vs FFmpeg" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_hevc_main10.mkv", 1);
    defer sampled.deinit(allocator);
    var frame = try hevc.decodeIframe(allocator, sampled.extradata, sampled.packets[0]);
    defer frame.deinit(allocator);

    const m = try compareFrameAgainstFfmpeg(allocator, io, "tests/fixtures/thumb_hevc_main10.mkv", &frame);
    std.debug.print("\n[HEVC Main10 10-bit] Y PSNR={d:.2} dB (r={d:.6}), U PSNR={d:.2} dB, V PSNR={d:.2} dB\n", .{
        m.psnr_y, m.corr_y, m.psnr_u, m.psnr_v,
    });
    try std.testing.expect(m.psnr_y > 38.0);
    try std.testing.expect(m.corr_y > 0.995);
}

test "Thumbnailer E2E extraction (H.264 poster_2_3, HEVC 10-bit still_16_9 & AV1 10-bit poster_2_3)" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();

    const poster_path = "tmp/test_thumb_h264_poster.jpg";
    defer cwd.deleteFile(io, poster_path) catch {};
    try thumbnailer.extractThumbnail(io, allocator, "tests/fixtures/thumb_h264_high.mkv", .poster_2_3, poster_path);
    const poster_bytes = try cwd.readFileAlloc(io, poster_path, allocator, .limited(2 * 1024 * 1024));
    defer allocator.free(poster_bytes);
    const poster_dims = try parseJpegSof0Dimensions(poster_bytes);
    try std.testing.expectEqual(@as(u16, 684), poster_dims.width);
    try std.testing.expectEqual(@as(u16, 1026), poster_dims.height);

    const still_path = "tmp/test_thumb_hevc10_still.jpg";
    defer cwd.deleteFile(io, still_path) catch {};
    try thumbnailer.extractThumbnail(io, allocator, "tests/fixtures/thumb_hevc_main10.mkv", .still_16_9, still_path);
    const still_bytes = try cwd.readFileAlloc(io, still_path, allocator, .limited(2 * 1024 * 1024));
    defer allocator.free(still_bytes);
    const still_dims = try parseJpegSof0Dimensions(still_bytes);
    try std.testing.expectEqual(@as(u16, 960), still_dims.width);
    try std.testing.expectEqual(@as(u16, 540), still_dims.height);

    const av1_poster_path = "tmp/test_thumb_av1_10bit_poster.jpg";
    defer cwd.deleteFile(io, av1_poster_path) catch {};
    try thumbnailer.extractThumbnail(io, allocator, "tests/fixtures/thumb_av1_10bit.mkv", .poster_2_3, av1_poster_path);
    const av1_poster_bytes = try cwd.readFileAlloc(io, av1_poster_path, allocator, .limited(2 * 1024 * 1024));
    defer allocator.free(av1_poster_bytes);
    const av1_poster_dims = try parseJpegSof0Dimensions(av1_poster_bytes);
    try std.testing.expectEqual(@as(u16, 684), av1_poster_dims.width);
    try std.testing.expectEqual(@as(u16, 1026), av1_poster_dims.height);
}

test "Video AV1 10-bit (av1_10bit_aac.mkv) pixel accuracy vs FFmpeg" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/av1_10bit_aac.mkv", 1);
    defer sampled.deinit(allocator);
    var frame = try av1.decodeIframe(allocator, sampled.extradata, sampled.packets[0]);
    defer frame.deinit(allocator);

    const m = try compareFrameAgainstFfmpeg(allocator, io, "tests/fixtures/av1_10bit_aac.mkv", &frame);
    std.debug.print("\n[AV1 10-bit av1_10bit_aac] Y PSNR={d:.2} dB (r={d:.6}), U PSNR={d:.2} dB, V PSNR={d:.2} dB\n", .{
        m.psnr_y, m.corr_y, m.psnr_u, m.psnr_v,
    });
    try std.testing.expect(m.psnr_y > 38.0);
    try std.testing.expect(m.corr_y > 0.995);
}

test "Video AV1 8-bit (thumb_av1_8bit.mkv) pixel accuracy vs FFmpeg" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_av1_8bit.mkv", 1);
    defer sampled.deinit(allocator);
    var frame = try av1.decodeIframe(allocator, sampled.extradata, sampled.packets[0]);
    defer frame.deinit(allocator);

    const m = try compareFrameAgainstFfmpeg(allocator, io, "tests/fixtures/thumb_av1_8bit.mkv", &frame);
    std.debug.print("\n[AV1 8-bit thumb_av1_8bit] Y PSNR={d:.2} dB (r={d:.6}), U PSNR={d:.2} dB, V PSNR={d:.2} dB\n", .{
        m.psnr_y, m.corr_y, m.psnr_u, m.psnr_v,
    });
    try std.testing.expect(m.psnr_y > 38.0);
    try std.testing.expect(m.corr_y > 0.995);
}

test "Video AV1 10-bit (thumb_av1_10bit.mkv) pixel accuracy vs FFmpeg" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_av1_10bit.mkv", 1);
    defer sampled.deinit(allocator);
    var frame = try av1.decodeIframe(allocator, sampled.extradata, sampled.packets[0]);
    defer frame.deinit(allocator);

    const m = try compareFrameAgainstFfmpeg(allocator, io, "tests/fixtures/thumb_av1_10bit.mkv", &frame);
    std.debug.print("\n[AV1 10-bit thumb_av1_10bit] Y PSNR={d:.2} dB (r={d:.6}), U PSNR={d:.2} dB, V PSNR={d:.2} dB\n", .{
        m.psnr_y, m.corr_y, m.psnr_u, m.psnr_v,
    });
    try std.testing.expect(m.psnr_y > 38.0);
    try std.testing.expect(m.corr_y > 0.995);
}

test "Video HEVC Main 10 open-GOP CRA (inline RPS) decodes & thumbnails" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();

    var sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_hevc_cra_main10.mkv", 4);
    defer sampled.deinit(allocator);
    try std.testing.expectEqual(sampler.VideoCodec.hevc, sampled.codec);
    try std.testing.expect(sampled.packets.len >= 1);

    // Ensure every sampled keyframe (including open-GOP CRA nal_unit_type=21 with inline RPS) decodes cleanly.
    for (sampled.packets) |pkt| {
        var frame = try hevc.decodeIframe(allocator, sampled.extradata, pkt);
        defer frame.deinit(allocator);
        try std.testing.expectEqual(@as(usize, 320), frame.width);
        try std.testing.expectEqual(@as(usize, 180), frame.height);
        try std.testing.expectEqual(@as(u8, 10), frame.bit_depth);
    }

    const out_path = "tmp/test_thumb_hevc_cra_poster.jpg";
    defer cwd.deleteFile(io, out_path) catch {};
    try thumbnailer.extractThumbnail(io, allocator, "tests/fixtures/thumb_hevc_cra_main10.mkv", .poster_2_3, out_path);
    const bytes = try cwd.readFileAlloc(io, out_path, allocator, .limited(2 * 1024 * 1024));
    defer allocator.free(bytes);
    const dims = try parseJpegSof0Dimensions(bytes);
    try std.testing.expectEqual(@as(u16, 684), dims.width);
    try std.testing.expectEqual(@as(u16, 1026), dims.height);
}

test "Video benchmark: H.264 / HEVC / AV1 + image pipeline" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();

    std.debug.print("\n=== VIDEO & IMAGE PIPELINE BENCHMARK ===\n", .{});

    // 1. H.264 High decodeIframe
    {
        var sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_h264_high.mkv", 1);
        defer sampled.deinit(allocator);
        const iters: usize = 10;
        const t0 = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| {
            var frame = try h264.decodeIframe(allocator, sampled.extradata, sampled.packets[0]);
            frame.deinit(allocator);
        }
        const us = t0.durationTo(std.Io.Timestamp.now(io, .awake)).toMicroseconds();
        std.debug.print("  H.264 High decodeIframe:     {d:.3} ms/frame\n", .{@as(f64, @floatFromInt(us)) / (1000.0 * @as(f64, iters))});
    }

    // 2. HEVC Main 10 decodeIframe
    var hevc_sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_hevc_main10.mkv", 1);
    defer hevc_sampled.deinit(allocator);
    {
        const iters: usize = 10;
        const t0 = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| {
            var frame = try hevc.decodeIframe(allocator, hevc_sampled.extradata, hevc_sampled.packets[0]);
            frame.deinit(allocator);
        }
        const us = t0.durationTo(std.Io.Timestamp.now(io, .awake)).toMicroseconds();
        std.debug.print("  HEVC Main10 decodeIframe:    {d:.3} ms/frame\n", .{@as(f64, @floatFromInt(us)) / (1000.0 * @as(f64, iters))});
    }

    // 3. HEVC CRA Main 10 decodeIframe
    {
        var sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_hevc_cra_main10.mkv", 4);
        defer sampled.deinit(allocator);
        const pkt = sampled.packets[sampled.packets.len - 1];
        const iters: usize = 10;
        const t0 = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| {
            var frame = try hevc.decodeIframe(allocator, sampled.extradata, pkt);
            frame.deinit(allocator);
        }
        const us = t0.durationTo(std.Io.Timestamp.now(io, .awake)).toMicroseconds();
        std.debug.print("  HEVC CRA10 decodeIframe:     {d:.3} ms/frame\n", .{@as(f64, @floatFromInt(us)) / (1000.0 * @as(f64, iters))});
    }

    // 4. AV1 10-bit (av1_10bit_aac.mkv) decodeIframe
    {
        var sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/av1_10bit_aac.mkv", 1);
        defer sampled.deinit(allocator);
        const iters: usize = 10;
        const t0 = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| {
            var frame = try av1.decodeIframe(allocator, sampled.extradata, sampled.packets[0]);
            frame.deinit(allocator);
        }
        const us = t0.durationTo(std.Io.Timestamp.now(io, .awake)).toMicroseconds();
        std.debug.print("  AV1 10b (aac) decodeIframe:  {d:.3} ms/frame\n", .{@as(f64, @floatFromInt(us)) / (1000.0 * @as(f64, iters))});
    }

    // 5. AV1 10-bit (thumb_av1_10bit.mkv) decodeIframe
    {
        var sampled = try sampler.sampleKeyframes(allocator, io, "tests/fixtures/thumb_av1_10bit.mkv", 1);
        defer sampled.deinit(allocator);
        const iters: usize = 10;
        const t0 = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| {
            var frame = try av1.decodeIframe(allocator, sampled.extradata, sampled.packets[0]);
            frame.deinit(allocator);
        }
        const us = t0.durationTo(std.Io.Timestamp.now(io, .awake)).toMicroseconds();
        std.debug.print("  AV1 10b (thumb) decodeIframe:{d:.3} ms/frame\n", .{@as(f64, @floatFromInt(us)) / (1000.0 * @as(f64, iters))});
    }

    // 6-8. Image pipeline: toRgb24, cropAndScale, encodeBaselineJpeg
    {
        var frame = try hevc.decodeIframe(allocator, hevc_sampled.extradata, hevc_sampled.packets[0]);
        defer frame.deinit(allocator);

        const rgb_iters: usize = 10;
        const t_rgb = std.Io.Timestamp.now(io, .awake);
        for (0..rgb_iters) |_| {
            var rgb = try frame.toRgb24(allocator);
            rgb.deinit(allocator);
        }
        const rgb_us = t_rgb.durationTo(std.Io.Timestamp.now(io, .awake)).toMicroseconds();
        std.debug.print("  YuvFrame.toRgb24 (10x):      {d:.3} ms total\n", .{@as(f64, @floatFromInt(rgb_us)) / 1000.0});

        var rgb_once = try frame.toRgb24(allocator);
        defer rgb_once.deinit(allocator);

        const img_iters: usize = 5;
        const t_scale = std.Io.Timestamp.now(io, .awake);
        for (0..img_iters) |_| {
            var scaled = try scaler.cropAndScale(allocator, &rgb_once, 684, 1026);
            scaled.deinit(allocator);
        }
        const scale_us = t_scale.durationTo(std.Io.Timestamp.now(io, .awake)).toMicroseconds();
        std.debug.print("  cropAndScale (320x180->2x):  {d:.3} ms/op\n", .{@as(f64, @floatFromInt(scale_us)) / (1000.0 * @as(f64, img_iters))});

        var scaled_once = try scaler.cropAndScale(allocator, &rgb_once, 684, 1026);
        defer scaled_once.deinit(allocator);

        const t_jpg = std.Io.Timestamp.now(io, .awake);
        for (0..img_iters) |_| {
            const bytes = try jpeg.encodeBaselineJpeg(allocator, &scaled_once, thumbnailer.DEFAULT_JPEG_QUALITY);
            allocator.free(bytes);
        }
        const jpg_us = t_jpg.durationTo(std.Io.Timestamp.now(io, .awake)).toMicroseconds();
        std.debug.print("  encodeBaselineJpeg (q82):    {d:.3} ms/op\n", .{@as(f64, @floatFromInt(jpg_us)) / (1000.0 * @as(f64, img_iters))});
    }

    // 9. E2E thumbnailer
    const e2e_cases = [_]struct { label: []const u8, src: [:0]const u8, dst: []const u8 }{
        .{ .label = "H.264", .src = "tests/fixtures/thumb_h264_high.mkv", .dst = "tmp/bench_h264.jpg" },
        .{ .label = "HEVC10", .src = "tests/fixtures/thumb_hevc_main10.mkv", .dst = "tmp/bench_hevc10.jpg" },
        .{ .label = "AV1_10", .src = "tests/fixtures/thumb_av1_10bit.mkv", .dst = "tmp/bench_av1_10.jpg" },
    };
    for (e2e_cases) |c| {
        defer cwd.deleteFile(io, c.dst) catch {};
        const iters: usize = 3;
        const t0 = std.Io.Timestamp.now(io, .awake);
        for (0..iters) |_| {
            try thumbnailer.extractThumbnail(io, allocator, c.src, .poster_2_3, c.dst);
        }
        const us = t0.durationTo(std.Io.Timestamp.now(io, .awake)).toMicroseconds();
        std.debug.print("  E2E thumb ({s}):          {d:.3} ms/run\n", .{ c.label, @as(f64, @floatFromInt(us)) / (1000.0 * @as(f64, iters)) });
    }
    _ = selector;
}
