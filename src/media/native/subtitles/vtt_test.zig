const std = @import("std");
const vtt = @import("vtt.zig");

test "formatVttTime" {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    try vtt.formatVttTime(&aw.writer, 3661.543);
    try std.testing.expectEqualStrings("01:01:01.543", aw.written());
}

test "formatVttTime handles NaN, Inf, and negative values safely (WEB-08)" {
    const alloc = std.testing.allocator;
    const cases = [_]f64{ -5.0, std.math.nan(f64), -std.math.inf(f64), std.math.inf(f64) };
    for (cases) |val| {
        var aw = std.Io.Writer.Allocating.init(alloc);
        defer aw.deinit();
        try vtt.formatVttTime(&aw.writer, val);
        try std.testing.expectEqualStrings("00:00:00.000", aw.written());
    }
}

test "cleanAssText" {
    var out = std.ArrayList(u8).empty;
    defer out.deinit(std.testing.allocator);

    const raw = "Dialogue: 0,0:01:00.00,0:01:05.00,Default,,0,0,0,,{\\an8}Hello\\NWorld!";
    try vtt.cleanAssText(&out, std.testing.allocator, raw);
    try std.testing.expectEqualStrings("Hello\nWorld!", out.items);
}

test "cleanMovText" {
    var out = std.ArrayList(u8).empty;
    defer out.deinit(std.testing.allocator);

    // 2-byte big endian length 13 (0x000D) + "Hello\r\nWorld!"
    const raw = "\x00\x0DHello\r\nWorld!";
    try vtt.cleanMovText(&out, std.testing.allocator, raw);
    try std.testing.expectEqualStrings("Hello\nWorld!", out.items);
}

test "MED-18: cleanWvttSample extracts vttc/payl and sanitizes cue injection" {
    const allocator = std.testing.allocator;
    var out = std.ArrayList(u8).empty;
    defer out.deinit(allocator);

    // vttc (size 30) -> payl (size 22) -> "Hi\n\n00:00 --> 00:01"
    const payload = "Hi\n\n00:00 --> 00:01";
    var box: [8 + 8 + payload.len]u8 = undefined;
    std.mem.writeInt(u32, box[0..4], box.len, .big);
    @memcpy(box[4..8], "vttc");
    std.mem.writeInt(u32, box[8..12], 8 + payload.len, .big);
    @memcpy(box[12..16], "payl");
    @memcpy(box[16..], payload);

    try vtt.cleanWvttSample(&out, allocator, &box);
    try std.testing.expectEqualStrings("Hi\n00:00 -> 00:01", out.items);
}

test "MED-18: cleanAssText strips Matroska numeric ReadOrder,Layer custom-style headers" {
    const allocator = std.testing.allocator;
    var out = std.ArrayList(u8).empty;
    defer out.deinit(allocator);

    const raw = "42,1,CustomStyle,Speaker,10,20,30,,{\\i1}Line 1\\NLine 2";
    try vtt.cleanAssText(&out, allocator, raw);
    try std.testing.expectEqualStrings("Line 1\nLine 2", out.items);
}
