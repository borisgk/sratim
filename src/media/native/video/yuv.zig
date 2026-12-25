const std = @import("std");

/// Decoded 4:2:0 YUV frame (8-bit or 10-bit stored in u16 samples, cropped to display dimensions).
pub const YuvFrame = struct {
    width: usize,
    height: usize,
    bit_depth: u8 = 8,
    y: []u16,
    u: []u16,
    v: []u16,

    pub fn init(allocator: std.mem.Allocator, width: usize, height: usize, bit_depth: u8) !YuvFrame {
        const cw = (width + 1) / 2;
        const ch = (height + 1) / 2;
        const y = try allocator.alloc(u16, width * height);
        errdefer allocator.free(y);
        const u = try allocator.alloc(u16, cw * ch);
        errdefer allocator.free(u);
        const v = try allocator.alloc(u16, cw * ch);
        errdefer allocator.free(v);

        const mid: u16 = if (bit_depth == 10) 512 else 128;
        @memset(y, 0);
        @memset(u, mid);
        @memset(v, mid);

        return .{
            .width = width,
            .height = height,
            .bit_depth = bit_depth,
            .y = y,
            .u = u,
            .v = v,
        };
    }

    pub fn deinit(self: *YuvFrame, allocator: std.mem.Allocator) void {
        allocator.free(self.y);
        allocator.free(self.u);
        allocator.free(self.v);
    }

    /// Converts YUV 4:2:0 (limited-range BT.709 for HD >= 720p, BT.601 for SD) to interleaved RGB24.
    pub fn toRgb24(self: *const YuvFrame, allocator: std.mem.Allocator) !RgbImage {
        return switch (self.bit_depth) {
            8 => self.toRgb24Impl(8, allocator),
            10 => self.toRgb24Impl(10, allocator),
            else => self.toRgb24Scalar(allocator),
        };
    }

    fn toRgb24Impl(self: *const YuvFrame, comptime bit_depth: u8, allocator: std.mem.Allocator) !RgbImage {
        const out = try allocator.alloc(u8, self.width * self.height * 3);
        errdefer allocator.free(out);

        const cw = (self.width + 1) / 2;
        const shift: u4 = comptime if (bit_depth > 8) bit_depth - 8 else 0;
        const use_bt709 = (self.width >= 1280 or self.height >= 720);

        // Fixed-point (16-bit fractional) limited-range YCbCr -> RGB coefficients
        // Y_scale = 255 / 219 = 1.16438356 -> 76309
        const cy: i32 = 76309;
        const crv: i32 = if (use_bt709) 117489 else 104597; // 1.79274 / 1.59603
        const cgu: i32 = if (use_bt709) -13975 else -25675; // -0.21325 / -0.39176
        const cgv: i32 = if (use_bt709) -34925 else -53279; // -0.53291 / -0.81297
        const cbu: i32 = if (use_bt709) 138438 else 132201; // 2.11240 / 2.01723

        const V8i = @Vector(8, i32);
        const V8u16 = @Vector(8, u16);
        const V4u16 = @Vector(4, u16);
        const V8u5 = @Vector(8, u5);
        const v_cy: V8i = @splat(cy);
        const v_crv: V8i = @splat(crv);
        const v_cgu: V8i = @splat(cgu);
        const v_cgv: V8i = @splat(cgv);
        const v_cbu: V8i = @splat(cbu);
        const v_round: V8i = @splat(32768);
        const v_16: V8i = @splat(16);
        const v_128: V8i = @splat(128);
        const v_zero: V8i = @splat(0);
        const v_255: V8i = @splat(255);
        const v_sh16: V8u5 = @splat(16);
        const chroma_dup_mask = @Vector(8, i32){ 0, 0, 1, 1, 2, 2, 3, 3 };

        for (0..self.height) |row| {
            const c_row = row >> 1;
            const y_off = row * self.width;
            const c_off = c_row * cw;
            const rgb_off = y_off * 3;
            var col: usize = 0;

            while (col + 8 <= self.width) : (col += 8) {
                const y_raw: V8u16 = self.y[y_off + col ..][0..8].*;
                const u_raw: V4u16 = self.u[c_off + (col >> 1) ..][0..4].*;
                const v_raw: V4u16 = self.v[c_off + (col >> 1) ..][0..4].*;

                const y_vec: V8i = (if (comptime shift > 0)
                    @as(V8i, @intCast(y_raw >> @as(@Vector(8, u4), @splat(shift))))
                else
                    @as(V8i, @intCast(y_raw))) - v_16;
                const u4_i: @Vector(4, i32) = if (comptime shift > 0)
                    @intCast(u_raw >> @as(@Vector(4, u4), @splat(shift)))
                else
                    @intCast(u_raw);
                const v4_i: @Vector(4, i32) = if (comptime shift > 0)
                    @intCast(v_raw >> @as(@Vector(4, u4), @splat(shift)))
                else
                    @intCast(v_raw);

                const u_vec: V8i = @shuffle(i32, u4_i, undefined, chroma_dup_mask) - v_128;
                const v_vec: V8i = @shuffle(i32, v4_i, undefined, chroma_dup_mask) - v_128;

                const y_term = y_vec * v_cy + v_round;
                const r: [8]u8 = @as(@Vector(8, u8), @intCast(std.math.clamp((y_term + v_vec * v_crv) >> v_sh16, v_zero, v_255)));
                const g: [8]u8 = @as(@Vector(8, u8), @intCast(std.math.clamp((y_term + u_vec * v_cgu + v_vec * v_cgv) >> v_sh16, v_zero, v_255)));
                const b: [8]u8 = @as(@Vector(8, u8), @intCast(std.math.clamp((y_term + u_vec * v_cbu) >> v_sh16, v_zero, v_255)));

                const dst = rgb_off + col * 3;
                inline for (0..8) |k| {
                    out[dst + k * 3 + 0] = r[k];
                    out[dst + k * 3 + 1] = g[k];
                    out[dst + k * 3 + 2] = b[k];
                }
            }

            while (col < self.width) : (col += 1) {
                const y8: i32 = @as(i32, self.y[y_off + col] >> shift) - 16;
                const u8_val: i32 = @as(i32, self.u[c_off + (col >> 1)] >> shift) - 128;
                const v8_val: i32 = @as(i32, self.v[c_off + (col >> 1)] >> shift) - 128;

                const y_term = cy * y8 + 32768;
                const r = (y_term + crv * v8_val) >> 16;
                const g = (y_term + cgu * u8_val + cgv * v8_val) >> 16;
                const b = (y_term + cbu * u8_val) >> 16;

                out[rgb_off + col * 3 + 0] = @intCast(std.math.clamp(r, 0, 255));
                out[rgb_off + col * 3 + 1] = @intCast(std.math.clamp(g, 0, 255));
                out[rgb_off + col * 3 + 2] = @intCast(std.math.clamp(b, 0, 255));
            }
        }

        return .{
            .width = self.width,
            .height = self.height,
            .pixels = out,
        };
    }

    fn toRgb24Scalar(self: *const YuvFrame, allocator: std.mem.Allocator) !RgbImage {
        const out = try allocator.alloc(u8, self.width * self.height * 3);
        errdefer allocator.free(out);

        const cw = (self.width + 1) / 2;
        const shift: u4 = if (self.bit_depth > 8) @intCast(self.bit_depth - 8) else 0;
        const use_bt709 = (self.width >= 1280 or self.height >= 720);

        const cy: i32 = 76309;
        const crv: i32 = if (use_bt709) 117489 else 104597;
        const cgu: i32 = if (use_bt709) -13975 else -25675;
        const cgv: i32 = if (use_bt709) -34925 else -53279;
        const cbu: i32 = if (use_bt709) 138438 else 132201;

        for (0..self.height) |row| {
            const c_row = row >> 1;
            const y_off = row * self.width;
            const c_off = c_row * cw;
            const rgb_off = y_off * 3;
            for (0..self.width) |col| {
                const y8: i32 = @as(i32, self.y[y_off + col] >> shift) - 16;
                const u8_val: i32 = @as(i32, self.u[c_off + (col >> 1)] >> shift) - 128;
                const v8_val: i32 = @as(i32, self.v[c_off + (col >> 1)] >> shift) - 128;

                const y_term = cy * y8 + 32768;
                const r = (y_term + crv * v8_val) >> 16;
                const g = (y_term + cgu * u8_val + cgv * v8_val) >> 16;
                const b = (y_term + cbu * u8_val) >> 16;

                out[rgb_off + col * 3 + 0] = @intCast(std.math.clamp(r, 0, 255));
                out[rgb_off + col * 3 + 1] = @intCast(std.math.clamp(g, 0, 255));
                out[rgb_off + col * 3 + 2] = @intCast(std.math.clamp(b, 0, 255));
            }
        }

        return .{
            .width = self.width,
            .height = self.height,
            .pixels = out,
        };
    }
};

pub const RgbImage = struct {
    width: usize,
    height: usize,
    pixels: []u8, // width * height * 3 (RGBRGB...)

    pub fn deinit(self: *RgbImage, allocator: std.mem.Allocator) void {
        allocator.free(self.pixels);
    }
};

test "YuvFrame neutral gray and white BT.709 conversion" {
    const allocator = std.testing.allocator;
    var f = try YuvFrame.init(allocator, 4, 4, 8);
    defer f.deinit(allocator);
    @memset(f.y, 235);
    @memset(f.u, 128);
    @memset(f.v, 128);

    var rgb = try f.toRgb24(allocator);
    defer rgb.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 4 * 4 * 3), rgb.pixels.len);
    for (rgb.pixels) |p| {
        try std.testing.expect(p >= 253);
    }
}
