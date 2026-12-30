const std = @import("std");

pub const SAMPLE_RATES: [3]u32 = .{ 48000, 44100, 32000 };

pub const FRAME_SIZE_TABLE: [38][3]u16 = .{
    .{ 64, 69, 96 },       .{ 64, 70, 96 },       .{ 80, 87, 120 },      .{ 80, 88, 120 },
    .{ 96, 104, 144 },     .{ 96, 105, 144 },     .{ 112, 121, 168 },    .{ 112, 122, 168 },
    .{ 128, 139, 192 },    .{ 128, 140, 192 },    .{ 160, 174, 240 },    .{ 160, 175, 240 },
    .{ 192, 208, 288 },    .{ 192, 209, 288 },    .{ 224, 243, 336 },    .{ 224, 244, 336 },
    .{ 256, 278, 384 },    .{ 256, 279, 384 },    .{ 320, 348, 480 },    .{ 320, 349, 480 },
    .{ 384, 417, 576 },    .{ 384, 418, 576 },    .{ 448, 487, 672 },    .{ 448, 488, 672 },
    .{ 512, 557, 768 },    .{ 512, 558, 768 },    .{ 640, 696, 960 },    .{ 640, 697, 960 },
    .{ 768, 835, 1152 },   .{ 768, 836, 1152 },   .{ 896, 975, 1344 },   .{ 896, 976, 1344 },
    .{ 1024, 1114, 1536 }, .{ 1024, 1115, 1536 }, .{ 1152, 1253, 1728 }, .{ 1152, 1254, 1728 },
    .{ 1280, 1393, 1920 }, .{ 1280, 1394, 1920 },
};

pub const NFCHANS_TBL: [8]usize = .{ 2, 1, 2, 3, 3, 4, 4, 5 };

pub const EXP_REUSE = 0;
pub const EXP_D15 = 1;
pub const EXP_D25 = 2;
pub const EXP_D45 = 3;

pub const DELTA_BIT_REUSE = 0;
pub const DELTA_BIT_NEW = 1;
pub const DELTA_BIT_NONE = 2;
pub const DELTA_BIT_RESERVED = 3;

pub const EXP_1: [128]i8 = initExpTable(0);
pub const EXP_2: [128]i8 = initExpTable(1);
pub const EXP_3: [128]i8 = initExpTable(2);
pub const EXP_UNPACK: [128][3]i8 = initExpUnpackTable();

fn initExpTable(comptime comp: usize) [128]i8 {
    var tab: [128]i8 = @splat(25);
    for (0..125) |i| {
        const v: usize = switch (comp) {
            0 => i / 25,
            1 => (i / 5) % 5,
            2 => i % 5,
            else => unreachable,
        };
        tab[i] = @as(i8, @intCast(v)) - 2;
    }
    return tab;
}

fn initExpUnpackTable() [128][3]i8 {
    var tab: [128][3]i8 = @splat(.{ 25, 25, 25 });
    for (0..125) |i| {
        const idx: usize = i;
        tab[i] = .{
            @as(i8, @intCast(idx / 25)) - 2,
            @as(i8, @intCast((idx / 5) % 5)) - 2,
            @as(i8, @intCast(idx % 5)) - 2,
        };
    }
    return tab;
}

pub const DITHER_LUT: [256]u16 = .{
    0x0000, 0xa011, 0xe033, 0x4022, 0x6077, 0xc066, 0x8044, 0x2055,
    0xc0ee, 0x60ff, 0x20dd, 0x80cc, 0xa099, 0x0088, 0x40aa, 0xe0bb,
    0x21cd, 0x81dc, 0xc1fe, 0x61ef, 0x41ba, 0xe1ab, 0xa189, 0x0198,
    0xe123, 0x4132, 0x0110, 0xa101, 0x8154, 0x2145, 0x6167, 0xc176,
    0x439a, 0xe38b, 0xa3a9, 0x03b8, 0x23ed, 0x83fc, 0xc3de, 0x63cf,
    0x8374, 0x2365, 0x6347, 0xc356, 0xe303, 0x4312, 0x0330, 0xa321,
    0x6257, 0xc246, 0x8264, 0x2275, 0x0220, 0xa231, 0xe213, 0x4202,
    0xa2b9, 0x02a8, 0x428a, 0xe29b, 0xc2ce, 0x62df, 0x22fd, 0x82ec,
    0x8734, 0x2725, 0x6707, 0xc716, 0xe743, 0x4752, 0x0770, 0xa761,
    0x47da, 0xe7cb, 0xa7e9, 0x07f8, 0x27ad, 0x87bc, 0xc79e, 0x678f,
    0xa6f9, 0x06e8, 0x46ca, 0xe6db, 0xc68e, 0x669f, 0x26bd, 0x86ac,
    0x6617, 0xc606, 0x8624, 0x2635, 0x0660, 0xa671, 0xe653, 0x4642,
    0xc4ae, 0x64bf, 0x249d, 0x848c, 0xa4d9, 0x04c8, 0x44ea, 0xe4fb,
    0x0440, 0xa451, 0xe473, 0x4462, 0x6437, 0xc426, 0x8404, 0x2415,
    0xe563, 0x4572, 0x0550, 0xa541, 0x8514, 0x2505, 0x6527, 0xc536,
    0x258d, 0x859c, 0xc5be, 0x65af, 0x45fa, 0xe5eb, 0xa5c9, 0x05d8,
    0xae79, 0x0e68, 0x4e4a, 0xee5b, 0xce0e, 0x6e1f, 0x2e3d, 0x8e2c,
    0x6e97, 0xce86, 0x8ea4, 0x2eb5, 0x0ee0, 0xaef1, 0xeed3, 0x4ec2,
    0x8fb4, 0x2fa5, 0x6f87, 0xcf96, 0xefc3, 0x4fd2, 0x0ff0, 0xafe1,
    0x4f5a, 0xef4b, 0xaf69, 0x0f78, 0x2f2d, 0x8f3c, 0xcf1e, 0x6f0f,
    0xede3, 0x4df2, 0x0dd0, 0xadc1, 0x8d94, 0x2d85, 0x6da7, 0xcdb6,
    0x2d0d, 0x8d1c, 0xcd3e, 0x6d2f, 0x4d7a, 0xed6b, 0xad49, 0x0d58,
    0xcc2e, 0x6c3f, 0x2c1d, 0x8c0c, 0xac59, 0x0c48, 0x4c6a, 0xec7b,
    0x0cc0, 0xacd1, 0xecf3, 0x4ce2, 0x6cb7, 0xcca6, 0x8c84, 0x2c95,
    0x294d, 0x895c, 0xc97e, 0x696f, 0x493a, 0xe92b, 0xa909, 0x0918,
    0xe9a3, 0x49b2, 0x0990, 0xa981, 0x89d4, 0x29c5, 0x69e7, 0xc9f6,
    0x0880, 0xa891, 0xe8b3, 0x48a2, 0x68f7, 0xc8e6, 0x88c4, 0x28d5,
    0xc86e, 0x687f, 0x285d, 0x884c, 0xa819, 0x0808, 0x482a, 0xe83b,
    0x6ad7, 0xcac6, 0x8ae4, 0x2af5, 0x0aa0, 0xaab1, 0xea93, 0x4a82,
    0xaa39, 0x0a28, 0x4a0a, 0xea1b, 0xca4e, 0x6a5f, 0x2a7d, 0x8a6c,
    0x4b1a, 0xeb0b, 0xab29, 0x0b38, 0x2b6d, 0x8b7c, 0xcb5e, 0x6b4f,
    0x8bf4, 0x2be5, 0x6bc7, 0xcbd6, 0xeb83, 0x4b92, 0x0bb0, 0xaba1,
};

pub const HTH_TAB: [3][50]i32 = .{
    .{ 0x730, 0x730, 0x7c0, 0x800, 0x820, 0x840, 0x850, 0x850, 0x860, 0x860, 0x860, 0x860, 0x860, 0x870, 0x870, 0x870, 0x880, 0x880, 0x890, 0x890, 0x8a0, 0x8a0, 0x8b0, 0x8b0, 0x8c0, 0x8c0, 0x8d0, 0x8e0, 0x8f0, 0x900, 0x910, 0x910, 0x910, 0x910, 0x900, 0x8f0, 0x8c0, 0x870, 0x820, 0x7e0, 0x7a0, 0x770, 0x760, 0x7a0, 0x7c0, 0x7c0, 0x6e0, 0x400, 0x3c0, 0x3c0 },
    .{ 0x710, 0x710, 0x7a0, 0x7f0, 0x820, 0x830, 0x840, 0x850, 0x850, 0x860, 0x860, 0x860, 0x860, 0x860, 0x870, 0x870, 0x870, 0x880, 0x880, 0x880, 0x890, 0x890, 0x8a0, 0x8a0, 0x8b0, 0x8b0, 0x8c0, 0x8c0, 0x8e0, 0x8f0, 0x900, 0x910, 0x910, 0x910, 0x910, 0x900, 0x8e0, 0x8b0, 0x870, 0x820, 0x7e0, 0x7b0, 0x760, 0x770, 0x7a0, 0x7c0, 0x780, 0x5d0, 0x3c0, 0x3c0 },
    .{ 0x680, 0x680, 0x750, 0x7b0, 0x7e0, 0x810, 0x820, 0x830, 0x840, 0x850, 0x850, 0x850, 0x860, 0x860, 0x860, 0x860, 0x860, 0x860, 0x860, 0x860, 0x870, 0x870, 0x870, 0x870, 0x880, 0x880, 0x880, 0x890, 0x8a0, 0x8b0, 0x8c0, 0x8d0, 0x8e0, 0x8f0, 0x900, 0x910, 0x910, 0x910, 0x900, 0x8f0, 0x8d0, 0x8b0, 0x840, 0x7f0, 0x790, 0x760, 0x7a0, 0x7c0, 0x7b0, 0x720 },
};

pub const BND_TAB: [30]usize = .{ 21, 22, 23, 24, 25, 26, 27, 28, 31, 34, 37, 40, 43, 46, 49, 55, 61, 67, 73, 79, 85, 97, 109, 121, 133, 157, 181, 205, 229, 253 };

pub const CPL_BND_TAB: [16]usize = .{ 31, 35, 37, 39, 41, 42, 43, 44, 45, 45, 46, 46, 47, 47, 48, 48 };

pub const LA_TAB: [256]i8 = .{ -64, -63, -62, -61, -60, -59, -58, -57, -56, -55, -54, -53, -52, -52, -51, -50, -49, -48, -47, -47, -46, -45, -44, -44, -43, -42, -41, -41, -40, -39, -38, -38, -37, -36, -36, -35, -35, -34, -33, -33, -32, -32, -31, -30, -30, -29, -29, -28, -28, -27, -27, -26, -26, -25, -25, -24, -24, -23, -23, -22, -22, -21, -21, -21, -20, -20, -19, -19, -19, -18, -18, -18, -17, -17, -17, -16, -16, -16, -15, -15, -15, -14, -14, -14, -13, -13, -13, -13, -12, -12, -12, -12, -11, -11, -11, -11, -10, -10, -10, -10, -10, -9, -9, -9, -9, -9, -8, -8, -8, -8, -8, -8, -7, -7, -7, -7, -7, -7, -6, -6, -6, -6, -6, -6, -6, -6, -5, -5, -5, -5, -5, -5, -5, -5, -4, -4, -4, -4, -4, -4, -4, -4, -4, -4, -4, -3, -3, -3, -3, -3, -3, -3, -3, -3, -3, -3, -3, -3, -3, -2, -2, -2, -2, -2, -2, -2, -2, -2, -2, -2, -2, -2, -2, -2, -2, -2, -2, -2, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };

pub const BAP_TAB: [305]i8 = initBapTab();

fn initBapTab() [305]i8 {
    var tab: [305]i8 = undefined;
    for (0..93) |i| tab[i] = 16;
    const middle: [64]i8 = .{
        16, 16, 16, 16, 16, 16, 16, 16, 16, 14, 14, 14, 14, 14, 14, 14,
        14, 12, 12, 12, 12, 11, 11, 11, 11, 10, 10, 10, 10, 9,  9,  9,
        9,  8,  8,  8,  8,  7,  7,  7,  7,  6,  6,  6,  6,  5,  5,  5,
        5,  4,  4,  -3, -3, 3,  3,  3,  -2, -2, -1, -1, -1, -1, -1, 0,
    };
    for (middle, 0..) |v, i| tab[93 + i] = v;
    for (0..148) |i| tab[157 + i] = 0;
    return tab;
}

pub const SCALE_FACTOR: [25]f32 = initScaleFactor();
fn initScaleFactor() [25]f32 {
    var sf: [25]f32 = undefined;
    var v: f64 = 1.0 / 32768.0;
    for (0..25) |i| {
        sf[i] = @floatCast(v);
        v *= 0.5;
    }
    return sf;
}

pub const LEVEL_3DB: f32 = 0.7071067811865475;

/// ATSC A/52 Table 5.9 Center Mix Level (cmixlev): -3.0 dB, -4.5 dB, -6.0 dB, reserved (-4.5 dB)
pub const CMIXLEV_TAB: [4]f32 = .{ 0.70710678, 0.59460356, 0.50000000, 0.59460356 };

/// ATSC A/52 Table 5.10 Surround Mix Level (surmixlev): -3.0 dB, -6.0 dB, -inf dB, reserved (-6.0 dB)
pub const SURMIXLEV_TAB: [4]f32 = .{ 0.70710678, 0.50000000, 0.00000000, 0.50000000 };

pub const AHT_SCALE_FACTOR: [25]f32 = initAhtScaleFactor();
fn initAhtScaleFactor() [25]f32 {
    var sf: [25]f32 = undefined;
    var v: f64 = 1.0 / (32768.0 * 256.0);
    for (0..25) |i| {
        sf[i] = @floatCast(v);
        v *= 0.5;
    }
    return sf;
}

pub const DITHER_SCALE_FACTOR: [25]f32 = initDitherScaleFactor();
fn initDitherScaleFactor() [25]f32 {
    var sf: [25]f32 = undefined;
    var v: f64 = 0.7071067811865475 / 32768.0;
    for (0..25) |i| {
        sf[i] = @floatCast(v);
        v *= 0.5;
    }
    return sf;
}

pub const Q_1_0 = makeQ1(0);
pub const Q_1_1 = makeQ1(1);
pub const Q_1_2 = makeQ1(2);

fn makeQ1(comptime comp: usize) [32]f32 {
    var tbl: [32]f32 = @splat(0.0);
    for (0..27) |code| {
        const idx0 = code / 9;
        const idx1 = (code / 3) % 3;
        const idx2 = code % 3;
        const idx = switch (comp) {
            0 => idx0,
            1 => idx1,
            2 => idx2,
            else => unreachable,
        };
        const level: f32 = switch (idx) {
            0 => -2.0 / 3.0,
            1 => 0.0,
            2 => 2.0 / 3.0,
            else => unreachable,
        };
        tbl[code] = level * 32768.0;
    }
    return tbl;
}

pub const Q_2_0 = makeQ2(0);
pub const Q_2_1 = makeQ2(1);
pub const Q_2_2 = makeQ2(2);

fn makeQ2(comptime comp: usize) [128]f32 {
    var tbl: [128]f32 = @splat(0.0);
    for (0..125) |code| {
        const idx0 = code / 25;
        const idx1 = (code / 5) % 5;
        const idx2 = code % 5;
        const idx = switch (comp) {
            0 => idx0,
            1 => idx1,
            2 => idx2,
            else => unreachable,
        };
        const level: f32 = switch (idx) {
            0 => -4.0 / 5.0,
            1 => -2.0 / 5.0,
            2 => 0.0,
            3 => 2.0 / 5.0,
            4 => 4.0 / 5.0,
            else => unreachable,
        };
        tbl[code] = level * 32768.0;
    }
    return tbl;
}

pub const Q_3: [8]f32 = .{
    (-6.0 / 7.0) * 32768.0, (-4.0 / 7.0) * 32768.0, (-2.0 / 7.0) * 32768.0, 0.0,
    (2.0 / 7.0) * 32768.0,  (4.0 / 7.0) * 32768.0,  (6.0 / 7.0) * 32768.0,  0.0,
};

pub const Q_4_0 = makeQ4(0);
pub const Q_4_1 = makeQ4(1);

fn makeQ4(comptime comp: usize) [128]f32 {
    var tbl: [128]f32 = @splat(0.0);
    for (0..121) |code| {
        const idx0 = code / 11;
        const idx1 = code % 11;
        const idx = if (comp == 0) idx0 else idx1;
        const level: f32 = (-10.0 + 2.0 * @as(f32, @floatFromInt(idx))) / 11.0;
        tbl[code] = level * 32768.0;
    }
    return tbl;
}

pub const Q_5: [16]f32 = .{
    (-14.0 / 15.0) * 32768.0, (-12.0 / 15.0) * 32768.0, (-10.0 / 15.0) * 32768.0,
    (-8.0 / 15.0) * 32768.0,  (-6.0 / 15.0) * 32768.0,  (-4.0 / 15.0) * 32768.0,
    (-2.0 / 15.0) * 32768.0,  0.0,                      (2.0 / 15.0) * 32768.0,
    (4.0 / 15.0) * 32768.0,   (6.0 / 15.0) * 32768.0,   (8.0 / 15.0) * 32768.0,
    (10.0 / 15.0) * 32768.0,  (12.0 / 15.0) * 32768.0,  (14.0 / 15.0) * 32768.0,
    0.0,
};

pub const SLOW_GAIN: [4]i32 = .{ 0x540, 0x4d8, 0x478, 0x410 };
pub const DBPB_TAB: [4]i32 = .{ 0xc00, 0x500, 0x300, 0x100 };
pub const FLOOR_TAB: [8]i32 = .{ 0x910, 0x950, 0x990, 0x9d0, 0xa10, 0xa90, 0xb10, 0x1400 };

pub const ZERO_DELTBA: [50]i8 = @splat(0);
