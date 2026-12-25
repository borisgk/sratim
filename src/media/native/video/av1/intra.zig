// Portions derived from VideoLAN dav1d (src/ipred_tmpl.c).
//
// Copyright © 2018-2025, VideoLAN and dav1d authors
// All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
//
// 1. Redistributions of source code must retain the above copyright notice,
//    this list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright notice,
//    this list of conditions and the following disclaimer in the documentation
//    and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
// ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE
// LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
// POSSIBILITY OF SUCH DAMAGE.

const std = @import("std");
const common = @import("../common.zig");
const tables = @import("tables.zig");

pub const DC_PRED: u8 = 0;
pub const VERT_PRED: u8 = 1;
pub const HOR_PRED: u8 = 2;
pub const DIAG_DOWN_LEFT_PRED: u8 = 3;
pub const DIAG_DOWN_RIGHT_PRED: u8 = 4;
pub const VERT_RIGHT_PRED: u8 = 5;
pub const HOR_DOWN_PRED: u8 = 6;
pub const HOR_UP_PRED: u8 = 7;
pub const VERT_LEFT_PRED: u8 = 8;
pub const SMOOTH_PRED: u8 = 9;
pub const SMOOTH_V_PRED: u8 = 10;
pub const SMOOTH_H_PRED: u8 = 11;
pub const PAETH_PRED: u8 = 12;
pub const CFL_PRED: u8 = 13;

const clipSample = common.clipSample;

pub const IntraParams = struct {
    mode: u8,
    angle_delta: i8 = 0, // -3..+3 (for directional modes 1..8)
    filter_intra_mode: ?u3 = null, // 0..4 when use_filter_intra is true
    enable_intra_edge_filter: bool = true,
    is_sm: bool = false,
    has_left: bool = false,
    has_top: bool = false,
    /// Number of valid top pixels starting at x0 (at most w + h, capped by tile/decoded availability)
    top_len: usize = 0,
    /// Number of valid left pixels starting at y0 (at most h + w, capped by tile/decoded availability)
    left_len: usize = 0,
    /// Total valid top-right pixels available starting at x0 + w (0 if !has_top or top-right undecoded)
    tr_len: usize = 0,
    /// Total valid bottom-left pixels available starting at y0 + h (0 if !has_left or bottom-left undecoded)
    bl_len: usize = 0,
};

/// Exact match to dav1d `get_filter_strength` (`src/ipred_tmpl.c`).
fn getFilterStrength(wh: usize, angle: i32, is_sm: bool) u2 {
    if (is_sm) {
        if (wh <= 8) {
            if (angle >= 64) return 2;
            if (angle >= 40) return 1;
        } else if (wh <= 16) {
            if (angle >= 48) return 2;
            if (angle >= 20) return 1;
        } else if (wh <= 24) {
            if (angle >= 4) return 3;
        } else {
            return 3;
        }
    } else {
        if (wh <= 8) {
            if (angle >= 56) return 1;
        } else if (wh <= 16) {
            if (angle >= 40) return 1;
        } else if (wh <= 24) {
            if (angle >= 32) return 3;
            if (angle >= 16) return 2;
            if (angle >= 8) return 1;
        } else if (wh <= 32) {
            if (angle >= 32) return 3;
            if (angle >= 4) return 2;
            return 1;
        } else {
            return 3;
        }
    }
    return 0;
}

/// Exact match to dav1d `filter_edge` (`src/ipred_tmpl.c`).
fn filterEdge(
    out: []i32,
    sz: usize,
    lim_from: usize,
    lim_to: usize,
    in: []const i32,
    in_base: isize,
    from: isize,
    to: isize,
    strength: u2,
) void {
    const kernels = [3][5]i32{
        .{ 0, 4, 8, 4, 0 },
        .{ 0, 5, 6, 5, 0 },
        .{ 2, 4, 4, 4, 2 },
    };
    const k = &kernels[strength - 1];
    const lo_end = @min(sz, lim_from);
    const hi_end = @min(sz, lim_to);

    var i: usize = 0;
    while (i < lo_end) : (i += 1) {
        const idx = std.math.clamp(@as(isize, @intCast(i)), from, to - 1);
        out[i] = in[@intCast(in_base + idx)];
    }
    while (i < hi_end) : (i += 1) {
        var s: i32 = 0;
        for (0..5) |j| {
            const idx = std.math.clamp(@as(isize, @intCast(i)) - 2 + @as(isize, @intCast(j)), from, to - 1);
            s += in[@intCast(in_base + idx)] * k[j];
        }
        out[i] = (s + 8) >> 4;
    }
    while (i < sz) : (i += 1) {
        const idx = std.math.clamp(@as(isize, @intCast(i)), from, to - 1);
        out[i] = in[@intCast(in_base + idx)];
    }
}

/// Exact match to dav1d `get_upsample` (`src/ipred_tmpl.c`).
fn getUpsample(wh: usize, angle: i32, is_sm: bool) bool {
    const limit: usize = @as(usize, 16) >> @intFromBool(is_sm);
    return angle < 40 and wh <= limit;
}

/// Exact match to dav1d `upsample_edge` (`src/ipred_tmpl.c`).
fn upsampleEdge(
    out: []i32,
    hsz: usize,
    in: []const i32,
    in_base: isize,
    from: isize,
    to: isize,
    bit_depth: u8,
) void {
    const max_val: i32 = (@as(i32, 1) << @intCast(bit_depth)) - 1;
    const kernel = [4]i32{ -1, 9, 9, -1 };
    var i: usize = 0;
    while (i + 1 < hsz) : (i += 1) {
        const idx0 = std.math.clamp(@as(isize, @intCast(i)), from, to - 1);
        out[i * 2] = in[@intCast(in_base + idx0)];
        var s: i32 = 0;
        for (0..4) |j| {
            const idx = std.math.clamp(@as(isize, @intCast(i)) + @as(isize, @intCast(j)) - 1, from, to - 1);
            s += in[@intCast(in_base + idx)] * kernel[j];
        }
        out[i * 2 + 1] = std.math.clamp((s + 8) >> 4, 0, max_val);
    }
    const last_idx = std.math.clamp(@as(isize, @intCast(i)), from, to - 1);
    out[i * 2] = in[@intCast(in_base + last_idx)];
}

const ImplMode = enum { dc, dc_top, dc_left, dc_128, v, h, paeth, smooth, smooth_v, smooth_h, z1, z2, z3, filter };
const EDGE_CENTER: usize = 132;

fn resolveImplMode(p: IntraParams) struct { mode: ImplMode, angle: i32 } {
    if (p.filter_intra_mode != null) {
        return .{ .mode = .filter, .angle = 0 };
    }
    return switch (p.mode) {
        DC_PRED => .{
            .mode = if (p.has_left and p.has_top)
                .dc
            else if (p.has_top)
                .dc_top
            else if (p.has_left)
                .dc_left
            else
                .dc_128,
            .angle = 0,
        },
        PAETH_PRED => .{
            .mode = if (p.has_left and p.has_top)
                .paeth
            else if (p.has_top)
                .v
            else if (p.has_left)
                .h
            else
                .dc_128,
            .angle = 0,
        },
        SMOOTH_PRED => .{ .mode = .smooth, .angle = 0 },
        SMOOTH_V_PRED => .{ .mode = .smooth_v, .angle = 0 },
        SMOOTH_H_PRED => .{ .mode = .smooth_h, .angle = 0 },
        1...8 => blk: {
            const angle = tables.INTRA_MODE_ANGLE[p.mode] + @as(i32, p.angle_delta) * 3;
            const m: ImplMode = if (angle <= 90)
                (if (angle < 90 and p.has_top) .z1 else .v)
            else if (angle < 180)
                .z2
            else
                (if (angle > 180 and p.has_left) .z3 else .h);
            break :blk .{ .mode = m, .angle = angle };
        },
        else => .{ .mode = .dc_128, .angle = 0 },
    };
}

/// Builds the unified dav1d-style edge buffer centered at `EDGE_CENTER`:
///   edge[EDGE_CENTER]         = top-left (-1, -1)
///   edge[EDGE_CENTER + 1 + i] = top[i]  for i = 0..w+h-1
///   edge[EDGE_CENTER - 1 - i] = left[i] for i = 0..h+w-1
fn buildIntraEdges(
    plane: []const u16,
    stride: usize,
    x0: usize,
    y0: usize,
    w: usize,
    h: usize,
    bit_depth: u8,
    p: IntraParams,
    eff_mode: ImplMode,
    edge: *[272]i32,
) void {
    const mid: i32 = @as(i32, 1) << @intCast(bit_depth - 1);
    edge.* = @splat(mid);

    const needs_left = switch (eff_mode) {
        .dc, .dc_left, .h, .z2, .z3, .smooth, .smooth_v, .smooth_h, .paeth, .filter => true,
        else => false,
    };
    const needs_top = switch (eff_mode) {
        .dc, .dc_top, .v, .z1, .z2, .smooth, .smooth_v, .smooth_h, .paeth, .filter => true,
        else => false,
    };
    const needs_tl = switch (eff_mode) {
        .z1, .z2, .z3, .paeth, .filter => true,
        else => false,
    };

    if (needs_left) {
        if (p.has_left) {
            const avail_l = @min(h, p.left_len);
            for (0..avail_l) |i| {
                edge[EDGE_CENTER - 1 - i] = plane[(y0 + i) * stride + (x0 - 1)];
            }
            const pad_val = if (avail_l > 0) edge[EDGE_CENTER - avail_l] else mid + 1;
            for (avail_l..h) |i| {
                edge[EDGE_CENTER - 1 - i] = pad_val;
            }
        } else {
            const fill: i32 = if (p.has_top) plane[(y0 - 1) * stride + x0] else mid + 1;
            for (0..h) |i| {
                edge[EDGE_CENTER - 1 - i] = fill;
            }
        }
        if (eff_mode == .z3) {
            const bl_need = @min(w, h);
            const bl_avail = if (p.has_left) @min(bl_need, p.bl_len) else 0;
            for (0..bl_avail) |i| {
                edge[EDGE_CENTER - 1 - h - i] = plane[(y0 + h + i) * stride + (x0 - 1)];
            }
            const pad_val = if (bl_avail > 0) edge[EDGE_CENTER - h - bl_avail] else edge[EDGE_CENTER - h];
            for (bl_avail..bl_need) |i| {
                edge[EDGE_CENTER - 1 - h - i] = pad_val;
            }
        }
    }

    if (needs_top) {
        if (p.has_top) {
            const avail_t = @min(w, p.top_len);
            for (0..avail_t) |i| {
                edge[EDGE_CENTER + 1 + i] = plane[(y0 - 1) * stride + (x0 + i)];
            }
            const pad_val = if (avail_t > 0) edge[EDGE_CENTER + avail_t] else mid - 1;
            for (avail_t..w) |i| {
                edge[EDGE_CENTER + 1 + i] = pad_val;
            }
        } else {
            const fill: i32 = if (p.has_left) plane[y0 * stride + (x0 - 1)] else mid - 1;
            for (0..w) |i| {
                edge[EDGE_CENTER + 1 + i] = fill;
            }
        }
        if (eff_mode == .z1) {
            const tr_need = @min(w, h);
            const tr_avail = if (p.has_top) @min(tr_need, p.tr_len) else 0;
            for (0..tr_avail) |i| {
                edge[EDGE_CENTER + 1 + w + i] = plane[(y0 - 1) * stride + (x0 + w + i)];
            }
            const pad_val = if (tr_avail > 0) edge[EDGE_CENTER + w + tr_avail] else edge[EDGE_CENTER + w];
            for (tr_avail..tr_need) |i| {
                edge[EDGE_CENTER + 1 + w + i] = pad_val;
            }
        }
    }

    if (needs_tl) {
        if (p.has_left) {
            edge[EDGE_CENTER] = if (p.has_top) plane[(y0 - 1) * stride + (x0 - 1)] else plane[y0 * stride + (x0 - 1)];
        } else {
            edge[EDGE_CENTER] = if (p.has_top) plane[(y0 - 1) * stride + x0] else mid;
        }
        if (eff_mode == .z2 and (w + h) >= 24 and p.enable_intra_edge_filter) {
            edge[EDGE_CENTER] = ((edge[EDGE_CENTER - 1] + edge[EDGE_CENTER + 1]) * 5 + edge[EDGE_CENTER] * 6 + 8) >> 4;
        }
    }
}

fn predictFilterIntra(
    plane: []u16,
    stride: usize,
    x0: usize,
    y0: usize,
    w: usize,
    h: usize,
    max_val: i32,
    fi_mode: u3,
    edge: *const [272]i32,
) void {
    const taps = &tables.FILTER_INTRA_TAPS[fi_mode];
    var tmp_block: [64 * 64]i32 = undefined;
    var y: usize = 0;
    while (y < h) : (y += 2) {
        var x: usize = 0;
        while (x < w) : (x += 4) {
            const p0: i32 = if (y == 0) edge[EDGE_CENTER + x] else if (x == 0) edge[EDGE_CENTER - y] else tmp_block[(y - 1) * w + (x - 1)];
            const p1: i32 = if (y == 0) edge[EDGE_CENTER + x + 1] else tmp_block[(y - 1) * w + x];
            const p2: i32 = if (y == 0) edge[EDGE_CENTER + x + 2] else tmp_block[(y - 1) * w + x + 1];
            const p3: i32 = if (y == 0) edge[EDGE_CENTER + x + 3] else tmp_block[(y - 1) * w + x + 2];
            const p4: i32 = if (y == 0) edge[EDGE_CENTER + x + 4] else tmp_block[(y - 1) * w + x + 3];
            const p5: i32 = if (x == 0) edge[EDGE_CENTER - (y + 1)] else tmp_block[y * w + (x - 1)];
            const p6: i32 = if (x == 0) edge[EDGE_CENTER - (y + 2)] else tmp_block[(y + 1) * w + (x - 1)];
            const ref = [7]i32{ p0, p1, p2, p3, p4, p5, p6 };
            for (0..8) |i| {
                var sum: i32 = 0;
                for (0..7) |t| sum += @as(i32, taps[i][t]) * ref[t];
                const val = std.math.clamp((sum + 8) >> 4, 0, max_val);
                const py = y + (i >> 2);
                const px = x + (i & 3);
                tmp_block[py * w + px] = val;
                plane[(y0 + py) * stride + (x0 + px)] = @intCast(val);
            }
        }
    }
}

fn predictDirectionalZ1(
    plane: []u16,
    stride: usize,
    x0: usize,
    y0: usize,
    w: usize,
    h: usize,
    bit_depth: u8,
    angle: i32,
    p: IntraParams,
    edge: *const [272]i32,
) void {
    var dx: i32 = tables.DR_INTRA_DERIVATIVE[@intCast(angle >> 1)];
    var top_out: [128 + 128]i32 = undefined;
    const upsample_above = p.enable_intra_edge_filter and getUpsample(w + h, 90 - angle, p.is_sm);
    const fs_above: u2 = if (!upsample_above and p.enable_intra_edge_filter)
        getFilterStrength(w + h, 90 - angle, p.is_sm)
    else
        0;
    const top_slice: []const i32 = blk: {
        if (upsample_above) {
            upsampleEdge(&top_out, w + h, edge, @intCast(EDGE_CENTER + 1), -1, @intCast(w + @min(w, h)), bit_depth);
            dx <<= 1;
            break :blk top_out[0 .. 2 * (w + h) - 1];
        } else if (fs_above > 0) {
            filterEdge(&top_out, w + h, 0, w + h, edge, @intCast(EDGE_CENTER + 1), -1, @intCast(w + @min(w, h)), fs_above);
            break :blk top_out[0 .. w + h];
        } else {
            break :blk edge[EDGE_CENTER + 1 ..];
        }
    };
    const max_base_x: i32 = if (upsample_above)
        @intCast(2 * (w + h) - 2)
    else if (fs_above > 0)
        @intCast(w + h - 1)
    else
        @intCast(w + @min(w, h) - 1);
    const base_inc: i32 = if (upsample_above) 2 else 1;
    var xpos: i32 = dx;
    for (0..h) |y| {
        const frac: i32 = xpos & 0x3E;
        var base: i32 = xpos >> 6;
        for (0..w) |x| {
            if (base < max_base_x) {
                const b: usize = @intCast(base);
                const v = top_slice[b] * (64 - frac) + top_slice[b + 1] * frac;
                plane[(y0 + y) * stride + (x0 + x)] = clipSample((v + 32) >> 6, bit_depth);
            } else {
                const fill = clipSample(top_slice[@intCast(max_base_x)], bit_depth);
                @memset(plane[(y0 + y) * stride + x0 + x ..][0 .. w - x], fill);
                break;
            }
            base += base_inc;
        }
        xpos += dx;
    }
}

fn predictDirectionalZ2(
    plane: []u16,
    stride: usize,
    x0: usize,
    y0: usize,
    w: usize,
    h: usize,
    bit_depth: u8,
    angle: i32,
    p: IntraParams,
    frame_w: usize,
    frame_h: usize,
    edge: *const [272]i32,
) void {
    const mid: i32 = @as(i32, 1) << @intCast(bit_depth - 1);
    var dy: i32 = tables.DR_INTRA_DERIVATIVE[@intCast((angle - 90) >> 1)];
    var dx: i32 = tables.DR_INTRA_DERIVATIVE[@intCast((180 - angle) >> 1)];
    const upsample_left = p.enable_intra_edge_filter and getUpsample(w + h, 180 - angle, p.is_sm);
    const upsample_above = p.enable_intra_edge_filter and getUpsample(w + h, angle - 90, p.is_sm);
    const max_width: usize = frame_w -| x0;
    const max_height: usize = frame_h -| y0;

    var z2_edge: [260]i32 = @splat(mid);
    const zc: usize = 128;

    if (upsample_above) {
        upsampleEdge(z2_edge[zc..], w + 1, edge, @intCast(EDGE_CENTER), 0, @intCast(w + 1), bit_depth);
        dx <<= 1;
    } else {
        const fs = if (p.enable_intra_edge_filter) getFilterStrength(w + h, angle - 90, p.is_sm) else 0;
        if (fs > 0) {
            filterEdge(z2_edge[zc + 1 ..], w, 0, max_width, edge, @intCast(EDGE_CENTER + 1), -1, @intCast(w), fs);
        } else {
            @memcpy(z2_edge[zc + 1 .. zc + 1 + w], edge[EDGE_CENTER + 1 .. EDGE_CENTER + 1 + w]);
        }
    }
    if (upsample_left) {
        upsampleEdge(z2_edge[zc - h * 2 ..], h + 1, edge, @intCast(EDGE_CENTER - h), 0, @intCast(h + 1), bit_depth);
        dy <<= 1;
    } else {
        const fs = if (p.enable_intra_edge_filter) getFilterStrength(w + h, 180 - angle, p.is_sm) else 0;
        if (fs > 0) {
            filterEdge(z2_edge[zc - h ..], h, h -| max_height, h, edge, @intCast(EDGE_CENTER - h), 0, @intCast(h + 1), fs);
        } else {
            @memcpy(z2_edge[zc - h .. zc], edge[EDGE_CENTER - h .. EDGE_CENTER]);
        }
    }
    z2_edge[zc] = edge[EDGE_CENTER];

    const base_inc_x: i32 = if (upsample_above) 2 else 1;
    const left_off: usize = if (upsample_left) 2 else 1;
    var xpos: i32 = ((@as(i32, 1) + @intFromBool(upsample_above)) << 6) - dx;
    for (0..h) |y| {
        var base_x: i32 = xpos >> 6;
        const frac_x: i32 = xpos & 0x3E;
        var ypos: i32 = (@as(i32, @intCast(y)) << (@as(u5, 6) + @intFromBool(upsample_left))) - dy;
        for (0..w) |x| {
            const v: i32 = if (base_x >= 0) blk: {
                const bx: usize = @intCast(@as(isize, @intCast(zc)) + base_x);
                break :blk z2_edge[bx] * (64 - frac_x) + z2_edge[bx + 1] * frac_x;
            } else blk: {
                const base_y: i32 = ypos >> 6;
                const frac_y: i32 = ypos & 0x3E;
                const idx0: usize = @intCast(@as(isize, @intCast(zc - left_off)) - base_y);
                break :blk z2_edge[idx0] * (64 - frac_y) + z2_edge[idx0 - 1] * frac_y;
            };
            plane[(y0 + y) * stride + (x0 + x)] = clipSample((v + 32) >> 6, bit_depth);
            base_x += base_inc_x;
            ypos -= dy;
        }
        xpos -= dx;
    }
}

fn predictDirectionalZ3(
    plane: []u16,
    stride: usize,
    x0: usize,
    y0: usize,
    w: usize,
    h: usize,
    bit_depth: u8,
    angle: i32,
    p: IntraParams,
    edge: *const [272]i32,
) void {
    var dy: i32 = tables.DR_INTRA_DERIVATIVE[@intCast((270 - angle) >> 1)];
    const upsample_left = p.enable_intra_edge_filter and getUpsample(w + h, angle - 180, p.is_sm);
    var left_out: [128 + 128]i32 = undefined;
    const filter_str: u2 = if (!upsample_left and p.enable_intra_edge_filter)
        getFilterStrength(w + h, angle - 180, p.is_sm)
    else
        0;
    const left_base: usize = blk: {
        if (upsample_left) {
            upsampleEdge(&left_out, w + h, edge, @intCast(EDGE_CENTER - (w + h)), @intCast(w -| h), @intCast(w + h + 1), bit_depth);
            dy <<= 1;
            break :blk 2 * (w + h) - 2;
        } else if (filter_str > 0) {
            filterEdge(&left_out, w + h, 0, w + h, edge, @intCast(EDGE_CENTER - (w + h)), @intCast(w -| h), @intCast(w + h + 1), filter_str);
            break :blk w + h - 1;
        } else {
            break :blk EDGE_CENTER - 1;
        }
    };
    const left_buf: []const i32 = if (upsample_left or filter_str > 0) &left_out else edge;
    const max_base_y: i32 = if (upsample_left)
        @intCast(2 * (w + h) - 2)
    else if (filter_str > 0)
        @intCast(w + h - 1)
    else
        @intCast(h + @min(w, h) - 1);
    const base_inc: i32 = if (upsample_left) 2 else 1;
    var ypos: i32 = dy;
    for (0..w) |x| {
        const frac: i32 = ypos & 0x3E;
        var base: i32 = ypos >> 6;
        for (0..h) |y| {
            if (base < max_base_y) {
                const idx0: usize = @intCast(@as(isize, @intCast(left_base)) - base);
                const v = left_buf[idx0] * (64 - frac) + left_buf[idx0 - 1] * frac;
                plane[(y0 + y) * stride + (x0 + x)] = clipSample((v + 32) >> 6, bit_depth);
            } else {
                const fill = clipSample(left_buf[@intCast(@as(isize, @intCast(left_base)) - max_base_y)], bit_depth);
                var yy = y;
                while (yy < h) : (yy += 1) {
                    plane[(y0 + yy) * stride + (x0 + x)] = fill;
                }
                break;
            }
            base += base_inc;
        }
        ypos += dy;
    }
}

/// Performs AV1 intra prediction for a `w x h` block at `(x0, y0)` into `plane`
/// matching dav1d `dav1d_prepare_intra_edges` + `ipred_*_c`.
pub fn predictIntra(
    plane: []u16,
    stride: usize,
    x0: usize,
    y0: usize,
    w: usize,
    h: usize,
    bit_depth: u8,
    p: IntraParams,
    frame_w: usize,
    frame_h: usize,
) void {
    const mid: i32 = @as(i32, 1) << @intCast(bit_depth - 1);
    const max_val: i32 = (@as(i32, 1) << @intCast(bit_depth)) - 1;

    const resolved = resolveImplMode(p);
    const eff_mode = resolved.mode;
    const angle = resolved.angle;

    var edge: [272]i32 = undefined;
    buildIntraEdges(plane, stride, x0, y0, w, h, bit_depth, p, eff_mode, &edge);

    switch (eff_mode) {
        .dc_128 => {
            const dc: u16 = @intCast(mid);
            for (0..h) |y| @memset(plane[(y0 + y) * stride + x0 ..][0..w], dc);
        },
        .dc_top => {
            var sum: i32 = @intCast(w >> 1);
            for (0..w) |i| sum += edge[EDGE_CENTER + 1 + i];
            const dc: u16 = @intCast(sum >> @intCast(@ctz(w)));
            for (0..h) |y| @memset(plane[(y0 + y) * stride + x0 ..][0..w], dc);
        },
        .dc_left => {
            var sum: i32 = @intCast(h >> 1);
            for (0..h) |i| sum += edge[EDGE_CENTER - 1 - i];
            const dc: u16 = @intCast(sum >> @intCast(@ctz(h)));
            for (0..h) |y| @memset(plane[(y0 + y) * stride + x0 ..][0..w], dc);
        },
        .dc => {
            var sum: u32 = @intCast((w + h) >> 1);
            for (0..w) |i| sum += @intCast(edge[EDGE_CENTER + 1 + i]);
            for (0..h) |i| sum += @intCast(edge[EDGE_CENTER - 1 - i]);
            sum >>= @intCast(@ctz(w + h));
            if (w != h) {
                if (bit_depth == 8) {
                    const mult: u32 = if (w > h * 2 or h > w * 2) 0x3334 else 0x5556;
                    sum = (sum * mult) >> 16;
                } else {
                    const mult: u32 = if (w > h * 2 or h > w * 2) 0x6667 else 0xAAAB;
                    sum = (sum * mult) >> 17;
                }
            }
            const dc: u16 = @intCast(sum);
            for (0..h) |y| @memset(plane[(y0 + y) * stride + x0 ..][0..w], dc);
        },
        .v => {
            for (0..h) |y| {
                for (0..w) |x| {
                    plane[(y0 + y) * stride + (x0 + x)] = clipSample(edge[EDGE_CENTER + 1 + x], bit_depth);
                }
            }
        },
        .h => {
            for (0..h) |y| {
                const lv = clipSample(edge[EDGE_CENTER - 1 - y], bit_depth);
                @memset(plane[(y0 + y) * stride + x0 ..][0..w], lv);
            }
        },
        .paeth => {
            const tl = edge[EDGE_CENTER];
            for (0..h) |y| {
                const l = edge[EDGE_CENTER - 1 - y];
                for (0..w) |x| {
                    const t = edge[EDGE_CENTER + 1 + x];
                    const base = l + t - tl;
                    const pl = @abs(base - l);
                    const pt = @abs(base - t);
                    const ptl = @abs(base - tl);
                    const val: i32 = if (pl <= pt and pl <= ptl) l else if (pt <= ptl) t else tl;
                    plane[(y0 + y) * stride + (x0 + x)] = clipSample(val, bit_depth);
                }
            }
        },
        .smooth => {
            const w_top = edge[EDGE_CENTER + w];
            const w_left = edge[EDGE_CENTER - h];
            const ws_w = tables.SM_WEIGHTS[w ..][0..w];
            const ws_h = tables.SM_WEIGHTS[h ..][0..h];
            for (0..h) |y| {
                const l_y: i32 = edge[EDGE_CENTER - 1 - y];
                const wh: i32 = ws_h[y];
                for (0..w) |x| {
                    const t_x: i32 = edge[EDGE_CENTER + 1 + x];
                    const ww: i32 = ws_w[x];
                    const s = wh * t_x + (256 - wh) * w_left + ww * l_y + (256 - ww) * w_top;
                    plane[(y0 + y) * stride + (x0 + x)] = clipSample((s + 256) >> 9, bit_depth);
                }
            }
        },
        .smooth_v => {
            const w_left = edge[EDGE_CENTER - h];
            const ws_h = tables.SM_WEIGHTS[h ..][0..h];
            for (0..h) |y| {
                const wh: i32 = ws_h[y];
                for (0..w) |x| {
                    const t_x: i32 = edge[EDGE_CENTER + 1 + x];
                    const s = wh * t_x + (256 - wh) * w_left;
                    plane[(y0 + y) * stride + (x0 + x)] = clipSample((s + 128) >> 8, bit_depth);
                }
            }
        },
        .smooth_h => {
            const w_top = edge[EDGE_CENTER + w];
            const ws_w = tables.SM_WEIGHTS[w ..][0..w];
            for (0..h) |y| {
                const l_y: i32 = edge[EDGE_CENTER - 1 - y];
                for (0..w) |x| {
                    const ww: i32 = ws_w[x];
                    const s = ww * l_y + (256 - ww) * w_top;
                    plane[(y0 + y) * stride + (x0 + x)] = clipSample((s + 128) >> 8, bit_depth);
                }
            }
        },
        .filter => predictFilterIntra(plane, stride, x0, y0, w, h, max_val, p.filter_intra_mode.?, &edge),
        .z1 => predictDirectionalZ1(plane, stride, x0, y0, w, h, bit_depth, angle, p, &edge),
        .z2 => predictDirectionalZ2(plane, stride, x0, y0, w, h, bit_depth, angle, p, frame_w, frame_h, &edge),
        .z3 => predictDirectionalZ3(plane, stride, x0, y0, w, h, bit_depth, angle, p, &edge),
    }
}

/// Applies Chroma-from-Luma (CfL) AC contribution to a chroma block that already contains
/// its DC prediction in `uv_plane` at `(cx0, cy0)`, matching dav1d `cfl_ac_420_c` + `cfl_pred`.
pub fn predictCflAdd(
    y_plane: []const u16,
    y_stride: usize,
    uv_plane: []u16,
    uv_stride: usize,
    cx0: usize,
    cy0: usize,
    cw: usize,
    ch: usize,
    w_pad: usize,
    h_pad: usize,
    alpha: i32, // signed Q3: -16..+16
    bit_depth: u8,
) void {
    if (alpha == 0) return;

    var ac: [32 * 32]i32 = undefined;
    const valid_w = cw -| @min(cw - 1, w_pad);
    const valid_h = ch -| @min(ch - 1, h_pad);
    const lx0 = cx0 * 2;
    const ly0 = cy0 * 2;

    var y: usize = 0;
    while (y < valid_h) : (y += 1) {
        const r0 = (ly0 + y * 2) * y_stride + lx0;
        const r1 = (ly0 + y * 2 + 1) * y_stride + lx0;
        var x: usize = 0;
        while (x < valid_w) : (x += 1) {
            const ac_sum: i32 = @intCast(
                @as(u32, y_plane[r0 + x * 2]) + y_plane[r0 + x * 2 + 1] +
                    y_plane[r1 + x * 2] + y_plane[r1 + x * 2 + 1],
            );
            ac[y * cw + x] = ac_sum << 1;
        }
        const last = ac[y * cw + valid_w - 1];
        while (x < cw) : (x += 1) {
            ac[y * cw + x] = last;
        }
    }
    while (y < ch) : (y += 1) {
        @memcpy(ac[y * cw ..][0..cw], ac[(y - 1) * cw ..][0..cw]);
    }

    const log2sz: u5 = @intCast(@ctz(cw) + @ctz(ch));
    var sum: i32 = @as(i32, 1) << (log2sz - 1);
    for (0..ch) |yy| {
        for (0..cw) |xx| {
            sum += ac[yy * cw + xx];
        }
    }
    const dc_luma: i32 = sum >> log2sz;

    for (0..ch) |yy| {
        for (0..cw) |xx| {
            const ac_v = ac[yy * cw + xx] - dc_luma;
            const diff = alpha * ac_v;
            const abs_diff: i32 = @intCast(@abs(diff));
            const mag = (abs_diff + 32) >> 6;
            const delta: i32 = if (diff < 0) -mag else mag;
            const p_idx = (cy0 + yy) * uv_stride + (cx0 + xx);
            uv_plane[p_idx] = clipSample(@as(i32, uv_plane[p_idx]) + delta, bit_depth);
        }
    }
}

test "predictIntra rectangular Z1/Z3 and 64x64 bounds safety" {
    const stride: usize = 160;
    const height: usize = 160;
    const plane = try std.testing.allocator.alloc(u16, stride * height);
    defer std.testing.allocator.free(plane);
    for (plane, 0..) |*px, idx| px.* = @intCast(idx & 0xff);

    // Wide 16x8 block using Z1 (DIAG_DOWN_LEFT_PRED = 3, angle 45) with tr_len > h
    predictIntra(plane, stride, 16, 16, 16, 8, 8, .{
        .mode = DIAG_DOWN_LEFT_PRED,
        .has_top = true,
        .has_left = true,
        .top_len = 16,
        .left_len = 8,
        .tr_len = 16,
        .bl_len = 0,
    }, stride, height);

    // Tall 8x16 block using Z3 (HOR_UP_PRED = 7, angle 203) with bl_len > w
    predictIntra(plane, stride, 16, 16, 8, 16, 8, .{
        .mode = HOR_UP_PRED,
        .has_top = true,
        .has_left = true,
        .top_len = 8,
        .left_len = 16,
        .tr_len = 0,
        .bl_len = 16,
    }, stride, height);

    // 64x64 Z1 and Z3
    predictIntra(plane, stride, 16, 16, 64, 64, 8, .{
        .mode = DIAG_DOWN_LEFT_PRED,
        .has_top = true,
        .has_left = true,
        .top_len = 64,
        .left_len = 64,
        .tr_len = 64,
        .bl_len = 0,
    }, stride, height);
    predictIntra(plane, stride, 16, 16, 64, 64, 8, .{
        .mode = HOR_UP_PRED,
        .has_top = true,
        .has_left = true,
        .top_len = 64,
        .left_len = 64,
        .tr_len = 0,
        .bl_len = 64,
    }, stride, height);
}
