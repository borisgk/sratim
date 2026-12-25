// Portions derived from VideoLAN dav1d (src/itx_tmpl.c).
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

const clipSample = common.clipSample;

inline fn clip(v: i32, min_v: i32, max_v: i32) i32 {
    return std.math.clamp(v, min_v, max_v);
}

/// AV1 1D inverse DCT-4 (matching dav1d `inv_dct4_1d_internal_c`).
fn invDct4(c: []i32, stride: usize, min_v: i32, max_v: i32, comptime tx64: bool) void {
    const in0 = c[0 * stride];
    const in1 = c[1 * stride];
    var t0: i32 = undefined;
    var t1: i32 = undefined;
    var t2: i32 = undefined;
    var t3: i32 = undefined;
    if (tx64) {
        t0 = (in0 * 181 + 128) >> 8;
        t1 = t0;
        t2 = (in1 * 1567 + 2048) >> 12;
        t3 = (in1 * 3784 + 2048) >> 12;
    } else {
        const in2 = c[2 * stride];
        const in3 = c[3 * stride];
        t0 = ((in0 + in2) * 181 + 128) >> 8;
        t1 = ((in0 - in2) * 181 + 128) >> 8;
        t2 = ((in1 * 1567 - in3 * (3784 - 4096) + 2048) >> 12) - in3;
        t3 = ((in1 * (3784 - 4096) + in3 * 1567 + 2048) >> 12) + in1;
    }
    c[0 * stride] = clip(t0 + t3, min_v, max_v);
    c[1 * stride] = clip(t1 + t2, min_v, max_v);
    c[2 * stride] = clip(t1 - t2, min_v, max_v);
    c[3 * stride] = clip(t0 - t3, min_v, max_v);
}

fn invDct8(c: []i32, stride: usize, min_v: i32, max_v: i32, comptime tx64: bool) void {
    invDct4(c, stride << 1, min_v, max_v, tx64);
    const in1 = c[1 * stride];
    const in3 = c[3 * stride];
    var t4a: i32 = undefined;
    var t5a: i32 = undefined;
    var t6a: i32 = undefined;
    var t7a: i32 = undefined;
    if (tx64) {
        t4a = (in1 * 799 + 2048) >> 12;
        t5a = (in3 * -2276 + 2048) >> 12;
        t6a = (in3 * 3406 + 2048) >> 12;
        t7a = (in1 * 4017 + 2048) >> 12;
    } else {
        const in5 = c[5 * stride];
        const in7 = c[7 * stride];
        t4a = ((in1 * 799 - in7 * (4017 - 4096) + 2048) >> 12) - in7;
        t5a = (in5 * 1703 - in3 * 1138 + 1024) >> 11;
        t6a = (in5 * 1138 + in3 * 1703 + 1024) >> 11;
        t7a = ((in1 * (4017 - 4096) + in7 * 799 + 2048) >> 12) + in1;
    }
    const t4 = clip(t4a + t5a, min_v, max_v);
    t5a = clip(t4a - t5a, min_v, max_v);
    const t7 = clip(t7a + t6a, min_v, max_v);
    t6a = clip(t7a - t6a, min_v, max_v);
    const t5 = ((t6a - t5a) * 181 + 128) >> 8;
    const t6 = ((t6a + t5a) * 181 + 128) >> 8;

    const t0 = c[0 * stride];
    const t1 = c[2 * stride];
    const t2 = c[4 * stride];
    const t3 = c[6 * stride];
    c[0 * stride] = clip(t0 + t7, min_v, max_v);
    c[1 * stride] = clip(t1 + t6, min_v, max_v);
    c[2 * stride] = clip(t2 + t5, min_v, max_v);
    c[3 * stride] = clip(t3 + t4, min_v, max_v);
    c[4 * stride] = clip(t3 - t4, min_v, max_v);
    c[5 * stride] = clip(t2 - t5, min_v, max_v);
    c[6 * stride] = clip(t1 - t6, min_v, max_v);
    c[7 * stride] = clip(t0 - t7, min_v, max_v);
}

fn invDct16(c: []i32, stride: usize, min_v: i32, max_v: i32, comptime tx64: bool) void {
    invDct8(c, stride << 1, min_v, max_v, tx64);
    const in1 = c[1 * stride];
    const in3 = c[3 * stride];
    const in5 = c[5 * stride];
    const in7 = c[7 * stride];
    var t8a: i32 = undefined;
    var t9a: i32 = undefined;
    var t10a: i32 = undefined;
    var t11a: i32 = undefined;
    var t12a: i32 = undefined;
    var t13a: i32 = undefined;
    var t14a: i32 = undefined;
    var t15a: i32 = undefined;
    if (tx64) {
        t8a = (in1 * 401 + 2048) >> 12;
        t9a = (in7 * -2598 + 2048) >> 12;
        t10a = (in5 * 1931 + 2048) >> 12;
        t11a = (in3 * -1189 + 2048) >> 12;
        t12a = (in3 * 3920 + 2048) >> 12;
        t13a = (in5 * 3612 + 2048) >> 12;
        t14a = (in7 * 3166 + 2048) >> 12;
        t15a = (in1 * 4076 + 2048) >> 12;
    } else {
        const in9 = c[9 * stride];
        const in11 = c[11 * stride];
        const in13 = c[13 * stride];
        const in15 = c[15 * stride];
        t8a = ((in1 * 401 - in15 * (4076 - 4096) + 2048) >> 12) - in15;
        t9a = (in9 * 1583 - in7 * 1299 + 1024) >> 11;
        t10a = ((in5 * 1931 - in11 * (3612 - 4096) + 2048) >> 12) - in11;
        t11a = ((in13 * (3920 - 4096) - in3 * 1189 + 2048) >> 12) + in13;
        t12a = ((in13 * 1189 + in3 * (3920 - 4096) + 2048) >> 12) + in3;
        t13a = ((in5 * (3612 - 4096) + in11 * 1931 + 2048) >> 12) + in5;
        t14a = (in9 * 1299 + in7 * 1583 + 1024) >> 11;
        t15a = ((in1 * (4076 - 4096) + in15 * 401 + 2048) >> 12) + in1;
    }
    const t8 = clip(t8a + t9a, min_v, max_v);
    var t9 = clip(t8a - t9a, min_v, max_v);
    var t10 = clip(t11a - t10a, min_v, max_v);
    const t11 = clip(t11a + t10a, min_v, max_v);
    const t12 = clip(t12a + t13a, min_v, max_v);
    const t13 = clip(t12a - t13a, min_v, max_v);
    const t14 = clip(t15a - t14a, min_v, max_v);
    const t15 = clip(t15a + t14a, min_v, max_v);

    t9a = ((t14 * 1567 - t9 * (3784 - 4096) + 2048) >> 12) - t9;
    t14a = ((t14 * (3784 - 4096) + t9 * 1567 + 2048) >> 12) + t14;
    t10a = ((-(t13 * (3784 - 4096) + t10 * 1567) + 2048) >> 12) - t13;
    t13a = ((t13 * 1567 - t10 * (3784 - 4096) + 2048) >> 12) - t10;

    t8a = clip(t8 + t11, min_v, max_v);
    t9 = clip(t9a + t10a, min_v, max_v);
    t10 = clip(t9a - t10a, min_v, max_v);
    t11a = clip(t8 - t11, min_v, max_v);
    t12a = clip(t15 - t12, min_v, max_v);
    const t13o = clip(t14a - t13a, min_v, max_v);
    const t14o = clip(t14a + t13a, min_v, max_v);
    t15a = clip(t15 + t12, min_v, max_v);

    t10a = ((t13o - t10) * 181 + 128) >> 8;
    t13a = ((t13o + t10) * 181 + 128) >> 8;
    const t11o = ((t12a - t11a) * 181 + 128) >> 8;
    const t12o = ((t12a + t11a) * 181 + 128) >> 8;

    const t0 = c[0 * stride];
    const t1 = c[2 * stride];
    const t2 = c[4 * stride];
    const t3 = c[6 * stride];
    const t4 = c[8 * stride];
    const t5 = c[10 * stride];
    const t6 = c[12 * stride];
    const t7 = c[14 * stride];

    c[0 * stride] = clip(t0 + t15a, min_v, max_v);
    c[1 * stride] = clip(t1 + t14o, min_v, max_v);
    c[2 * stride] = clip(t2 + t13a, min_v, max_v);
    c[3 * stride] = clip(t3 + t12o, min_v, max_v);
    c[4 * stride] = clip(t4 + t11o, min_v, max_v);
    c[5 * stride] = clip(t5 + t10a, min_v, max_v);
    c[6 * stride] = clip(t6 + t9, min_v, max_v);
    c[7 * stride] = clip(t7 + t8a, min_v, max_v);
    c[8 * stride] = clip(t7 - t8a, min_v, max_v);
    c[9 * stride] = clip(t6 - t9, min_v, max_v);
    c[10 * stride] = clip(t5 - t10a, min_v, max_v);
    c[11 * stride] = clip(t4 - t11o, min_v, max_v);
    c[12 * stride] = clip(t3 - t12o, min_v, max_v);
    c[13 * stride] = clip(t2 - t13a, min_v, max_v);
    c[14 * stride] = clip(t1 - t14o, min_v, max_v);
    c[15 * stride] = clip(t0 - t15a, min_v, max_v);
}

fn invDct32(c: []i32, stride: usize, min_v: i32, max_v: i32, comptime tx64: bool) void {
    invDct16(c, stride << 1, min_v, max_v, tx64);
    const in1 = c[1 * stride];
    const in3 = c[3 * stride];
    const in5 = c[5 * stride];
    const in7 = c[7 * stride];
    const in9 = c[9 * stride];
    const in11 = c[11 * stride];
    const in13 = c[13 * stride];
    const in15 = c[15 * stride];

    var t16a: i32 = undefined;
    var t17a: i32 = undefined;
    var t18a: i32 = undefined;
    var t19a: i32 = undefined;
    var t20a: i32 = undefined;
    var t21a: i32 = undefined;
    var t22a: i32 = undefined;
    var t23a: i32 = undefined;
    var t24a: i32 = undefined;
    var t25a: i32 = undefined;
    var t26a: i32 = undefined;
    var t27a: i32 = undefined;
    var t28a: i32 = undefined;
    var t29a: i32 = undefined;
    var t30a: i32 = undefined;
    var t31a: i32 = undefined;

    if (tx64) {
        t16a = (in1 * 201 + 2048) >> 12;
        t17a = (in15 * -2751 + 2048) >> 12;
        t18a = (in9 * 1751 + 2048) >> 12;
        t19a = (in7 * -1380 + 2048) >> 12;
        t20a = (in5 * 995 + 2048) >> 12;
        t21a = (in11 * -2106 + 2048) >> 12;
        t22a = (in13 * 2440 + 2048) >> 12;
        t23a = (in3 * -601 + 2048) >> 12;
        t24a = (in3 * 4052 + 2048) >> 12;
        t25a = (in13 * 3290 + 2048) >> 12;
        t26a = (in11 * 3513 + 2048) >> 12;
        t27a = (in5 * 3973 + 2048) >> 12;
        t28a = (in7 * 3857 + 2048) >> 12;
        t29a = (in9 * 3703 + 2048) >> 12;
        t30a = (in15 * 3035 + 2048) >> 12;
        t31a = (in1 * 4091 + 2048) >> 12;
    } else {
        const in17 = c[17 * stride];
        const in19 = c[19 * stride];
        const in21 = c[21 * stride];
        const in23 = c[23 * stride];
        const in25 = c[25 * stride];
        const in27 = c[27 * stride];
        const in29 = c[29 * stride];
        const in31 = c[31 * stride];
        t16a = ((in1 * 201 - in31 * (4091 - 4096) + 2048) >> 12) - in31;
        t17a = ((in17 * (3035 - 4096) - in15 * 2751 + 2048) >> 12) + in17;
        t18a = ((in9 * 1751 - in23 * (3703 - 4096) + 2048) >> 12) - in23;
        t19a = ((in25 * (3857 - 4096) - in7 * 1380 + 2048) >> 12) + in25;
        t20a = ((in5 * 995 - in27 * (3973 - 4096) + 2048) >> 12) - in27;
        t21a = ((in21 * (3513 - 4096) - in11 * 2106 + 2048) >> 12) + in21;
        t22a = (in13 * 1220 - in19 * 1645 + 1024) >> 11;
        t23a = ((in29 * (4052 - 4096) - in3 * 601 + 2048) >> 12) + in29;
        t24a = ((in29 * 601 + in3 * (4052 - 4096) + 2048) >> 12) + in3;
        t25a = (in13 * 1645 + in19 * 1220 + 1024) >> 11;
        t26a = ((in21 * 2106 + in11 * (3513 - 4096) + 2048) >> 12) + in11;
        t27a = ((in5 * (3973 - 4096) + in27 * 995 + 2048) >> 12) + in5;
        t28a = ((in25 * 1380 + in7 * (3857 - 4096) + 2048) >> 12) + in7;
        t29a = ((in9 * (3703 - 4096) + in23 * 1751 + 2048) >> 12) + in9;
        t30a = ((in17 * 2751 + in15 * (3035 - 4096) + 2048) >> 12) + in15;
        t31a = ((in1 * (4091 - 4096) + in31 * 201 + 2048) >> 12) + in1;
    }

    var t16 = clip(t16a + t17a, min_v, max_v);
    var t17 = clip(t16a - t17a, min_v, max_v);
    var t18 = clip(t19a - t18a, min_v, max_v);
    var t19 = clip(t19a + t18a, min_v, max_v);
    var t20 = clip(t20a + t21a, min_v, max_v);
    var t21 = clip(t20a - t21a, min_v, max_v);
    var t22 = clip(t23a - t22a, min_v, max_v);
    var t23 = clip(t23a + t22a, min_v, max_v);
    var t24 = clip(t24a + t25a, min_v, max_v);
    var t25 = clip(t24a - t25a, min_v, max_v);
    var t26 = clip(t27a - t26a, min_v, max_v);
    var t27 = clip(t27a + t26a, min_v, max_v);
    var t28 = clip(t28a + t29a, min_v, max_v);
    var t29 = clip(t28a - t29a, min_v, max_v);
    var t30 = clip(t31a - t30a, min_v, max_v);
    var t31 = clip(t31a + t30a, min_v, max_v);

    t17a = ((t30 * 799 - t17 * (4017 - 4096) + 2048) >> 12) - t17;
    t30a = ((t30 * (4017 - 4096) + t17 * 799 + 2048) >> 12) + t30;
    t18a = ((-(t29 * (4017 - 4096) + t18 * 799) + 2048) >> 12) - t29;
    t29a = ((t29 * 799 - t18 * (4017 - 4096) + 2048) >> 12) - t18;
    t21a = (t26 * 1703 - t21 * 1138 + 1024) >> 11;
    t26a = (t26 * 1138 + t21 * 1703 + 1024) >> 11;
    t22a = (-(t25 * 1138 + t22 * 1703) + 1024) >> 11;
    t25a = (t25 * 1703 - t22 * 1138 + 1024) >> 11;

    t16a = clip(t16 + t19, min_v, max_v);
    t17 = clip(t17a + t18a, min_v, max_v);
    t18 = clip(t17a - t18a, min_v, max_v);
    t19a = clip(t16 - t19, min_v, max_v);
    t20a = clip(t23 - t20, min_v, max_v);
    t21 = clip(t22a - t21a, min_v, max_v);
    t22 = clip(t22a + t21a, min_v, max_v);
    t23a = clip(t23 + t20, min_v, max_v);
    t24a = clip(t24 + t27, min_v, max_v);
    t25 = clip(t25a + t26a, min_v, max_v);
    t26 = clip(t25a - t26a, min_v, max_v);
    t27a = clip(t24 - t27, min_v, max_v);
    t28a = clip(t31 - t28, min_v, max_v);
    t29 = clip(t30a - t29a, min_v, max_v);
    t30 = clip(t30a + t29a, min_v, max_v);
    t31a = clip(t31 + t28, min_v, max_v);

    t18a = ((t29 * 1567 - t18 * (3784 - 4096) + 2048) >> 12) - t18;
    t29a = ((t29 * (3784 - 4096) + t18 * 1567 + 2048) >> 12) + t29;
    t19 = ((t28a * 1567 - t19a * (3784 - 4096) + 2048) >> 12) - t19a;
    t28 = ((t28a * (3784 - 4096) + t19a * 1567 + 2048) >> 12) + t28a;
    t20 = ((-(t27a * (3784 - 4096) + t20a * 1567) + 2048) >> 12) - t27a;
    t27 = ((t27a * 1567 - t20a * (3784 - 4096) + 2048) >> 12) - t20a;
    t21a = ((-(t26 * (3784 - 4096) + t21 * 1567) + 2048) >> 12) - t26;
    t26a = ((t26 * 1567 - t21 * (3784 - 4096) + 2048) >> 12) - t21;

    t16 = clip(t16a + t23a, min_v, max_v);
    t17a = clip(t17 + t22, min_v, max_v);
    t18 = clip(t18a + t21a, min_v, max_v);
    t19a = clip(t19 + t20, min_v, max_v);
    t20a = clip(t19 - t20, min_v, max_v);
    t21 = clip(t18a - t21a, min_v, max_v);
    t22a = clip(t17 - t22, min_v, max_v);
    t23 = clip(t16a - t23a, min_v, max_v);
    t24 = clip(t31a - t24a, min_v, max_v);
    t25a = clip(t30 - t25, min_v, max_v);
    t26 = clip(t29a - t26a, min_v, max_v);
    t27a = clip(t28 - t27, min_v, max_v);
    t28a = clip(t28 + t27, min_v, max_v);
    t29 = clip(t29a + t26a, min_v, max_v);
    t30a = clip(t30 + t25, min_v, max_v);
    t31 = clip(t31a + t24a, min_v, max_v);

    t20 = ((t27a - t20a) * 181 + 128) >> 8;
    t27 = ((t27a + t20a) * 181 + 128) >> 8;
    t21a = ((t26 - t21) * 181 + 128) >> 8;
    t26a = ((t26 + t21) * 181 + 128) >> 8;
    t22 = ((t25a - t22a) * 181 + 128) >> 8;
    t25 = ((t25a + t22a) * 181 + 128) >> 8;
    t23a = ((t24 - t23) * 181 + 128) >> 8;
    t24a = ((t24 + t23) * 181 + 128) >> 8;

    const t0 = c[0 * stride];
    const t1 = c[2 * stride];
    const t2 = c[4 * stride];
    const t3 = c[6 * stride];
    const t4 = c[8 * stride];
    const t5 = c[10 * stride];
    const t6 = c[12 * stride];
    const t7 = c[14 * stride];
    const t8 = c[16 * stride];
    const t9 = c[18 * stride];
    const t10 = c[20 * stride];
    const t11 = c[22 * stride];
    const t12 = c[24 * stride];
    const t13 = c[26 * stride];
    const t14 = c[28 * stride];
    const t15 = c[30 * stride];

    c[0 * stride] = clip(t0 + t31, min_v, max_v);
    c[1 * stride] = clip(t1 + t30a, min_v, max_v);
    c[2 * stride] = clip(t2 + t29, min_v, max_v);
    c[3 * stride] = clip(t3 + t28a, min_v, max_v);
    c[4 * stride] = clip(t4 + t27, min_v, max_v);
    c[5 * stride] = clip(t5 + t26a, min_v, max_v);
    c[6 * stride] = clip(t6 + t25, min_v, max_v);
    c[7 * stride] = clip(t7 + t24a, min_v, max_v);
    c[8 * stride] = clip(t8 + t23a, min_v, max_v);
    c[9 * stride] = clip(t9 + t22, min_v, max_v);
    c[10 * stride] = clip(t10 + t21a, min_v, max_v);
    c[11 * stride] = clip(t11 + t20, min_v, max_v);
    c[12 * stride] = clip(t12 + t19a, min_v, max_v);
    c[13 * stride] = clip(t13 + t18, min_v, max_v);
    c[14 * stride] = clip(t14 + t17a, min_v, max_v);
    c[15 * stride] = clip(t15 + t16, min_v, max_v);
    c[16 * stride] = clip(t15 - t16, min_v, max_v);
    c[17 * stride] = clip(t14 - t17a, min_v, max_v);
    c[18 * stride] = clip(t13 - t18, min_v, max_v);
    c[19 * stride] = clip(t12 - t19a, min_v, max_v);
    c[20 * stride] = clip(t11 - t20, min_v, max_v);
    c[21 * stride] = clip(t10 - t21a, min_v, max_v);
    c[22 * stride] = clip(t9 - t22, min_v, max_v);
    c[23 * stride] = clip(t8 - t23a, min_v, max_v);
    c[24 * stride] = clip(t7 - t24a, min_v, max_v);
    c[25 * stride] = clip(t6 - t25, min_v, max_v);
    c[26 * stride] = clip(t5 - t26a, min_v, max_v);
    c[27 * stride] = clip(t4 - t27, min_v, max_v);
    c[28 * stride] = clip(t3 - t28a, min_v, max_v);
    c[29 * stride] = clip(t2 - t29, min_v, max_v);
    c[30 * stride] = clip(t1 - t30a, min_v, max_v);
    c[31 * stride] = clip(t0 - t31, min_v, max_v);
}

fn invDct64(c: []i32, stride: usize, min_v: i32, max_v: i32) void {
    invDct32(c, stride << 1, min_v, max_v, true);
    const in1 = c[1 * stride];
    const in3 = c[3 * stride];
    const in5 = c[5 * stride];
    const in7 = c[7 * stride];
    const in9 = c[9 * stride];
    const in11 = c[11 * stride];
    const in13 = c[13 * stride];
    const in15 = c[15 * stride];
    const in17 = c[17 * stride];
    const in19 = c[19 * stride];
    const in21 = c[21 * stride];
    const in23 = c[23 * stride];
    const in25 = c[25 * stride];
    const in27 = c[27 * stride];
    const in29 = c[29 * stride];
    const in31 = c[31 * stride];

    var t32a = (in1 * 101 + 2048) >> 12;
    var t33a = (in31 * -2824 + 2048) >> 12;
    var t34a = (in17 * 1660 + 2048) >> 12;
    var t35a = (in15 * -1474 + 2048) >> 12;
    var t36a = (in9 * 897 + 2048) >> 12;
    var t37a = (in23 * -2191 + 2048) >> 12;
    var t38a = (in25 * 2359 + 2048) >> 12;
    var t39a = (in7 * -700 + 2048) >> 12;
    var t40a = (in5 * 501 + 2048) >> 12;
    var t41a = (in27 * -2520 + 2048) >> 12;
    var t42a = (in21 * 2019 + 2048) >> 12;
    var t43a = (in11 * -1092 + 2048) >> 12;
    var t44a = (in13 * 1285 + 2048) >> 12;
    var t45a = (in19 * -1842 + 2048) >> 12;
    var t46a = (in29 * 2675 + 2048) >> 12;
    var t47a = (in3 * -301 + 2048) >> 12;
    var t48a = (in3 * 4085 + 2048) >> 12;
    var t49a = (in29 * 3102 + 2048) >> 12;
    var t50a = (in19 * 3659 + 2048) >> 12;
    var t51a = (in13 * 3889 + 2048) >> 12;
    var t52a = (in11 * 3948 + 2048) >> 12;
    var t53a = (in21 * 3564 + 2048) >> 12;
    var t54a = (in27 * 3229 + 2048) >> 12;
    var t55a = (in5 * 4065 + 2048) >> 12;
    var t56a = (in7 * 4036 + 2048) >> 12;
    var t57a = (in25 * 3349 + 2048) >> 12;
    var t58a = (in23 * 3461 + 2048) >> 12;
    var t59a = (in9 * 3996 + 2048) >> 12;
    var t60a = (in15 * 3822 + 2048) >> 12;
    var t61a = (in17 * 3745 + 2048) >> 12;
    var t62a = (in31 * 2967 + 2048) >> 12;
    var t63a = (in1 * 4095 + 2048) >> 12;

    var t32 = clip(t32a + t33a, min_v, max_v);
    var t33 = clip(t32a - t33a, min_v, max_v);
    var t34 = clip(t35a - t34a, min_v, max_v);
    var t35 = clip(t35a + t34a, min_v, max_v);
    var t36 = clip(t36a + t37a, min_v, max_v);
    var t37 = clip(t36a - t37a, min_v, max_v);
    var t38 = clip(t39a - t38a, min_v, max_v);
    var t39 = clip(t39a + t38a, min_v, max_v);
    var t40 = clip(t40a + t41a, min_v, max_v);
    var t41 = clip(t40a - t41a, min_v, max_v);
    var t42 = clip(t43a - t42a, min_v, max_v);
    var t43 = clip(t43a + t42a, min_v, max_v);
    var t44 = clip(t44a + t45a, min_v, max_v);
    var t45 = clip(t44a - t45a, min_v, max_v);
    var t46 = clip(t47a - t46a, min_v, max_v);
    var t47 = clip(t47a + t46a, min_v, max_v);
    var t48 = clip(t48a + t49a, min_v, max_v);
    var t49 = clip(t48a - t49a, min_v, max_v);
    var t50 = clip(t51a - t50a, min_v, max_v);
    var t51 = clip(t51a + t50a, min_v, max_v);
    var t52 = clip(t52a + t53a, min_v, max_v);
    var t53 = clip(t52a - t53a, min_v, max_v);
    var t54 = clip(t55a - t54a, min_v, max_v);
    var t55 = clip(t55a + t54a, min_v, max_v);
    var t56 = clip(t56a + t57a, min_v, max_v);
    var t57 = clip(t56a - t57a, min_v, max_v);
    var t58 = clip(t59a - t58a, min_v, max_v);
    var t59 = clip(t59a + t58a, min_v, max_v);
    var t60 = clip(t60a + t61a, min_v, max_v);
    var t61 = clip(t60a - t61a, min_v, max_v);
    var t62 = clip(t63a - t62a, min_v, max_v);
    var t63 = clip(t63a + t62a, min_v, max_v);

    t33a = ((t33 * (4096 - 4076) + t62 * 401 + 2048) >> 12) - t33;
    t34a = ((t34 * -401 + t61 * (4096 - 4076) + 2048) >> 12) - t61;
    t37a = (t37 * -1299 + t58 * 1583 + 1024) >> 11;
    t38a = (t38 * -1583 + t57 * -1299 + 1024) >> 11;
    t41a = ((t41 * (4096 - 3612) + t54 * 1931 + 2048) >> 12) - t41;
    t42a = ((t42 * -1931 + t53 * (4096 - 3612) + 2048) >> 12) - t53;
    t45a = ((t45 * -1189 + t50 * (3920 - 4096) + 2048) >> 12) + t50;
    t46a = ((t46 * (4096 - 3920) + t49 * -1189 + 2048) >> 12) - t46;
    t49a = ((t46 * -1189 + t49 * (3920 - 4096) + 2048) >> 12) + t49;
    t50a = ((t45 * (3920 - 4096) + t50 * 1189 + 2048) >> 12) + t45;
    t53a = ((t42 * (4096 - 3612) + t53 * 1931 + 2048) >> 12) - t42;
    t54a = ((t41 * 1931 + t54 * (3612 - 4096) + 2048) >> 12) + t54;
    t57a = (t38 * -1299 + t57 * 1583 + 1024) >> 11;
    t58a = (t37 * 1583 + t58 * 1299 + 1024) >> 11;
    t61a = ((t34 * (4096 - 4076) + t61 * 401 + 2048) >> 12) - t34;
    t62a = ((t33 * 401 + t62 * (4076 - 4096) + 2048) >> 12) + t62;

    t32a = clip(t32 + t35, min_v, max_v);
    t33 = clip(t33a + t34a, min_v, max_v);
    t34 = clip(t33a - t34a, min_v, max_v);
    t35a = clip(t32 - t35, min_v, max_v);
    t36a = clip(t39 - t36, min_v, max_v);
    t37 = clip(t38a - t37a, min_v, max_v);
    t38 = clip(t38a + t37a, min_v, max_v);
    t39a = clip(t39 + t36, min_v, max_v);
    t40a = clip(t40 + t43, min_v, max_v);
    t41 = clip(t41a + t42a, min_v, max_v);
    t42 = clip(t41a - t42a, min_v, max_v);
    t43a = clip(t40 - t43, min_v, max_v);
    t44a = clip(t47 - t44, min_v, max_v);
    t45 = clip(t46a - t45a, min_v, max_v);
    t46 = clip(t46a + t45a, min_v, max_v);
    t47a = clip(t47 + t44, min_v, max_v);
    t48a = clip(t48 + t51, min_v, max_v);
    t49 = clip(t49a + t50a, min_v, max_v);
    t50 = clip(t49a - t50a, min_v, max_v);
    t51a = clip(t48 - t51, min_v, max_v);
    t52a = clip(t55 - t52, min_v, max_v);
    t53 = clip(t54a - t53a, min_v, max_v);
    t54 = clip(t54a + t53a, min_v, max_v);
    t55a = clip(t55 + t52, min_v, max_v);
    t56a = clip(t56 + t59, min_v, max_v);
    t57 = clip(t57a + t58a, min_v, max_v);
    t58 = clip(t57a - t58a, min_v, max_v);
    t59a = clip(t56 - t59, min_v, max_v);
    t60a = clip(t63 - t60, min_v, max_v);
    t61 = clip(t62a - t61a, min_v, max_v);
    t62 = clip(t62a + t61a, min_v, max_v);
    t63a = clip(t63 + t60, min_v, max_v);

    t34a = ((t34 * (4096 - 4017) + t61 * 799 + 2048) >> 12) - t34;
    t35 = ((t35a * (4096 - 4017) + t60a * 799 + 2048) >> 12) - t35a;
    t36 = ((t36a * -799 + t59a * (4096 - 4017) + 2048) >> 12) - t59a;
    t37a = ((t37 * -799 + t58 * (4096 - 4017) + 2048) >> 12) - t58;
    t42a = (t42 * -1138 + t53 * 1703 + 1024) >> 11;
    t43 = (t43a * -1138 + t52a * 1703 + 1024) >> 11;
    t44 = (t44a * -1703 + t51a * -1138 + 1024) >> 11;
    t45a = (t45 * -1703 + t50 * -1138 + 1024) >> 11;
    t50a = (t45 * -1138 + t50 * 1703 + 1024) >> 11;
    t51 = (t44a * -1138 + t51a * 1703 + 1024) >> 11;
    t52 = (t43a * 1703 + t52a * 1138 + 1024) >> 11;
    t53a = (t42 * 1703 + t53 * 1138 + 1024) >> 11;
    t58a = ((t37 * (4096 - 4017) + t58 * 799 + 2048) >> 12) - t37;
    t59 = ((t36a * (4096 - 4017) + t59a * 799 + 2048) >> 12) - t36a;
    t60 = ((t35a * 799 + t60a * (4017 - 4096) + 2048) >> 12) + t60a;
    t61a = ((t34 * 799 + t61 * (4017 - 4096) + 2048) >> 12) + t61;

    t32 = clip(t32a + t39a, min_v, max_v);
    t33a = clip(t33 + t38, min_v, max_v);
    t34 = clip(t34a + t37a, min_v, max_v);
    t35a = clip(t35 + t36, min_v, max_v);
    t36a = clip(t35 - t36, min_v, max_v);
    t37 = clip(t34a - t37a, min_v, max_v);
    t38a = clip(t33 - t38, min_v, max_v);
    t39 = clip(t32a - t39a, min_v, max_v);
    t40 = clip(t47a - t40a, min_v, max_v);
    t41a = clip(t46 - t41, min_v, max_v);
    t42 = clip(t45a - t42a, min_v, max_v);
    t43a = clip(t44 - t43, min_v, max_v);
    t44a = clip(t44 + t43, min_v, max_v);
    t45 = clip(t45a + t42a, min_v, max_v);
    t46a = clip(t46 + t41, min_v, max_v);
    t47 = clip(t47a + t40a, min_v, max_v);
    t48 = clip(t48a + t55a, min_v, max_v);
    t49a = clip(t49 + t54, min_v, max_v);
    t50 = clip(t50a + t53a, min_v, max_v);
    t51a = clip(t51 + t52, min_v, max_v);
    t52a = clip(t51 - t52, min_v, max_v);
    t53 = clip(t50a - t53a, min_v, max_v);
    t54a = clip(t49 - t54, min_v, max_v);
    t55 = clip(t48a - t55a, min_v, max_v);
    t56 = clip(t63a - t56a, min_v, max_v);
    t57a = clip(t62 - t57, min_v, max_v);
    t58 = clip(t61a - t58a, min_v, max_v);
    t59a = clip(t60 - t59, min_v, max_v);
    t60a = clip(t60 + t59, min_v, max_v);
    t61 = clip(t61a + t58a, min_v, max_v);
    t62a = clip(t62 + t57, min_v, max_v);
    t63 = clip(t63a + t56a, min_v, max_v);

    t36 = ((t36a * (4096 - 3784) + t59a * 1567 + 2048) >> 12) - t36a;
    t37a = ((t37 * (4096 - 3784) + t58 * 1567 + 2048) >> 12) - t37;
    t38 = ((t38a * (4096 - 3784) + t57a * 1567 + 2048) >> 12) - t38a;
    t39a = ((t39 * (4096 - 3784) + t56 * 1567 + 2048) >> 12) - t39;
    t40a = ((t40 * -1567 + t55 * (4096 - 3784) + 2048) >> 12) - t55;
    t41 = ((t41a * -1567 + t54a * (4096 - 3784) + 2048) >> 12) - t54a;
    t42a = ((t42 * -1567 + t53 * (4096 - 3784) + 2048) >> 12) - t53;
    t43 = ((t43a * -1567 + t52a * (4096 - 3784) + 2048) >> 12) - t52a;
    t52 = ((t43a * (4096 - 3784) + t52a * 1567 + 2048) >> 12) - t43a;
    t53a = ((t42 * (4096 - 3784) + t53 * 1567 + 2048) >> 12) - t42;
    t54 = ((t41a * (4096 - 3784) + t54a * 1567 + 2048) >> 12) - t41a;
    t55a = ((t40 * (4096 - 3784) + t55 * 1567 + 2048) >> 12) - t40;
    t56a = ((t39 * 1567 + t56 * (3784 - 4096) + 2048) >> 12) + t56;
    t57 = ((t38a * 1567 + t57a * (3784 - 4096) + 2048) >> 12) + t57a;
    t58a = ((t37 * 1567 + t58 * (3784 - 4096) + 2048) >> 12) + t58;
    t59 = ((t36a * 1567 + t59a * (3784 - 4096) + 2048) >> 12) + t59a;

    t32a = clip(t32 + t47, min_v, max_v);
    t33 = clip(t33a + t46a, min_v, max_v);
    t34a = clip(t34 + t45, min_v, max_v);
    t35 = clip(t35a + t44a, min_v, max_v);
    t36a = clip(t36 + t43, min_v, max_v);
    t37 = clip(t37a + t42a, min_v, max_v);
    t38a = clip(t38 + t41, min_v, max_v);
    t39 = clip(t39a + t40a, min_v, max_v);
    t40 = clip(t39a - t40a, min_v, max_v);
    t41a = clip(t38 - t41, min_v, max_v);
    t42 = clip(t37a - t42a, min_v, max_v);
    t43a = clip(t36 - t43, min_v, max_v);
    t44 = clip(t35a - t44a, min_v, max_v);
    t45a = clip(t34 - t45, min_v, max_v);
    t46 = clip(t33a - t46a, min_v, max_v);
    t47a = clip(t32 - t47, min_v, max_v);
    t48a = clip(t63 - t48, min_v, max_v);
    t49 = clip(t62a - t49a, min_v, max_v);
    t50a = clip(t61 - t50, min_v, max_v);
    t51 = clip(t60a - t51a, min_v, max_v);
    t52a = clip(t59 - t52, min_v, max_v);
    t53 = clip(t58a - t53a, min_v, max_v);
    t54a = clip(t57 - t54, min_v, max_v);
    t55 = clip(t56a - t55a, min_v, max_v);
    t56 = clip(t56a + t55a, min_v, max_v);
    t57a = clip(t57 + t54, min_v, max_v);
    t58 = clip(t58a + t53a, min_v, max_v);
    t59a = clip(t59 + t52, min_v, max_v);
    t60 = clip(t60a + t51a, min_v, max_v);
    t61a = clip(t61 + t50, min_v, max_v);
    t62 = clip(t62a + t49a, min_v, max_v);
    t63a = clip(t63 + t48, min_v, max_v);

    t40a = ((t55 - t40) * 181 + 128) >> 8;
    t41 = ((t54a - t41a) * 181 + 128) >> 8;
    t42a = ((t53 - t42) * 181 + 128) >> 8;
    t43 = ((t52a - t43a) * 181 + 128) >> 8;
    t44a = ((t51 - t44) * 181 + 128) >> 8;
    t45 = ((t50a - t45a) * 181 + 128) >> 8;
    t46a = ((t49 - t46) * 181 + 128) >> 8;
    t47 = ((t48a - t47a) * 181 + 128) >> 8;
    t48 = ((t47a + t48a) * 181 + 128) >> 8;
    t49a = ((t46 + t49) * 181 + 128) >> 8;
    t50 = ((t45a + t50a) * 181 + 128) >> 8;
    t51a = ((t44 + t51) * 181 + 128) >> 8;
    t52 = ((t43a + t52a) * 181 + 128) >> 8;
    t53a = ((t42 + t53) * 181 + 128) >> 8;
    t54 = ((t41a + t54a) * 181 + 128) >> 8;
    t55a = ((t40 + t55) * 181 + 128) >> 8;

    const t0 = c[0 * stride];
    const t1 = c[2 * stride];
    const t2 = c[4 * stride];
    const t3 = c[6 * stride];
    const t4 = c[8 * stride];
    const t5 = c[10 * stride];
    const t6 = c[12 * stride];
    const t7 = c[14 * stride];
    const t8 = c[16 * stride];
    const t9 = c[18 * stride];
    const t10 = c[20 * stride];
    const t11 = c[22 * stride];
    const t12 = c[24 * stride];
    const t13 = c[26 * stride];
    const t14 = c[28 * stride];
    const t15 = c[30 * stride];
    const t16 = c[32 * stride];
    const t17 = c[34 * stride];
    const t18 = c[36 * stride];
    const t19 = c[38 * stride];
    const t20 = c[40 * stride];
    const t21 = c[42 * stride];
    const t22 = c[44 * stride];
    const t23 = c[46 * stride];
    const t24 = c[48 * stride];
    const t25 = c[50 * stride];
    const t26 = c[52 * stride];
    const t27 = c[54 * stride];
    const t28 = c[56 * stride];
    const t29 = c[58 * stride];
    const t30 = c[60 * stride];
    const t31 = c[62 * stride];

    c[0 * stride] = clip(t0 + t63a, min_v, max_v);
    c[1 * stride] = clip(t1 + t62, min_v, max_v);
    c[2 * stride] = clip(t2 + t61a, min_v, max_v);
    c[3 * stride] = clip(t3 + t60, min_v, max_v);
    c[4 * stride] = clip(t4 + t59a, min_v, max_v);
    c[5 * stride] = clip(t5 + t58, min_v, max_v);
    c[6 * stride] = clip(t6 + t57a, min_v, max_v);
    c[7 * stride] = clip(t7 + t56, min_v, max_v);
    c[8 * stride] = clip(t8 + t55a, min_v, max_v);
    c[9 * stride] = clip(t9 + t54, min_v, max_v);
    c[10 * stride] = clip(t10 + t53a, min_v, max_v);
    c[11 * stride] = clip(t11 + t52, min_v, max_v);
    c[12 * stride] = clip(t12 + t51a, min_v, max_v);
    c[13 * stride] = clip(t13 + t50, min_v, max_v);
    c[14 * stride] = clip(t14 + t49a, min_v, max_v);
    c[15 * stride] = clip(t15 + t48, min_v, max_v);
    c[16 * stride] = clip(t16 + t47, min_v, max_v);
    c[17 * stride] = clip(t17 + t46a, min_v, max_v);
    c[18 * stride] = clip(t18 + t45, min_v, max_v);
    c[19 * stride] = clip(t19 + t44a, min_v, max_v);
    c[20 * stride] = clip(t20 + t43, min_v, max_v);
    c[21 * stride] = clip(t21 + t42a, min_v, max_v);
    c[22 * stride] = clip(t22 + t41, min_v, max_v);
    c[23 * stride] = clip(t23 + t40a, min_v, max_v);
    c[24 * stride] = clip(t24 + t39, min_v, max_v);
    c[25 * stride] = clip(t25 + t38a, min_v, max_v);
    c[26 * stride] = clip(t26 + t37, min_v, max_v);
    c[27 * stride] = clip(t27 + t36a, min_v, max_v);
    c[28 * stride] = clip(t28 + t35, min_v, max_v);
    c[29 * stride] = clip(t29 + t34a, min_v, max_v);
    c[30 * stride] = clip(t30 + t33, min_v, max_v);
    c[31 * stride] = clip(t31 + t32a, min_v, max_v);
    c[32 * stride] = clip(t31 - t32a, min_v, max_v);
    c[33 * stride] = clip(t30 - t33, min_v, max_v);
    c[34 * stride] = clip(t29 - t34a, min_v, max_v);
    c[35 * stride] = clip(t28 - t35, min_v, max_v);
    c[36 * stride] = clip(t27 - t36a, min_v, max_v);
    c[37 * stride] = clip(t26 - t37, min_v, max_v);
    c[38 * stride] = clip(t25 - t38a, min_v, max_v);
    c[39 * stride] = clip(t24 - t39, min_v, max_v);
    c[40 * stride] = clip(t23 - t40a, min_v, max_v);
    c[41 * stride] = clip(t22 - t41, min_v, max_v);
    c[42 * stride] = clip(t21 - t42a, min_v, max_v);
    c[43 * stride] = clip(t20 - t43, min_v, max_v);
    c[44 * stride] = clip(t19 - t44a, min_v, max_v);
    c[45 * stride] = clip(t18 - t45, min_v, max_v);
    c[46 * stride] = clip(t17 - t46a, min_v, max_v);
    c[47 * stride] = clip(t16 - t47, min_v, max_v);
    c[48 * stride] = clip(t15 - t48, min_v, max_v);
    c[49 * stride] = clip(t14 - t49a, min_v, max_v);
    c[50 * stride] = clip(t13 - t50, min_v, max_v);
    c[51 * stride] = clip(t12 - t51a, min_v, max_v);
    c[52 * stride] = clip(t11 - t52, min_v, max_v);
    c[53 * stride] = clip(t10 - t53a, min_v, max_v);
    c[54 * stride] = clip(t9 - t54, min_v, max_v);
    c[55 * stride] = clip(t8 - t55a, min_v, max_v);
    c[56 * stride] = clip(t7 - t56, min_v, max_v);
    c[57 * stride] = clip(t6 - t57a, min_v, max_v);
    c[58 * stride] = clip(t5 - t58, min_v, max_v);
    c[59 * stride] = clip(t4 - t59a, min_v, max_v);
    c[60 * stride] = clip(t3 - t60, min_v, max_v);
    c[61 * stride] = clip(t2 - t61a, min_v, max_v);
    c[62 * stride] = clip(t1 - t62, min_v, max_v);
    c[63 * stride] = clip(t0 - t63a, min_v, max_v);
}

fn invAdst4(c: []i32, stride: usize, comptime flip: bool) void {
    const in0 = c[0 * stride];
    const in1 = c[1 * stride];
    const in2 = c[2 * stride];
    const in3 = c[3 * stride];
    const o0 = ((1321 * in0 + (3803 - 4096) * in2 + (2482 - 4096) * in3 + (3344 - 4096) * in1 + 2048) >> 12) + in2 + in3 + in1;
    const o1 = (((2482 - 4096) * in0 - 1321 * in2 - (3803 - 4096) * in3 + (3344 - 4096) * in1 + 2048) >> 12) + in0 - in3 + in1;
    const o2 = (209 * (in0 - in2 + in3) + 128) >> 8;
    const o3 = (((3803 - 4096) * in0 + (2482 - 4096) * in2 - 1321 * in3 - (3344 - 4096) * in1 + 2048) >> 12) + in0 + in2 - in1;
    if (flip) {
        c[3 * stride] = o0;
        c[2 * stride] = o1;
        c[1 * stride] = o2;
        c[0 * stride] = o3;
    } else {
        c[0 * stride] = o0;
        c[1 * stride] = o1;
        c[2 * stride] = o2;
        c[3 * stride] = o3;
    }
}

fn invAdst8(c: []i32, stride: usize, min_v: i32, max_v: i32, comptime flip: bool) void {
    const in0 = c[0 * stride];
    const in1 = c[1 * stride];
    const in2 = c[2 * stride];
    const in3 = c[3 * stride];
    const in4 = c[4 * stride];
    const in5 = c[5 * stride];
    const in6 = c[6 * stride];
    const in7 = c[7 * stride];

    const t0a = (((4076 - 4096) * in7 + 401 * in0 + 2048) >> 12) + in7;
    const t1a = ((401 * in7 - (4076 - 4096) * in0 + 2048) >> 12) - in0;
    const t2a = (((3612 - 4096) * in5 + 1931 * in2 + 2048) >> 12) + in5;
    const t3a = ((1931 * in5 - (3612 - 4096) * in2 + 2048) >> 12) - in2;
    var t4a = (1299 * in3 + 1583 * in4 + 1024) >> 11;
    var t5a = (1583 * in3 - 1299 * in4 + 1024) >> 11;
    var t6a = ((1189 * in1 + (3920 - 4096) * in6 + 2048) >> 12) + in6;
    var t7a = (((3920 - 4096) * in1 - 1189 * in6 + 2048) >> 12) + in1;

    const t0 = clip(t0a + t4a, min_v, max_v);
    const t1 = clip(t1a + t5a, min_v, max_v);
    var t2 = clip(t2a + t6a, min_v, max_v);
    var t3 = clip(t3a + t7a, min_v, max_v);
    const t4 = clip(t0a - t4a, min_v, max_v);
    const t5 = clip(t1a - t5a, min_v, max_v);
    var t6 = clip(t2a - t6a, min_v, max_v);
    var t7 = clip(t3a - t7a, min_v, max_v);

    t4a = (((3784 - 4096) * t4 + 1567 * t5 + 2048) >> 12) + t4;
    t5a = ((1567 * t4 - (3784 - 4096) * t5 + 2048) >> 12) - t5;
    t6a = (((3784 - 4096) * t7 - 1567 * t6 + 2048) >> 12) + t7;
    t7a = ((1567 * t7 + (3784 - 4096) * t6 + 2048) >> 12) + t6;

    var o: [8]i32 = undefined;
    o[0] = clip(t0 + t2, min_v, max_v);
    o[7] = -clip(t1 + t3, min_v, max_v);
    t2 = clip(t0 - t2, min_v, max_v);
    t3 = clip(t1 - t3, min_v, max_v);
    o[1] = -clip(t4a + t6a, min_v, max_v);
    o[6] = clip(t5a + t7a, min_v, max_v);
    t6 = clip(t4a - t6a, min_v, max_v);
    t7 = clip(t5a - t7a, min_v, max_v);
    o[3] = -(((t2 + t3) * 181 + 128) >> 8);
    o[4] = ((t2 - t3) * 181 + 128) >> 8;
    o[2] = ((t6 + t7) * 181 + 128) >> 8;
    o[5] = -(((t6 - t7) * 181 + 128) >> 8);

    for (0..8) |i| {
        c[(if (flip) 7 - i else i) * stride] = o[i];
    }
}

fn invAdst16(c: []i32, stride: usize, min_v: i32, max_v: i32, comptime flip: bool) void {
    const in0 = c[0 * stride];
    const in1 = c[1 * stride];
    const in2 = c[2 * stride];
    const in3 = c[3 * stride];
    const in4 = c[4 * stride];
    const in5 = c[5 * stride];
    const in6 = c[6 * stride];
    const in7 = c[7 * stride];
    const in8 = c[8 * stride];
    const in9 = c[9 * stride];
    const in10 = c[10 * stride];
    const in11 = c[11 * stride];
    const in12 = c[12 * stride];
    const in13 = c[13 * stride];
    const in14 = c[14 * stride];
    const in15 = c[15 * stride];

    var t0 = ((in15 * (4091 - 4096) + in0 * 201 + 2048) >> 12) + in15;
    var t1 = ((in15 * 201 - in0 * (4091 - 4096) + 2048) >> 12) - in0;
    var t2 = ((in13 * (3973 - 4096) + in2 * 995 + 2048) >> 12) + in13;
    var t3 = ((in13 * 995 - in2 * (3973 - 4096) + 2048) >> 12) - in2;
    var t4 = ((in11 * (3703 - 4096) + in4 * 1751 + 2048) >> 12) + in11;
    var t5 = ((in11 * 1751 - in4 * (3703 - 4096) + 2048) >> 12) - in4;
    var t6 = (in9 * 1645 + in6 * 1220 + 1024) >> 11;
    var t7 = (in9 * 1220 - in6 * 1645 + 1024) >> 11;
    var t8 = ((in7 * 2751 + in8 * (3035 - 4096) + 2048) >> 12) + in8;
    var t9 = ((in7 * (3035 - 4096) - in8 * 2751 + 2048) >> 12) + in7;
    var t10 = ((in5 * 2106 + in10 * (3513 - 4096) + 2048) >> 12) + in10;
    var t11 = ((in5 * (3513 - 4096) - in10 * 2106 + 2048) >> 12) + in5;
    var t12 = ((in3 * 1380 + in12 * (3857 - 4096) + 2048) >> 12) + in12;
    var t13 = ((in3 * (3857 - 4096) - in12 * 1380 + 2048) >> 12) + in3;
    var t14 = ((in1 * 601 + in14 * (4052 - 4096) + 2048) >> 12) + in14;
    var t15 = ((in1 * (4052 - 4096) - in14 * 601 + 2048) >> 12) + in1;

    const t0a = clip(t0 + t8, min_v, max_v);
    const t1a = clip(t1 + t9, min_v, max_v);
    var t2a = clip(t2 + t10, min_v, max_v);
    var t3a = clip(t3 + t11, min_v, max_v);
    var t4a = clip(t4 + t12, min_v, max_v);
    var t5a = clip(t5 + t13, min_v, max_v);
    var t6a = clip(t6 + t14, min_v, max_v);
    var t7a = clip(t7 + t15, min_v, max_v);
    var t8a = clip(t0 - t8, min_v, max_v);
    var t9a = clip(t1 - t9, min_v, max_v);
    var t10a = clip(t2 - t10, min_v, max_v);
    var t11a = clip(t3 - t11, min_v, max_v);
    var t12a = clip(t4 - t12, min_v, max_v);
    var t13a = clip(t5 - t13, min_v, max_v);
    var t14a = clip(t6 - t14, min_v, max_v);
    var t15a = clip(t7 - t15, min_v, max_v);

    t8 = ((t8a * (4017 - 4096) + t9a * 799 + 2048) >> 12) + t8a;
    t9 = ((t8a * 799 - t9a * (4017 - 4096) + 2048) >> 12) - t9a;
    t10 = ((t10a * 2276 + t11a * (3406 - 4096) + 2048) >> 12) + t11a;
    t11 = ((t10a * (3406 - 4096) - t11a * 2276 + 2048) >> 12) + t10a;
    t12 = ((t13a * (4017 - 4096) - t12a * 799 + 2048) >> 12) + t13a;
    t13 = ((t13a * 799 + t12a * (4017 - 4096) + 2048) >> 12) + t12a;
    t14 = ((t15a * 2276 - t14a * (3406 - 4096) + 2048) >> 12) - t14a;
    t15 = ((t15a * (3406 - 4096) + t14a * 2276 + 2048) >> 12) + t15a;

    t0 = clip(t0a + t4a, min_v, max_v);
    t1 = clip(t1a + t5a, min_v, max_v);
    t2 = clip(t2a + t6a, min_v, max_v);
    t3 = clip(t3a + t7a, min_v, max_v);
    t4 = clip(t0a - t4a, min_v, max_v);
    t5 = clip(t1a - t5a, min_v, max_v);
    t6 = clip(t2a - t6a, min_v, max_v);
    t7 = clip(t3a - t7a, min_v, max_v);
    t8a = clip(t8 + t12, min_v, max_v);
    t9a = clip(t9 + t13, min_v, max_v);
    t10a = clip(t10 + t14, min_v, max_v);
    t11a = clip(t11 + t15, min_v, max_v);
    t12a = clip(t8 - t12, min_v, max_v);
    t13a = clip(t9 - t13, min_v, max_v);
    t14a = clip(t10 - t14, min_v, max_v);
    t15a = clip(t11 - t15, min_v, max_v);

    t4a = ((t4 * (3784 - 4096) + t5 * 1567 + 2048) >> 12) + t4;
    t5a = ((t4 * 1567 - t5 * (3784 - 4096) + 2048) >> 12) - t5;
    t6a = ((t7 * (3784 - 4096) - t6 * 1567 + 2048) >> 12) + t7;
    t7a = ((t7 * 1567 + t6 * (3784 - 4096) + 2048) >> 12) + t6;
    t12 = ((t12a * (3784 - 4096) + t13a * 1567 + 2048) >> 12) + t12a;
    t13 = ((t12a * 1567 - t13a * (3784 - 4096) + 2048) >> 12) - t13a;
    t14 = ((t15a * (3784 - 4096) - t14a * 1567 + 2048) >> 12) + t15a;
    t15 = ((t15a * 1567 + t14a * (3784 - 4096) + 2048) >> 12) + t14a;

    var o: [16]i32 = undefined;
    o[0] = clip(t0 + t2, min_v, max_v);
    o[15] = -clip(t1 + t3, min_v, max_v);
    t2a = clip(t0 - t2, min_v, max_v);
    t3a = clip(t1 - t3, min_v, max_v);
    o[3] = -clip(t4a + t6a, min_v, max_v);
    o[12] = clip(t5a + t7a, min_v, max_v);
    t6 = clip(t4a - t6a, min_v, max_v);
    t7 = clip(t5a - t7a, min_v, max_v);
    o[1] = -clip(t8a + t10a, min_v, max_v);
    o[14] = clip(t9a + t11a, min_v, max_v);
    t10 = clip(t8a - t10a, min_v, max_v);
    t11 = clip(t9a - t11a, min_v, max_v);
    o[2] = clip(t12 + t14, min_v, max_v);
    o[13] = -clip(t13 + t15, min_v, max_v);
    t14a = clip(t12 - t14, min_v, max_v);
    t15a = clip(t13 - t15, min_v, max_v);

    o[7] = -(((t2a + t3a) * 181 + 128) >> 8);
    o[8] = ((t2a - t3a) * 181 + 128) >> 8;
    o[4] = ((t6 + t7) * 181 + 128) >> 8;
    o[11] = -(((t6 - t7) * 181 + 128) >> 8);
    o[6] = ((t10 + t11) * 181 + 128) >> 8;
    o[9] = -(((t10 - t11) * 181 + 128) >> 8);
    o[5] = -(((t14a + t15a) * 181 + 128) >> 8);
    o[10] = ((t14a - t15a) * 181 + 128) >> 8;

    for (0..16) |i| {
        c[(if (flip) 15 - i else i) * stride] = o[i];
    }
}

fn invIdentity(c: []i32, stride: usize, len: usize) void {
    switch (len) {
        4 => for (0..4) |i| {
            const v = c[i * stride];
            c[i * stride] = v + ((v * 1697 + 2048) >> 12);
        },
        8 => for (0..8) |i| {
            c[i * stride] *= 2;
        },
        16 => for (0..16) |i| {
            const v = c[i * stride];
            c[i * stride] = 2 * v + ((v * 1697 + 1024) >> 11);
        },
        32 => for (0..32) |i| {
            c[i * stride] *= 4;
        },
        else => {},
    }
}

fn invWht4(c: []i32, stride: usize) void {
    const in0 = c[0 * stride];
    const in1 = c[1 * stride];
    const in2 = c[2 * stride];
    const in3 = c[3 * stride];
    const t0 = in0 + in1;
    const t2 = in2 - in3;
    const t4 = (t0 - t2) >> 1;
    const t3 = t4 - in3;
    const t1 = t4 - in1;
    c[0 * stride] = t0 - t3;
    c[1 * stride] = t3;
    c[2 * stride] = t1;
    c[3 * stride] = t2 + t1;
}

const Tx1dType = enum(u2) { dct, adst, flipadst, idtx };

const TX1D_TYPES = [16][2]Tx1dType{
    .{ .dct, .dct },           // DCT_DCT
    .{ .adst, .dct },          // ADST_DCT (v, h)
    .{ .dct, .adst },          // DCT_ADST
    .{ .adst, .adst },         // ADST_ADST
    .{ .flipadst, .dct },      // FLIPADST_DCT
    .{ .dct, .flipadst },      // DCT_FLIPADST
    .{ .flipadst, .flipadst }, // FLIPADST_FLIPADST
    .{ .adst, .flipadst },     // ADST_FLIPADST
    .{ .flipadst, .adst },     // FLIPADST_ADST
    .{ .idtx, .idtx },         // IDTX
    .{ .dct, .idtx },          // V_DCT
    .{ .idtx, .dct },          // H_DCT
    .{ .adst, .idtx },         // V_ADST
    .{ .idtx, .adst },         // H_ADST
    .{ .flipadst, .idtx },     // V_FLIPADST
    .{ .idtx, .flipadst },     // H_FLIPADST
};

fn run1d(kind: Tx1dType, len: usize, data: []i32, stride: usize, min_v: i32, max_v: i32) void {
    switch (kind) {
        .dct => switch (len) {
            4 => invDct4(data, stride, min_v, max_v, false),
            8 => invDct8(data, stride, min_v, max_v, false),
            16 => invDct16(data, stride, min_v, max_v, false),
            32 => invDct32(data, stride, min_v, max_v, false),
            64 => invDct64(data, stride, min_v, max_v),
            else => {},
        },
        .adst => switch (len) {
            4 => invAdst4(data, stride, false),
            8 => invAdst8(data, stride, min_v, max_v, false),
            16 => invAdst16(data, stride, min_v, max_v, false),
            else => {},
        },
        .flipadst => switch (len) {
            4 => invAdst4(data, stride, true),
            8 => invAdst8(data, stride, min_v, max_v, true),
            16 => invAdst16(data, stride, min_v, max_v, true),
            else => {},
        },
        .idtx => invIdentity(data, stride, len),
    }
}

/// Dequantizes & inverse-transforms an AV1 transform block (all 19 sizes × 16 types + WHT_WHT)
/// and adds the residual directly into `plane` at `(x0, y0)`.
/// `coeffs` is stored in raster order of size `(tx_w * tx_h)` where `tx_w = min(w, 32)` and `tx_h = min(h, 32)`
/// (high frequencies beyond 32 are implicitly 0 in AV1).
pub fn dequantAndInvTransformAdd(
    coeffs: []const i32, // dequantized? NO — raw integer levels, we dequantize here!
    tx_size: u5,
    tx_type: u8,
    eob: usize,
    qidx: u8,
    is_dc_delta: i32,
    is_ac_delta: i32,
    bit_depth: u8,
    plane: []u16,
    stride: usize,
    x0: usize,
    y0: usize,
) void {
    if (eob == 0) return;
    switch (bit_depth) {
        8 => dequantAndInvTransformAddImpl(8, coeffs, tx_size, tx_type, qidx, is_dc_delta, is_ac_delta, plane, stride, x0, y0),
        10 => dequantAndInvTransformAddImpl(10, coeffs, tx_size, tx_type, qidx, is_dc_delta, is_ac_delta, plane, stride, x0, y0),
        else => dequantAndInvTransformAddImpl(8, coeffs, tx_size, tx_type, qidx, is_dc_delta, is_ac_delta, plane, stride, x0, y0),
    }
}

fn dequantAndInvTransformAddImpl(
    comptime bit_depth: u8,
    coeffs: []const i32,
    tx_size: u5,
    tx_type: u8,
    qidx: u8,
    is_dc_delta: i32,
    is_ac_delta: i32,
    plane: []u16,
    stride: usize,
    x0: usize,
    y0: usize,
) void {
    const info = tables.TXFM_INFO[tx_size];
    const w: usize = @as(usize, info.w4) * 4;
    const h: usize = @as(usize, info.h4) * 4;
    const cw: usize = @min(w, 32);
    const ch: usize = @min(h, 32);

    const bd_idx: usize = comptime if (bit_depth == 10) 1 else 0;
    const dc_q_idx: usize = @intCast(std.math.clamp(@as(i32, qidx) + is_dc_delta, 0, 255));
    const ac_q_idx: usize = @intCast(std.math.clamp(@as(i32, qidx) + is_ac_delta, 0, 255));
    const dq_dc: i64 = tables.DQ_TBL[bd_idx][dc_q_idx][0];
    const dq_ac: i64 = tables.DQ_TBL[bd_idx][ac_q_idx][1];

    // Exact AV1 row_shift table indexed by TxSize (0..18), matching dav1d itx_tmpl.c
    const ROW_SHIFT = [19]u5{
        0, 1, 2, 2, 2, // 4x4, 8x8, 16x16, 32x32, 64x64
        0, 0, 1, 1, 1, 1, 1, 1, // 4x8, 8x4, 8x16, 16x8, 16x32, 32x16, 32x64, 64x32
        1, 1, 2, 2, 2, 2, // 4x16, 16x4, 8x32, 32x8, 16x64, 64x16
    };
    const is_rect2: bool = (w * 2 == h or h * 2 == w);
    const dq_shift: u6 = @intCast(@max(0, @as(i32, info.ctx) - 2));

    // 2D working buffer (max 64x64 = 4096) in row-major [y * w + x]
    var buf: [4096]i32 = undefined;
    @memset(buf[0 .. w * h], 0);
    const coeff_max: i64 = comptime (@as(i64, 1) << (bit_depth + 7)) - 1;
    const coeff_min: i64 = comptime -coeff_max - 1;

    // Fill & dequantize into buf[0..h][0..w]
    for (0..ch) |y| {
        for (0..cw) |x| {
            const level = coeffs[y * cw + x];
            if (level == 0) continue;
            const dq: i64 = if (x == 0 and y == 0) dq_dc else dq_ac;
            var val: i64 = (@as(i64, @abs(level)) * dq) & 0xffffff;
            if (dq_shift > 0) {
                val >>= dq_shift;
            }
            if (level < 0) val = -val;
            var qv: i32 = @intCast(std.math.clamp(val, coeff_min, coeff_max));
            if (is_rect2) {
                qv = @intCast((@as(i64, qv) * 181 + 128) >> 8);
            }
            buf[y * w + x] = qv;
        }
    }

    // Special lossless WHT 4x4
    if (tx_type == tables.WHT_WHT) {
        for (0..4) |y| {
            for (0..4) |x| {
                buf[y * 4 + x] >>= 2;
            }
        }
        for (0..4) |x| invWht4(buf[x..], 4);
        for (0..4) |y| invWht4(buf[y * 4 ..], 1);
        for (0..4) |y| {
            for (0..4) |x| {
                const p_idx = (y0 + y) * stride + (x0 + x);
                plane[p_idx] = clipSample(@as(i32, plane[p_idx]) + buf[y * 4 + x], bit_depth);
            }
        }
        return;
    }

    const row_shift: u5 = ROW_SHIFT[tx_size];
    const row_min: i32 = comptime -(@as(i32, 1) << (bit_depth + 7));
    const row_max: i32 = comptime ~row_min;
    const col_min: i32 = comptime if (bit_depth == 8) -32768 else -(@as(i32, 1) << (bit_depth + 5));
    const col_max: i32 = comptime ~col_min;

    const kinds = TX1D_TYPES[@min(tx_type, 15)];
    const h_kind = kinds[1];
    const v_kind = kinds[0];

    // Pass 1: Horizontal (rows 0..ch) with vectorized shift+clip
    const r_rnd: i32 = if (row_shift > 0) @as(i32, 1) << (row_shift - 1) else 0;
    const V4 = @Vector(4, i32);
    const v_rnd: V4 = @splat(r_rnd);
    const v_rsh: @Vector(4, u5) = @splat(row_shift);
    const v_cmin: V4 = @splat(col_min);
    const v_cmax: V4 = @splat(col_max);
    for (0..ch) |y| {
        const row = buf[y * w ..];
        run1d(h_kind, w, row, 1, row_min, row_max);
        var x: usize = 0;
        while (x + 4 <= w) : (x += 4) {
            const v: V4 = row[x..][0..4].*;
            row[x..][0..4].* = std.math.clamp((v + v_rnd) >> v_rsh, v_cmin, v_cmax);
        }
    }

    // Pass 2: Vertical (cols 0..w)
    for (0..w) |x| {
        const col = buf[x..];
        run1d(v_kind, h, col, w, col_min, col_max);
        for (0..h) |y| {
            const res = (col[y * w] + 8) >> 4;
            const p_idx = (y0 + y) * stride + (x0 + x);
            plane[p_idx] = clipSample(@as(i32, plane[p_idx]) + res, bit_depth);
        }
    }
}
