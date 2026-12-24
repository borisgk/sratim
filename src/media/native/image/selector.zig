const std = @import("std");
const yuv = @import("../video/yuv.zig");
const RgbImage = yuv.RgbImage;

pub const FrameMetrics = struct {
    hist: [3][256]f64,
    mean_luma: f64,
    luma_stddev: f64,
    sharpness: f64,
    is_usable: bool,
};

/// Computes RGB 3x256 normalized histograms, luminance statistics, and Laplacian edge sharpness
/// for a candidate frame (sampled on a strided grid for speed).
pub fn analyzeFrame(img: *const RgbImage) FrameMetrics {
    var hist: [3][256]f64 = @splat(@splat(0.0));
    if (img.width == 0 or img.height == 0) {
        return .{ .hist = hist, .mean_luma = 0, .luma_stddev = 0, .sharpness = 0, .is_usable = false };
    }

    // Stride to ~160px on the long axis so analysis is < 1ms even on 4K frames
    const stride: usize = @max(1, @max(img.width, img.height) / 160);
    var count: f64 = 0.0;
    var sum_y: f64 = 0.0;
    var sum_y2: f64 = 0.0;
    var edge_sum: f64 = 0.0;
    var edge_cnt: f64 = 0.0;

    var y: usize = 0;
    while (y < img.height) : (y += stride) {
        var x: usize = 0;
        while (x < img.width) : (x += stride) {
            const idx = (y * img.width + x) * 3;
            const r = img.pixels[idx + 0];
            const g = img.pixels[idx + 1];
            const b = img.pixels[idx + 2];
            hist[0][r] += 1.0;
            hist[1][g] += 1.0;
            hist[2][b] += 1.0;

            const luma = 0.299 * @as(f64, @floatFromInt(r)) +
                0.587 * @as(f64, @floatFromInt(g)) +
                0.114 * @as(f64, @floatFromInt(b));
            sum_y += luma;
            sum_y2 += luma * luma;
            count += 1.0;

            // Simple 4-neighbor Laplacian gradient for sharpness tie-breaker
            if (x >= stride and x + stride < img.width and y >= stride and y + stride < img.height) {
                const l_idx = (y * img.width + (x - stride)) * 3;
                const r_idx = (y * img.width + (x + stride)) * 3;
                const u_idx = ((y - stride) * img.width + x) * 3;
                const d_idx = ((y + stride) * img.width + x) * 3;
                const lap = @abs(4.0 * @as(f64, @floatFromInt(g)) -
                    @as(f64, @floatFromInt(img.pixels[l_idx + 1])) -
                    @as(f64, @floatFromInt(img.pixels[r_idx + 1])) -
                    @as(f64, @floatFromInt(img.pixels[u_idx + 1])) -
                    @as(f64, @floatFromInt(img.pixels[d_idx + 1])));
                edge_sum += lap;
                edge_cnt += 1.0;
            }
        }
    }

    if (count > 0.0) {
        for (0..3) |c| {
            for (0..256) |bin| {
                hist[c][bin] /= count;
            }
        }
    }

    const mean_luma = if (count > 0.0) sum_y / count else 0.0;
    const variance = if (count > 0.0) @max(0.0, (sum_y2 / count) - mean_luma * mean_luma) else 0.0;
    const stddev = std.math.sqrt(variance);
    const sharpness = if (edge_cnt > 0.0) edge_sum / edge_cnt else 0.0;

    // Reject near-black frames, near-white flashes, and solid/flat cards
    const is_usable = (mean_luma >= 18.0 and mean_luma <= 238.0 and stddev >= 14.0);

    return .{
        .hist = hist,
        .mean_luma = mean_luma,
        .luma_stddev = stddev,
        .sharpness = sharpness,
        .is_usable = is_usable,
    };
}

/// Selects the best representative frame index from `frames` using FFmpeg's `vf_thumbnail`
/// RGB histogram mean-distance algorithm + black/flat rejection + sharpness tie-breaker.
pub fn selectBestFrameIndex(allocator: std.mem.Allocator, frames: []const RgbImage) !usize {
    if (frames.len == 0) return error.NoCandidateFrames;
    if (frames.len == 1) return 0;

    const metrics = try allocator.alloc(FrameMetrics, frames.len);
    defer allocator.free(metrics);

    var usable_count: usize = 0;
    for (frames, 0..) |*f, i| {
        metrics[i] = analyzeFrame(f);
        if (metrics[i].is_usable) usable_count += 1;
    }

    // Compute average RGB histogram across usable frames (or all frames if none passed threshold)
    const use_only_usable = (usable_count > 0);
    var avg_hist: [3][256]f64 = @splat(@splat(0.0));
    var denom: f64 = 0.0;
    for (metrics) |*m| {
        if (use_only_usable and !m.is_usable) continue;
        for (0..3) |c| {
            for (0..256) |b| {
                avg_hist[c][b] += m.hist[c][b];
            }
        }
        denom += 1.0;
    }
    if (denom > 0.0) {
        for (0..3) |c| {
            for (0..256) |b| {
                avg_hist[c][b] /= denom;
            }
        }
    }

    // Find max sharpness for subtle tie-breaker normalization
    var max_sharp: f64 = 1.0;
    for (metrics) |*m| {
        if (use_only_usable and !m.is_usable) continue;
        if (m.sharpness > max_sharp) max_sharp = m.sharpness;
    }

    var best_idx: usize = 0;
    var best_score: f64 = std.math.inf(f64);
    for (metrics, 0..) |*m, i| {
        if (use_only_usable and !m.is_usable) continue;

        // Squared Euclidean distance to mean RGB histogram (FFmpeg vf_thumbnail rms_error)
        var dist_sq: f64 = 0.0;
        for (0..3) |c| {
            for (0..256) |b| {
                const d = m.hist[c][b] - avg_hist[c][b];
                dist_sq += d * d;
            }
        }
        const rms_dist = std.math.sqrt(dist_sq);
        // Prefer sharper frames slightly when histogram distances are close
        const sharpness_bonus = 0.015 * (m.sharpness / max_sharp);
        const score = rms_dist - sharpness_bonus;
        if (score < best_score) {
            best_score = score;
            best_idx = i;
        }
    }

    return best_idx;
}

test "selectBestFrameIndex rejects black and flat frames and picks representative detailed frame" {
    const allocator = std.testing.allocator;
    const w: usize = 32;
    const h: usize = 32;

    // Frame 0: solid black
    const p0 = try allocator.alloc(u8, w * h * 3);
    defer allocator.free(p0);
    @memset(p0, 2);

    // Frame 1: solid flat gray
    const p1 = try allocator.alloc(u8, w * h * 3);
    defer allocator.free(p1);
    @memset(p1, 128);

    // Frame 2: rich checkerboard scene
    const p2 = try allocator.alloc(u8, w * h * 3);
    defer allocator.free(p2);
    for (0..h) |y| {
        for (0..w) |x| {
            const idx = (y * w + x) * 3;
            const bright = ((x / 4 + y / 4) % 2) == 0;
            p2[idx + 0] = if (bright) 210 else 40;
            p2[idx + 1] = if (bright) 180 else 60;
            p2[idx + 2] = if (bright) 140 else 90;
        }
    }

    const frames = [_]RgbImage{
        .{ .width = w, .height = h, .pixels = p0 },
        .{ .width = w, .height = h, .pixels = p1 },
        .{ .width = w, .height = h, .pixels = p2 },
    };

    const best = try selectBestFrameIndex(allocator, &frames);
    try std.testing.expectEqual(@as(usize, 2), best);
}
