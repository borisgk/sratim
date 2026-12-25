// Portions derived from VideoLAN dav1d (src/scan.c, comptime-generated AV1 §7.12.2 scan order matching dav1d layout).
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

// Comptime-generated AV1 2D coefficient scan orders (AV1 §7.12.2 / dav1d src/scan.c).
// Each entry is column-major packed `col * ch + row` where `cw = min(w, 32)`, `ch = min(h, 32)`.

fn genScan2d(comptime cw: usize, comptime ch: usize) [cw * ch]u16 {
    @setEvalBranchQuota(100000);
    var out: [cw * ch]u16 = undefined;
    var idx: usize = 0;
    const is_square = (cw == ch);
    const max_diag = cw + ch - 1;
    var d: usize = 0;
    while (d < max_diag) : (d += 1) {
        const col_lo: usize = if (d >= ch) d - (ch - 1) else 0;
        const col_hi: usize = @min(d, cw - 1);
        const col_desc = if (is_square) ((d & 1) == 1) else (cw < ch);
        if (col_desc) {
            var col: usize = col_hi;
            while (true) {
                const row = d - col;
                out[idx] = @intCast(col * ch + row);
                idx += 1;
                if (col == col_lo) break;
                col -= 1;
            }
        } else {
            var col: usize = col_lo;
            while (col <= col_hi) : (col += 1) {
                const row = d - col;
                out[idx] = @intCast(col * ch + row);
                idx += 1;
            }
        }
    }
    return out;
}

pub const scan_4x4 = genScan2d(4, 4);
pub const scan_4x8 = genScan2d(4, 8);
pub const scan_4x16 = genScan2d(4, 16);
pub const scan_8x4 = genScan2d(8, 4);
pub const scan_8x8 = genScan2d(8, 8);
pub const scan_8x16 = genScan2d(8, 16);
pub const scan_8x32 = genScan2d(8, 32);
pub const scan_16x4 = genScan2d(16, 4);
pub const scan_16x8 = genScan2d(16, 8);
pub const scan_16x16 = genScan2d(16, 16);
pub const scan_16x32 = genScan2d(16, 32);
pub const scan_32x8 = genScan2d(32, 8);
pub const scan_32x16 = genScan2d(32, 16);
pub const scan_32x32 = genScan2d(32, 32);

/// Indexed by AV1 TxSize (0..18). Each entry gives the column-major packed 2D scan order.
pub const SCANS_2D = [19][]const u16{
    &scan_4x4,   // 0: 4x4
    &scan_8x8,   // 1: 8x8
    &scan_16x16, // 2: 16x16
    &scan_32x32, // 3: 32x32
    &scan_32x32, // 4: 64x64
    &scan_4x8,   // 5: 4x8
    &scan_8x4,   // 6: 8x4
    &scan_8x16,  // 7: 8x16
    &scan_16x8,  // 8: 16x8
    &scan_16x32, // 9: 16x32
    &scan_32x16, // 10: 32x16
    &scan_32x32, // 11: 32x64
    &scan_32x32, // 12: 64x32
    &scan_4x16,  // 13: 4x16
    &scan_16x4,  // 14: 16x4
    &scan_8x32,  // 15: 8x32
    &scan_32x8,  // 16: 32x8
    &scan_16x32, // 17: 16x64
    &scan_32x16, // 18: 64x16
};

test "comptime AV1 scan tables match spec values" {
    const std = @import("std");
    try std.testing.expectEqualSlices(u16, &[_]u16{
        0, 4, 1, 2, 5, 8, 12, 9, 6, 3, 7, 10, 13, 14, 11, 15,
    }, &scan_4x4);
    try std.testing.expectEqualSlices(u16, &[_]u16{
        0, 8, 1, 16, 9, 2, 24, 17,
    }, scan_4x8[0..8]);
    try std.testing.expectEqualSlices(u16, &[_]u16{
        0, 1, 4, 2, 5, 8, 3, 6,
    }, scan_8x4[0..8]);
    try std.testing.expectEqualSlices(u16, &[_]u16{
        0, 32, 1, 2, 33, 64, 96, 65,
    }, scan_32x32[0..8]);
}
