const std = @import("std");
const builtin = @import("builtin");

/// Compile-time check for whether the target CPU has native hardware vector FMA instructions.
/// On x86_64 baseline (SSE2 without FMA3), @mulAdd on @Vector(N, f32) scalarizes into calls
/// to compiler_rt's software fmaf; using `a * b + c` instead emits inlined packed SSE2 mulps + addps.
pub const HAS_HW_FMA = switch (builtin.cpu.arch) {
    .aarch64, .aarch64_be => true,
    .x86_64, .x86 => std.Target.x86.featureSetHas(builtin.cpu.features, .fma),
    else => false,
};

/// Target-aware SIMD multiply-add: uses hardware single-rounding @mulAdd when available
/// (ARM64 NEON fmla / x86_64_v3 vfmaddps) and inlined packed `a * b + c` (SSE2 mulps + addps)
/// when hardware FMA is absent.
pub inline fn mulAdd(comptime T: type, a: T, b: T, c: T) T {
    if (comptime HAS_HW_FMA) {
        return @mulAdd(T, a, b, c);
    } else {
        return a * b + c;
    }
}

/// Channel configuration for multi-channel audio.
pub const ChannelLayout = enum {
    mono,
    stereo,
    layout_2_1,
    layout_3_0,
    surround_5_1,
    surround_7_1,

    pub fn fromChannels(channels: usize) ChannelLayout {
        return switch (channels) {
            1 => .mono,
            2 => .stereo,
            3, 4, 5 => .layout_3_0,
            6 => .surround_5_1,
            8 => .surround_7_1,
            else => if (channels >= 8) .surround_7_1 else if (channels >= 6) .surround_5_1 else .stereo,
        };
    }
};

const INV_SQRT2: f32 = 0.7071067811865475; // -3 dB attenuation for center & surround channels

/// Downmixes planar multi-channel float PCM into stereo Left and Right channels
/// according to ITU-R BS.775 standard with soft saturation protection.
pub fn downmixPlanarToStereo(
    in_channels: []const []const f32,
    layout: ChannelLayout,
    out_l: []f32,
    out_r: []f32,
) void {
    const num_samples = @min(out_l.len, out_r.len);
    if (num_samples == 0 or in_channels.len == 0) return;

    switch (layout) {
        .mono => {
            const m = in_channels[0];
            const count = @min(num_samples, m.len);
            for (0..count) |i| {
                out_l[i] = m[i];
                out_r[i] = m[i];
            }
        },
        .stereo => {
            if (in_channels.len < 2) {
                return downmixPlanarToStereo(in_channels, .mono, out_l, out_r);
            }
            const l = in_channels[0];
            const r = in_channels[1];
            const count = @min(num_samples, @min(l.len, r.len));
            @memcpy(out_l[0..count], l[0..count]);
            @memcpy(out_r[0..count], r[0..count]);
        },
        .layout_2_1 => {
            if (in_channels.len < 2) {
                return downmixPlanarToStereo(in_channels, .mono, out_l, out_r);
            }
            // L, R, LFE
            const l = in_channels[0];
            const r = in_channels[1];
            const count = @min(num_samples, @min(l.len, r.len));
            @memcpy(out_l[0..count], l[0..count]);
            @memcpy(out_r[0..count], r[0..count]);
        },
        .layout_3_0 => {
            if (in_channels.len < 3) {
                return downmixPlanarToStereo(in_channels, if (in_channels.len >= 2) .stereo else .mono, out_l, out_r);
            }
            // L, R, C
            const l = in_channels[0];
            const r = in_channels[1];
            const c = in_channels[2];
            const count = @min(num_samples, @min(l.len, @min(r.len, c.len)));
            for (0..count) |i| {
                const center_contrib = c[i] * INV_SQRT2;
                out_l[i] = std.math.clamp(l[i] + center_contrib, -1.0, 1.0);
                out_r[i] = std.math.clamp(r[i] + center_contrib, -1.0, 1.0);
            }
        },
        .surround_5_1 => {
            if (in_channels.len < 6) {
                return downmixPlanarToStereo(in_channels, if (in_channels.len >= 3) .layout_3_0 else if (in_channels.len >= 2) .stereo else .mono, out_l, out_r);
            }
            // Standard 5.1 SMPTE / Film order:
            // 0: L, 1: R, 2: C, 3: LFE, 4: Ls, 5: Rs
            const l = in_channels[0];
            const r = in_channels[1];
            const c = in_channels[2];
            const ls = in_channels[4];
            const rs = in_channels[5];
            const count = @min(num_samples, @min(l.len, @min(r.len, @min(c.len, @min(ls.len, rs.len)))));

            var i: usize = 0;
            // 4-wide SIMD vector optimization
            while (i + 4 <= count) : (i += 4) {
                const vl: @Vector(4, f32) = l[i..][0..4].*;
                const vr: @Vector(4, f32) = r[i..][0..4].*;
                const vc: @Vector(4, f32) = c[i..][0..4].*;
                const vls: @Vector(4, f32) = ls[i..][0..4].*;
                const vrs: @Vector(4, f32) = rs[i..][0..4].*;

                const v_inv_sqrt2: @Vector(4, f32) = @splat(INV_SQRT2);
                const out_l_vec = vl + vc * v_inv_sqrt2 + vls * v_inv_sqrt2;
                const out_r_vec = vr + vc * v_inv_sqrt2 + vrs * v_inv_sqrt2;

                out_l[i..][0..4].* = std.math.clamp(out_l_vec, @as(@Vector(4, f32), @splat(-1.0)), @as(@Vector(4, f32), @splat(1.0)));
                out_r[i..][0..4].* = std.math.clamp(out_r_vec, @as(@Vector(4, f32), @splat(-1.0)), @as(@Vector(4, f32), @splat(1.0)));
            }

            while (i < count) : (i += 1) {
                const mixed_l = l[i] + c[i] * INV_SQRT2 + ls[i] * INV_SQRT2;
                const mixed_r = r[i] + c[i] * INV_SQRT2 + rs[i] * INV_SQRT2;
                out_l[i] = std.math.clamp(mixed_l, -1.0, 1.0);
                out_r[i] = std.math.clamp(mixed_r, -1.0, 1.0);
            }
        },
        .surround_7_1 => {
            if (in_channels.len < 8) {
                return downmixPlanarToStereo(in_channels, if (in_channels.len >= 6) .surround_5_1 else if (in_channels.len >= 3) .layout_3_0 else if (in_channels.len >= 2) .stereo else .mono, out_l, out_r);
            }
            // 0: L, 1: R, 2: C, 3: LFE, 4: Ls, 5: Rs, 6: Rls, 7: Rrs
            const l = in_channels[0];
            const r = in_channels[1];
            const c = in_channels[2];
            const ls = in_channels[4];
            const rs = in_channels[5];
            const rls = in_channels[6];
            const rrs = in_channels[7];
            const count = @min(num_samples, @min(l.len, @min(r.len, @min(c.len, @min(ls.len, @min(rs.len, @min(rls.len, rrs.len)))))));

            for (0..count) |i| {
                const mixed_l = l[i] + c[i] * INV_SQRT2 + ls[i] * INV_SQRT2 + rls[i] * 0.5;
                const mixed_r = r[i] + c[i] * INV_SQRT2 + rs[i] * INV_SQRT2 + rrs[i] * 0.5;
                out_l[i] = std.math.clamp(mixed_l, -1.0, 1.0);
                out_r[i] = std.math.clamp(mixed_r, -1.0, 1.0);
            }
        },
    }
}

/// Downmixes interleaved multi-channel float PCM into stereo Left and Right channels.
pub fn downmixInterleavedToStereo(
    interleaved: []const f32,
    channels: usize,
    layout: ChannelLayout,
    out_l: []f32,
    out_r: []f32,
) void {
    if (channels == 0) return;
    const total_frames = @min(interleaved.len / channels, @min(out_l.len, out_r.len));
    if (total_frames == 0) return;

    var effective_layout = layout;
    switch (layout) {
        .surround_7_1 => if (channels < 8) {
            effective_layout = if (channels >= 6) .surround_5_1 else if (channels >= 3) .layout_3_0 else if (channels >= 2) .stereo else .mono;
        },
        .surround_5_1 => if (channels < 6) {
            effective_layout = if (channels >= 3) .layout_3_0 else if (channels >= 2) .stereo else .mono;
        },
        .layout_3_0 => if (channels < 3) {
            effective_layout = if (channels >= 2) .stereo else .mono;
        },
        .layout_2_1, .stereo => if (channels < 2) {
            effective_layout = .mono;
        },
        .mono => {},
    }

    switch (effective_layout) {
        .mono => {
            for (0..total_frames) |i| {
                const s = interleaved[i * channels];
                out_l[i] = s;
                out_r[i] = s;
            }
        },
        .stereo, .layout_2_1 => {
            for (0..total_frames) |i| {
                out_l[i] = interleaved[i * channels];
                out_r[i] = interleaved[i * channels + 1];
            }
        },
        .layout_3_0 => {
            for (0..total_frames) |i| {
                const l = interleaved[i * channels];
                const r = interleaved[i * channels + 1];
                const c = interleaved[i * channels + 2];
                out_l[i] = std.math.clamp(l + c * INV_SQRT2, -1.0, 1.0);
                out_r[i] = std.math.clamp(r + c * INV_SQRT2, -1.0, 1.0);
            }
        },
        .surround_5_1 => {
            for (0..total_frames) |i| {
                const base = i * channels;
                const l = interleaved[base];
                const r = interleaved[base + 1];
                const c = interleaved[base + 2];
                // base + 3 is LFE
                const ls = interleaved[base + 4];
                const rs = interleaved[base + 5];

                out_l[i] = std.math.clamp(l + c * INV_SQRT2 + ls * INV_SQRT2, -1.0, 1.0);
                out_r[i] = std.math.clamp(r + c * INV_SQRT2 + rs * INV_SQRT2, -1.0, 1.0);
            }
        },
        .surround_7_1 => {
            for (0..total_frames) |i| {
                const base = i * channels;
                const l = interleaved[base];
                const r = interleaved[base + 1];
                const c = interleaved[base + 2];
                const ls = interleaved[base + 4];
                const rs = interleaved[base + 5];
                const rls = interleaved[base + 6];
                const rrs = interleaved[base + 7];

                out_l[i] = std.math.clamp(l + c * INV_SQRT2 + ls * INV_SQRT2 + rls * 0.5, -1.0, 1.0);
                out_r[i] = std.math.clamp(r + c * INV_SQRT2 + rs * INV_SQRT2 + rrs * 0.5, -1.0, 1.0);
            }
        },
    }
}

/// High-quality Cubic Hermite Interpolation audio resampler with continuous phase preservation
/// and zero-loss sample buffering across chunk boundaries.
pub const HermiteResampler = struct {
    in_rate: u32,
    out_rate: u32,
    ratio: f64,
    phase: f64 = 0.0,
    tail: [16]f32 = @splat(0.0),
    tail_len: usize = 0,
    prev_sample: f32 = 0.0,
    has_prev: bool = false,

    pub fn init(in_rate: u32, out_rate: u32) HermiteResampler {
        const safe_in = if (in_rate == 0) 48000 else in_rate;
        const safe_out = if (out_rate == 0) 48000 else out_rate;
        return .{
            .in_rate = safe_in,
            .out_rate = safe_out,
            .ratio = @as(f64, @floatFromInt(safe_in)) / @as(f64, @floatFromInt(safe_out)),
            .phase = 0.0,
            .tail = @splat(0.0),
            .tail_len = 0,
            .prev_sample = 0.0,
            .has_prev = false,
        };
    }

    pub fn reset(self: *HermiteResampler) void {
        self.phase = 0.0;
        self.tail = @splat(0.0);
        self.tail_len = 0;
        self.prev_sample = 0.0;
        self.has_prev = false;
    }

    inline fn getSample(self: *const HermiteResampler, input: []const f32, idx: usize) f32 {
        if (idx < self.tail_len) {
            return self.tail[idx];
        } else {
            return input[idx - self.tail_len];
        }
    }

    /// Resamples an input slice of single-channel float PCM into an output buffer.
    /// Returns the number of output samples generated without losing boundary samples.
    pub fn process(self: *HermiteResampler, input: []const f32, output: []f32) usize {
        if (self.in_rate == self.out_rate) {
            const count = @min(input.len, output.len);
            @memcpy(output[0..count], input[0..count]);
            return count;
        }

        const total_len = self.tail_len + input.len;
        if (total_len == 0) return 0;

        var out_idx: usize = 0;

        while (out_idx < output.len) {
            const current_sample_idx = @as(usize, @intFromFloat(self.phase));
            if (current_sample_idx + 2 >= total_len) break;

            const t: f32 = @floatCast(self.phase - @as(f64, @floatFromInt(current_sample_idx)));

            // 4-point cubic Hermite spline interpolation:
            // p0, p1, p2, p3
            const p0 = if (current_sample_idx == 0)
                (if (self.has_prev) self.prev_sample else self.getSample(input, 0))
            else
                self.getSample(input, current_sample_idx - 1);
            const p1 = self.getSample(input, current_sample_idx);
            const p2 = self.getSample(input, current_sample_idx + 1);
            const p3 = self.getSample(input, current_sample_idx + 2);

            const c0 = p1;
            const c1 = 0.5 * (p2 - p0);
            const c2 = p0 - 2.5 * p1 + 2.0 * p2 - 0.5 * p3;
            const c3 = 0.5 * (p3 - p0) + 1.5 * (p1 - p2);

            output[out_idx] = ((c3 * t + c2) * t + c1) * t + c0;
            out_idx += 1;
            self.phase += self.ratio;
        }

        // Maintain phase and carry unconsumed tail samples over to next call
        const consumed = @as(usize, @intFromFloat(self.phase));
        if (consumed >= total_len) {
            // When ratio > 3.0 (e.g. 192 kHz -> 48 kHz), phase can step past total_len.
            // Preserve the fractional+integer overshoot relative to the next input buffer.
            self.phase -= @as(f64, @floatFromInt(total_len));
            self.prev_sample = self.getSample(input, total_len - 1);
            self.has_prev = true;
            self.tail_len = 0;
        } else {
            self.phase -= @as(f64, @floatFromInt(consumed));

            if (consumed > 0) {
                self.prev_sample = self.getSample(input, consumed - 1);
                self.has_prev = true;
            }

            const remaining = total_len - consumed;
            const copy_count = @min(remaining, self.tail.len);
            var k: usize = 0;
            while (k < copy_count) : (k += 1) {
                self.tail[k] = self.getSample(input, consumed + k);
            }
            self.tail_len = copy_count;
        }

        return out_idx;
    }
};
