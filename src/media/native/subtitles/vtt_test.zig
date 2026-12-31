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
    try std.testing.expectEqualStrings("<i>Line 1\nLine 2</i>", out.items);
}

test "cleanAssText converts ASS inline styles to WebVTT tags" {
    const allocator = std.testing.allocator;

    const cases = [_]struct { input: []const u8, expected: []const u8 }{
        .{ .input = "{\\i1}Italic{\\i0}", .expected = "<i>Italic</i>" },
        .{ .input = "{\\b1}Bold{\\b0}", .expected = "<b>Bold</b>" },
        .{ .input = "{\\b700}Heavy{\\b400}Light", .expected = "<b>Heavy</b>Light" },
        .{ .input = "{\\u1}Under{\\u0}", .expected = "<u>Under</u>" },
        .{ .input = "{\\s1}Strike{\\s0}", .expected = "<s>Strike</s>" },
        .{ .input = "{\\i1}a{\\b1}b{\\i0}c{\\b0}", .expected = "<i>a<b>b</b></i><b>c</b>" },
        .{ .input = "{\\i1\\b1}Both{\\r}Plain", .expected = "<i><b>Both</b></i>Plain" },
        .{ .input = "{\\i1\\b1}Unclosed", .expected = "<i><b>Unclosed</b></i>" },
        .{ .input = "{\\an8\\blur2\\bord1\\iclip(0,0,10,10)\\shad2}Plain", .expected = "Plain" },
        .{ .input = "<i>Italic</i> & <b>Bold</b>", .expected = "<i>Italic</i> & <b>Bold</b>" },
    };

    for (cases) |tc| {
        var out = std.ArrayList(u8).empty;
        defer out.deinit(allocator);
        try vtt.cleanAssText(&out, allocator, tc.input);
        try std.testing.expectEqualStrings(tc.expected, out.items);
    }
}
