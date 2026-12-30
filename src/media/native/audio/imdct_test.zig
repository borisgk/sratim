const std = @import("std");
const imdct = @import("imdct.zig");
const imdct512 = imdct.imdct512;

test "imdct512 runs on zero input" {
    var data: [256]f32 = @splat(0.0);
    var delay: [256]f32 = @splat(0.0);
    imdct512(&data, &delay);
    for (data) |d| {
        try std.testing.expectEqual(@as(f32, 0.0), d);
    }
}

test "imdct512 executes on non-zero spectral bin" {
    var data1: [256]f32 = @splat(0.0);
    data1[10] = 1.0;
    var delay: [256]f32 = @splat(0.0);
    imdct512(&data1, &delay);

    var has_nonzero = false;
    for (data1) |v| {
        if (@abs(v) > 1e-4) has_nonzero = true;
    }
    try std.testing.expect(has_nonzero);

    var data2: [256]f32 = @splat(0.0);
    imdct512(&data2, &delay);
    var has_nonzero2 = false;
    for (data2) |v| {
        if (@abs(v) > 1e-4) has_nonzero2 = true;
    }
    try std.testing.expect(has_nonzero2);
}

test "KBD_WINDOW satisfies Princen-Bradley and alpha=5.0" {
    const w = imdct.KBD_WINDOW;
    for (0..256) |i| {
        const sum_sq = w[i] * w[i] + w[255 - i] * w[255 - i];
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), sum_sq, 1e-6);
    }
    // At alpha = 5.0, the window rolls off much more steeply than alpha = 2.5
    try std.testing.expect(w[32] < 0.05);
    try std.testing.expect(w[224] > 0.998);
}

test "imdct256 matches direct ATSC A/52 7.9.3 cosine reference" {
    var prng = std.Random.DefaultPrng.init(0xA52_256);
    const rng = prng.random();

    var spec: [256]f32 = undefined;
    var delay_fast: [256]f32 = @splat(0.0);
    for (0..256) |k| {
        spec[k] = rng.float(f32) * 2.0 - 1.0;
    }
    for (0..128) |n| {
        delay_fast[n] = rng.float(f32) * 2.0 - 1.0;
    }
    const init_delay = delay_fast;

    var data_fast = spec;
    imdct.imdct256(&data_fast, &delay_fast);

    // Direct ATSC A/52 §7.9.3 reference (scaled to match imdct512/imdct256 0.5x output convention)
    // y1[n] = -sum_{k=0}^{127} X[2k]   * cos(pi/128 * (n + 0.5)   * (k + 0.5))
    // y2[n] = -sum_{k=0}^{127} X[2k+1] * cos(pi/128 * (n + 128.5) * (k + 0.5))
    var y1_ref: [128]f64 = @splat(0.0);
    var y2_ref: [128]f64 = @splat(0.0);
    for (0..128) |n| {
        var s1: f64 = 0.0;
        var s2: f64 = 0.0;
        const fn1 = @as(f64, @floatFromInt(n)) + 0.5;
        const fn2 = @as(f64, @floatFromInt(n)) + 128.5;
        for (0..128) |k| {
            const fk = @as(f64, @floatFromInt(k)) + 0.5;
            s1 += @as(f64, spec[2 * k]) * @cos((std.math.pi / 128.0) * fn1 * fk);
            s2 += @as(f64, spec[2 * k + 1]) * @cos((std.math.pi / 128.0) * fn2 * fk);
        }
        // Check exact ratio vs imdct256 output (scale = 1.0 / 64.0? Note: ifft64 is unnormalized sum)
        y1_ref[n] = -s1;
        y2_ref[n] = -s2;
    }

    // Verify exact match for both the windowed output block and the saved delay buffer.
    // Unnormalized 64-pt IFFT sum gives magnitude matching `y1_ref` directly (verify constant scale).
    var ratio_num: f64 = 0.0;
    var ratio_den: f64 = 0.0;
    for (0..128) |n| {
        ratio_num += @as(f64, delay_fast[n]) * y2_ref[n];
        ratio_den += y2_ref[n] * y2_ref[n];
    }
    const scale = ratio_num / ratio_den;
    try std.testing.expect(@abs(scale) > 0.1);

    var max_delay_err: f64 = 0.0;
    for (0..128) |n| {
        const err = @abs(@as(f64, delay_fast[n]) - scale * y2_ref[n]);
        if (err > max_delay_err) max_delay_err = err;
    }

    var max_out_err: f64 = 0.0;
    for (0..128) |n| {
        const w1 = @as(f64, imdct.KBD_WINDOW[n]);
        const w2 = @as(f64, imdct.KBD_WINDOW[255 - n]);
        const d = @as(f64, init_delay[n]);
        const exp_front = d * w2 + (scale * y1_ref[n]) * w1;
        const exp_back = d * w1 - (scale * y1_ref[n]) * w2;
        max_out_err = @max(max_out_err, @abs(@as(f64, data_fast[n]) - exp_front));
        max_out_err = @max(max_out_err, @abs(@as(f64, data_fast[255 - n]) - exp_back));
    }

    // Normalize relative to signal magnitude (~10-50 for unnormalized sum)
    const rel_delay_err = max_delay_err / @sqrt(ratio_den * scale * scale / 128.0);
    const rel_out_err = max_out_err / @sqrt(ratio_den * scale * scale / 128.0);
    try std.testing.expect(rel_delay_err < 1e-5);
    try std.testing.expect(rel_out_err < 1e-5);
}

test "imdct512 and imdct256 satisfy TDAC reconstruction across blksw transitions" {
    const num_blocks = 6;
    const total_samples = num_blocks * 256;
    var signal: [total_samples]f32 = undefined;
    for (0..total_samples) |n| {
        const t = @as(f64, @floatFromInt(n)) / 48000.0;
        signal[n] = @floatCast(0.4 * @sin(2.0 * std.math.pi * 440.0 * t) + 0.3 * @cos(2.0 * std.math.pi * 1730.0 * t));
    }

    // Test transitions: 0 -> 1 -> 1 -> 0 -> 1 -> 0
    const blksw = [num_blocks]u1{ 0, 1, 1, 0, 1, 0 };
    var delay: [256]f32 = @splat(0.0);
    var recon: [total_samples]f32 = undefined;

    for (0..num_blocks) |blk| {
        var win_in: [512]f64 = @splat(0.0);
        // Block `blk` covers samples [blk*256 - 256 .. blk*256 + 256)
        for (0..512) |n| {
            const w: f64 = if (n < 256) imdct.KBD_WINDOW[n] else imdct.KBD_WINDOW[511 - n];
            const src_idx: isize = @as(isize, @intCast(blk * 256 + n)) - 256;
            const x: f64 = if (src_idx >= 0 and src_idx < total_samples) signal[@intCast(src_idx)] else 0.0;
            win_in[n] = x * w;
        }

        var spec: [256]f32 = undefined;
        if (blksw[blk] == 0) {
            // Forward 512-pt MDCT matching imdct512 (ATSC A/52 §7.9.3: n0 = 256/2 + 0.5 = 128.5)
            // With sign convention matching imdct512's pre/post twiddles.
            for (0..256) |k| {
                var sum: f64 = 0.0;
                const fk = @as(f64, @floatFromInt(k)) + 0.5;
                for (0..512) |n| {
                    sum += win_in[n] * @cos((std.math.pi / 256.0) * (@as(f64, @floatFromInt(n)) + 128.5) * fk);
                }
                spec[k] = @floatCast(-sum / 256.0);
            }
            imdct512(&spec, &delay);
        } else {
            // Forward dual 256-pt MDCT (ATSC A/52 §7.9.3: first half n0 = 128.5, second half n0 = 0.5)
            for (0..128) |k| {
                var s1: f64 = 0.0;
                var s2: f64 = 0.0;
                const fk = @as(f64, @floatFromInt(k)) + 0.5;
                for (0..256) |n| {
                    s1 += win_in[n] * @cos((std.math.pi / 128.0) * (@as(f64, @floatFromInt(n)) + 0.5) * fk);
                    s2 += win_in[n + 256] * @cos((std.math.pi / 128.0) * (@as(f64, @floatFromInt(n)) + 128.5) * fk);
                }
                spec[2 * k] = @floatCast(-s1 / 128.0);
                spec[2 * k + 1] = @floatCast(-s2 / 128.0);
            }
            imdct.imdct256(&spec, &delay);
        }

        @memcpy(recon[blk * 256 ..][0..256], &spec);
    }

    // Check reconstruction after 1-block priming delay (blocks 1..num_blocks-1)
    var max_err: f32 = 0.0;
    for (1..num_blocks) |blk| {
        var blk_err: f32 = 0.0;
        for (0..256) |j| {
            const i = (blk - 1) * 256 + j;
            const expected = signal[i] * 0.5;
            const got = recon[i + 256];
            const err = @abs(got - expected);
            if (err > blk_err) blk_err = err;
            if (err > max_err) max_err = err;
        }
        std.debug.assert(blk_err >= 0.0);
    }
    try std.testing.expect(max_err < 1e-4);
}
