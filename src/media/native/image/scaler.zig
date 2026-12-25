const std = @import("std");
const yuv = @import("../video/yuv.zig");
const RgbImage = yuv.RgbImage;

pub const TargetAspect = enum {
    poster_2_3, // 684 x 1026 (Movies, Shows, .Other)
    still_16_9, // 960 x 540 (Episodes)

    pub fn dimensions(self: TargetAspect) struct { width: usize, height: usize } {
        return switch (self) {
            .poster_2_3 => .{ .width = 684, .height = 1026 },
            .still_16_9 => .{ .width = 960, .height = 540 },
        };
    }
};

/// Center-crops `src` to match the aspect ratio of `(dst_w, dst_h)` and downscales/upscales
/// using box-filtered area averaging (when downscaling) or bilinear interpolation (when upscaling).
pub fn cropAndScale(
    allocator: std.mem.Allocator,
    src: *const RgbImage,
    dst_w: usize,
    dst_h: usize,
) !RgbImage {
    if (src.width == 0 or src.height == 0 or dst_w == 0 or dst_h == 0) {
        return error.InvalidDimensions;
    }

    const out = try allocator.alloc(u8, dst_w * dst_h * 3);
    errdefer allocator.free(out);

    // Compute largest centered crop rectangle inside src with aspect dst_w / dst_h
    const src_w_f: f64 = @floatFromInt(src.width);
    const src_h_f: f64 = @floatFromInt(src.height);
    const dst_aspect: f64 = @as(f64, @floatFromInt(dst_w)) / @as(f64, @floatFromInt(dst_h));
    const src_aspect: f64 = src_w_f / src_h_f;

    var crop_x: f64 = 0.0;
    var crop_y: f64 = 0.0;
    var crop_w: f64 = src_w_f;
    var crop_h: f64 = src_h_f;

    if (src_aspect > dst_aspect) {
        // Source is wider than target -> crop left & right
        crop_w = src_h_f * dst_aspect;
        crop_x = (src_w_f - crop_w) * 0.5;
    } else if (src_aspect < dst_aspect) {
        // Source is taller than target -> crop top & bottom
        crop_h = src_w_f / dst_aspect;
        crop_y = (src_h_f - crop_h) * 0.5;
    }

    const scale_x = crop_w / @as(f64, @floatFromInt(dst_w));
    const scale_y = crop_h / @as(f64, @floatFromInt(dst_h));

    if (scale_x >= 1.5 or scale_y >= 1.5) {
        // Area/box average downscaling for crisp anti-aliased thumbnails
        var sx0_stack: [4096]usize = undefined;
        var sx1_stack: [4096]usize = undefined;
        const heap_x0 = if (dst_w > sx0_stack.len) try allocator.alloc(usize, dst_w) else null;
        defer if (heap_x0) |buf| allocator.free(buf);
        const heap_x1 = if (dst_w > sx1_stack.len) try allocator.alloc(usize, dst_w) else null;
        defer if (heap_x1) |buf| allocator.free(buf);
        const sx0_lut = if (heap_x0) |buf| buf else sx0_stack[0..dst_w];
        const sx1_lut = if (heap_x1) |buf| buf else sx1_stack[0..dst_w];

        for (0..dst_w) |dx| {
            const sx0_f = crop_x + @as(f64, @floatFromInt(dx)) * scale_x;
            const sx1_f = crop_x + @as(f64, @floatFromInt(dx + 1)) * scale_x;
            const sx0: usize = @min(src.width - 1, @as(usize, @intFromFloat(@max(0.0, @floor(sx0_f)))));
            const sx1: usize = @min(src.width, @max(sx0 + 1, @as(usize, @intFromFloat(@ceil(sx1_f)))));
            sx0_lut[dx] = sx0;
            sx1_lut[dx] = sx1;
        }

        for (0..dst_h) |dy| {
            const sy0_f = crop_y + @as(f64, @floatFromInt(dy)) * scale_y;
            const sy1_f = crop_y + @as(f64, @floatFromInt(dy + 1)) * scale_y;
            const sy0: usize = @min(src.height - 1, @as(usize, @intFromFloat(@max(0.0, @floor(sy0_f)))));
            const sy1: usize = @min(src.height, @max(sy0 + 1, @as(usize, @intFromFloat(@ceil(sy1_f)))));

            for (0..dst_w) |dx| {
                const sx0 = sx0_lut[dx];
                const sx1 = sx1_lut[dx];

                var sum_r: u64 = 0;
                var sum_g: u64 = 0;
                var sum_b: u64 = 0;
                var count: u64 = 0;
                var sy = sy0;
                while (sy < sy1) : (sy += 1) {
                    const row_off = sy * src.width * 3;
                    var sx = sx0;
                    while (sx < sx1) : (sx += 1) {
                        sum_r += src.pixels[row_off + sx * 3 + 0];
                        sum_g += src.pixels[row_off + sx * 3 + 1];
                        sum_b += src.pixels[row_off + sx * 3 + 2];
                        count += 1;
                    }
                }
                const dst_idx = (dy * dst_w + dx) * 3;
                out[dst_idx + 0] = @intCast((sum_r + count / 2) / count);
                out[dst_idx + 1] = @intCast((sum_g + count / 2) / count);
                out[dst_idx + 2] = @intCast((sum_b + count / 2) / count);
            }
        }
    } else {
        // Bilinear interpolation in Q12 fixed-point with precomputed X LUTs
        var x0_stack: [4096]usize = undefined;
        var x1_stack: [4096]usize = undefined;
        var fx_stack: [4096]u16 = undefined;
        const heap_x0 = if (dst_w > x0_stack.len) try allocator.alloc(usize, dst_w) else null;
        defer if (heap_x0) |buf| allocator.free(buf);
        const heap_x1 = if (dst_w > x1_stack.len) try allocator.alloc(usize, dst_w) else null;
        defer if (heap_x1) |buf| allocator.free(buf);
        const heap_fx = if (dst_w > fx_stack.len) try allocator.alloc(u16, dst_w) else null;
        defer if (heap_fx) |buf| allocator.free(buf);
        const x0_lut = if (heap_x0) |buf| buf else x0_stack[0..dst_w];
        const x1_lut = if (heap_x1) |buf| buf else x1_stack[0..dst_w];
        const fx_q12_lut = if (heap_fx) |buf| buf else fx_stack[0..dst_w];

        for (0..dst_w) |dx| {
            const sx_f = crop_x + (@as(f64, @floatFromInt(dx)) + 0.5) * scale_x - 0.5;
            const sx_clamped = std.math.clamp(sx_f, 0.0, src_w_f - 1.0);
            const x0: usize = @intFromFloat(@floor(sx_clamped));
            const x1: usize = @min(src.width - 1, x0 + 1);
            const fx: f64 = sx_clamped - @as(f64, @floatFromInt(x0));
            x0_lut[dx] = x0 * 3;
            x1_lut[dx] = x1 * 3;
            fx_q12_lut[dx] = @intFromFloat(@round(fx * 4096.0));
        }

        const src_stride = src.width * 3;
        for (0..dst_h) |dy| {
            const sy_f = crop_y + (@as(f64, @floatFromInt(dy)) + 0.5) * scale_y - 0.5;
            const sy_clamped = std.math.clamp(sy_f, 0.0, src_h_f - 1.0);
            const y0: usize = @intFromFloat(@floor(sy_clamped));
            const y1: usize = @min(src.height - 1, y0 + 1);
            const fy_f: f64 = sy_clamped - @as(f64, @floatFromInt(y0));
            const fy: u32 = @intFromFloat(@round(fy_f * 4096.0));
            const inv_fy: u32 = 4096 - fy;

            const row0_off = y0 * src_stride;
            const row1_off = y1 * src_stride;
            const dst_row_off = dy * dst_w * 3;

            for (0..dst_w) |dx| {
                const fx: u32 = fx_q12_lut[dx];
                const inv_fx: u32 = 4096 - fx;
                const x0_off = x0_lut[dx];
                const x1_off = x1_lut[dx];

                const idx00 = row0_off + x0_off;
                const idx10 = row0_off + x1_off;
                const idx01 = row1_off + x0_off;
                const idx11 = row1_off + x1_off;
                const dst_idx = dst_row_off + dx * 3;

                inline for (0..3) |c| {
                    const top: u32 = @as(u32, src.pixels[idx00 + c]) * inv_fx + @as(u32, src.pixels[idx10 + c]) * fx;
                    const bot: u32 = @as(u32, src.pixels[idx01 + c]) * inv_fx + @as(u32, src.pixels[idx11 + c]) * fx;
                    out[dst_idx + c] = @intCast((top * inv_fy + bot * fy + (1 << 23)) >> 24);
                }
            }
        }
    }

    return .{
        .width = dst_w,
        .height = dst_h,
        .pixels = out,
    };
}

test "cropAndScale center-crops 16:9 to 2:3 and preserves color" {
    const allocator = std.testing.allocator;
    const pixels = try allocator.alloc(u8, 160 * 90 * 3);
    defer allocator.free(pixels);
    // Left/right margins red, center strip green -> center crop should be green
    for (0..90) |y| {
        for (0..160) |x| {
            const idx = (y * 160 + x) * 3;
            if (x >= 50 and x < 110) {
                pixels[idx + 0] = 20;
                pixels[idx + 1] = 200;
                pixels[idx + 2] = 40;
            } else {
                pixels[idx + 0] = 220;
                pixels[idx + 1] = 10;
                pixels[idx + 2] = 10;
            }
        }
    }
    const src = RgbImage{ .width = 160, .height = 90, .pixels = pixels };
    var dst = try cropAndScale(allocator, &src, 34, 51);
    defer dst.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 34), dst.width);
    try std.testing.expectEqual(@as(usize, 51), dst.height);
    // Center pixel must be green
    const mid = (25 * 34 + 17) * 3;
    try std.testing.expect(dst.pixels[mid + 1] > 180);
    try std.testing.expect(dst.pixels[mid + 0] < 40);
}
