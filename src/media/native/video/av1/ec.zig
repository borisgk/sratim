// Portions derived from VideoLAN dav1d (src/msac.c).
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

/// AV1 Daala 15-bit multi-symbol range decoder (spec §8.2, matching dav1d's msac.c).
///
/// CDF convention: `cdf[0..n_symbols]` stores inverted Q15 cumulative probabilities
/// (`32768 - p`), and `cdf[n_symbols]` stores the adaptation counter (`0..32`).
/// Because `count <= 32 < 64`, `cdf[n_symbols] >> 6 == 0` automatically acts as the
/// final sentinel `0` during symbol lookup.
pub const Ec = struct {
    buf: []const u8,
    pos: usize = 0,
    dif: u64 = 0,
    rng: u32 = 0x8000,
    cnt: i32 = -15,
    allow_update_cdf: bool = true,

    const EC_PROB_SHIFT: u5 = 6;
    const EC_MIN_PROB: u32 = 4;
    const WIN_SIZE: i32 = 64;

    pub fn init(data: []const u8, disable_cdf_update: bool) Ec {
        var ec = Ec{
            .buf = data,
            .allow_update_cdf = !disable_cdf_update,
        };
        ec.refill();
        return ec;
    }

    fn refill(self: *Ec) void {
        var c: i32 = WIN_SIZE - self.cnt - 24;
        var dif = self.dif;
        while (c >= 0) {
            if (self.pos >= self.buf.len) {
                // Pad remaining bits with 1s
                const shift: u6 = @intCast(c);
                dif |= ~(~@as(u64, 0xff) << shift);
                break;
            }
            const b: u64 = self.buf[self.pos] ^ 0xff;
            self.pos += 1;
            const shift: u6 = @intCast(c);
            dif |= b << shift;
            c -= 8;
        }
        self.dif = dif;
        self.cnt = WIN_SIZE - c - 24;
    }

    inline fn norm(self: *Ec, dif: u64, rng: u32) void {
        // Number of leading zeros in 16-bit view: d = clz16(rng) = 15 - floor(log2(rng))
        const d: u6 = @intCast(15 ^ (31 ^ @clz(rng)));
        const cnt = self.cnt;
        self.dif = dif << d;
        self.rng = rng << @intCast(d);
        self.cnt = cnt - @as(i32, d);
        if (cnt >= 0 and cnt < @as(i32, d)) {
            self.refill();
        }
    }

    /// Reads an equiprobable boolean (`0` or `1`).
    pub fn readBool(self: *Ec) u1 {
        const r = self.rng;
        var dif = self.dif;
        var v: u32 = ((r >> 8) << 7) + EC_MIN_PROB;
        const vw: u64 = @as(u64, v) << (WIN_SIZE - 16);
        const ret: u1 = @intFromBool(dif >= vw);
        if (ret == 1) {
            dif -= vw;
            v = r - v;
        }
        self.norm(dif, v);
        return 1 - ret;
    }

    /// Reads a boolean with probability `f / 32768` of returning `0` (AV1 inverted CDF prob).
    pub fn readBoolProb(self: *Ec, f: u16) u1 {
        const r = self.rng;
        var dif = self.dif;
        var v: u32 = ((r >> 8) * (@as(u32, f) >> EC_PROB_SHIFT) >> (7 - EC_PROB_SHIFT)) + EC_MIN_PROB;
        const vw: u64 = @as(u64, v) << (WIN_SIZE - 16);
        const ret: u1 = @intFromBool(dif >= vw);
        if (ret == 1) {
            dif -= vw;
            v = r - v;
        }
        self.norm(dif, v);
        return 1 - ret;
    }

    /// Reads an adapted boolean whose CDF slot is `{ inv_prob_of_1, count }`.
    pub fn readBoolAdapt(self: *Ec, cdf: *[2]u16) u1 {
        const bit = self.readBoolProb(cdf[0]);
        if (self.allow_update_cdf) {
            const count = cdf[1];
            const rate: u4 = @intCast(4 + (count >> 4));
            if (bit == 1) {
                cdf[0] += (32768 - cdf[0]) >> rate;
            } else {
                cdf[0] -= cdf[0] >> rate;
            }
            cdf[1] = count + @as(u16, @intFromBool(count < 32));
        }
        return bit;
    }

    /// Reads a multi-symbol value in `0..n_symbols` using an inverted Q15 CDF slice
    /// of length `>= n_symbols + 1` (with adaptation count stored at `cdf[n_symbols]`).
    pub fn readSymbol(self: *Ec, cdf: []u16, n_symbols: usize) usize {
        const c: u32 = @intCast(self.dif >> (WIN_SIZE - 16));
        const r: u32 = self.rng >> 8;
        var u: u32 = undefined;
        var v: u32 = self.rng;
        var val: usize = 0;

        while (true) {
            u = v;
            v = r * (@as(u32, cdf[val]) >> EC_PROB_SHIFT);
            v >>= 7 - EC_PROB_SHIFT;
            v += EC_MIN_PROB * @as(u32, @intCast(n_symbols - val));
            if (c >= v or val == n_symbols) break;
            val += 1;
        }

        self.norm(self.dif - (@as(u64, v) << (WIN_SIZE - 16)), u - v);

        if (self.allow_update_cdf) {
            const count = cdf[n_symbols];
            const rate: u4 = @intCast(4 + (count >> 4) + @as(u16, @intFromBool(n_symbols > 2)));
            if (n_symbols <= 4) {
                updateCdfVec(4, cdf, n_symbols, val, rate);
            } else if (n_symbols <= 8) {
                updateCdfVec(8, cdf, n_symbols, val, rate);
            } else if (n_symbols <= 16) {
                updateCdfVec(16, cdf, n_symbols, val, rate);
            } else {
                var i: usize = 0;
                while (i < val) : (i += 1) {
                    cdf[i] += (32768 - cdf[i]) >> rate;
                }
                while (i < n_symbols) : (i += 1) {
                    cdf[i] -= cdf[i] >> rate;
                }
            }
            cdf[n_symbols] = count + @as(u16, @intFromBool(count < 32));
        }

        return val;
    }

    inline fn updateCdfVec(comptime N: usize, cdf: []u16, n_symbols: usize, val: usize, rate: u4) void {
        var tmp: [N]u16 = @splat(0);
        @memcpy(tmp[0..n_symbols], cdf[0..n_symbols]);
        const cur: @Vector(N, u16) = tmp;
        const v_rate: @Vector(N, u4) = @splat(rate);
        const v_32768: @Vector(N, u16) = @splat(32768);
        const idx_vec: @Vector(N, u16) = comptime blk: {
            var arr: [N]u16 = undefined;
            for (0..N) |k| arr[k] = @intCast(k);
            break :blk arr;
        };
        const is_lt = idx_vec < @as(@Vector(N, u16), @splat(@intCast(val)));
        const inc = (v_32768 - cur) >> v_rate;
        const dec = cur >> v_rate;
        const updated: [N]u16 = @select(u16, is_lt, cur + inc, cur - dec);
        @memcpy(cdf[0..n_symbols], updated[0..n_symbols]);
    }

    /// Reads an `n`-bit unsigned literal (MSB first, equiprobable).
    pub fn readLiteral(self: *Ec, n: u5) u32 {
        var res: u32 = 0;
        var i: u5 = 0;
        while (i < n) : (i += 1) {
            res = (res << 1) | self.readBool();
        }
        return res;
    }

    /// Reads an `n`-bit signed magnitude literal: `sign ? -mag : mag`.
    pub fn readSu(self: *Ec, n: u5) i32 {
        var v: i32 = @intCast(self.readLiteral(n));
        const sign_mask: i32 = @as(i32, 1) << @intCast(n - 1);
        if ((v & sign_mask) != 0) {
            v -= @as(i32, 1) << @intCast(n);
        }
        return v;
    }

    /// Reads a coefficient high-magnitude Golomb value (`read_golomb` §5.11.39).
    pub fn readGolomb(self: *Ec) u32 {
        var length: u5 = 0;
        var x: u32 = 0;
        while (x == 0 and length < 20) {
            x = self.readBool();
            length += 1;
        }
        if (length >= 21) return 0;
        for (0..length - 1) |_| {
            x = (x << 1) | self.readBool();
        }
        return x - 1;
    }

    /// Decodes a `subexp` value centered around `ref` in `0..n` (matching `dav1d_msac_decode_subexp`).
    pub fn readSubexp(self: *Ec, ref: i32, n: i32, k_in: u5) i32 {
        var k: u5 = k_in;
        var a: i32 = 0;
        if (self.readBool() == 1) {
            if (self.readBool() == 1) {
                k += @as(u5, self.readBool()) + 1;
            }
            a = @as(i32, 1) << k;
        }
        const v: i32 = @as(i32, @intCast(self.readLiteral(k))) + a;
        return if (ref * 2 <= n)
            invRecenter(ref, v)
        else
            n - 1 - invRecenter(n - 1 - ref, v);
    }

    fn invRecenter(r: i32, v: i32) i32 {
        if (v > 2 * r) return v;
        if ((v & 1) != 0) return r - ((v + 1) >> 1);
        return r + (v >> 1);
    }

    /// Reads a high-magnitude coefficient token (`coeff_br`, 3+0..12+3) using a 4-element CDF.
    pub fn readHiTok(self: *Ec, cdf: *[4]u16) u32 {
        var tok_br: u32 = @intCast(self.readSymbol(cdf, 3));
        var tok: u32 = 3 + tok_br;
        if (tok_br == 3) {
            tok_br = @intCast(self.readSymbol(cdf, 3));
            tok = 6 + tok_br;
            if (tok_br == 3) {
                tok_br = @intCast(self.readSymbol(cdf, 3));
                tok = 9 + tok_br;
                if (tok_br == 3) {
                    tok = 12 + @as(u32, @intCast(self.readSymbol(cdf, 3)));
                }
            }
        }
        return tok;
    }

    /// Reads a signed delta_q / delta_lf value matching AV1 §5.11.45 / dav1d decode.c.
    pub fn readDelta(self: *Ec, cdf: []u16) i32 {
        var abs_v: i32 = @intCast(self.readSymbol(cdf, 3));
        if (abs_v == 3) {
            const n_bits: u5 = @intCast(1 + self.readLiteral(3));
            abs_v = @as(i32, @intCast(self.readLiteral(n_bits))) + 1 + (@as(i32, 1) << n_bits);
        }
        if (abs_v == 0) return 0;
        const sign = self.readBool();
        return if (sign == 1) -abs_v else abs_v;
    }
};

test "Ec readSymbol and updateCdf basics" {
    const data = [_]u8{ 0x5A, 0x3C, 0xF0, 0x11, 0x99, 0xAA, 0x55, 0x00 };
    var ec = Ec.init(&data, false);
    var cdf = [_]u16{ 24576, 16384, 8192, 0 }; // uniform 4-symbol inverted CDF + count=0
    const s = ec.readSymbol(&cdf, 3);
    try std.testing.expect(s <= 3);
    try std.testing.expectEqual(@as(u16, 1), cdf[3]);
    // Ensure CDF remains monotonic non-increasing
    try std.testing.expect(cdf[0] >= cdf[1] and cdf[1] >= cdf[2]);

    const b = ec.readLiteral(4);
    try std.testing.expect(b < 16);
}
