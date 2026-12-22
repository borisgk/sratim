const std = @import("std");

pub fn formatVttTime(writer: anytype, total_seconds: f64) !void {
    const max_sec: f64 = 359_999_999.0; // safely within u64 ms range
    const sec_val = if (!std.math.isFinite(total_seconds) or total_seconds < 0.0)
        0.0
    else
        @min(total_seconds, max_sec);
    const total_ms: u64 = @intFromFloat(sec_val * 1000.0);
    const hours = total_ms / (3600 * 1000);
    const mins = (total_ms % (3600 * 1000)) / (60 * 1000);
    const secs = (total_ms % (60 * 1000)) / 1000;
    const ms = total_ms % 1000;

    try writer.print("{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}", .{ hours, mins, secs, ms });
}

/// Sanitizes cue text in-place so embedded content cannot inject blank lines or `-->` cue headers (MED-18).
pub fn sanitizeVttCueText(out: *std.ArrayList(u8), allocator: std.mem.Allocator, raw_text: []const u8) !void {
    var i: usize = 0;
    var last_was_newline = false;
    while (i < raw_text.len) {
        if (raw_text[i] == '\r') {
            if (i + 1 < raw_text.len and raw_text[i + 1] == '\n') i += 2 else i += 1;
            if (!last_was_newline) {
                try out.append(allocator, '\n');
                last_was_newline = true;
            }
        } else if (raw_text[i] == '\n') {
            i += 1;
            if (!last_was_newline) {
                try out.append(allocator, '\n');
                last_was_newline = true;
            }
        } else if (raw_text[i] == 0) {
            i += 1;
        } else if (i + 2 < raw_text.len and raw_text[i] == '-' and raw_text[i + 1] == '-' and raw_text[i + 2] == '>') {
            try out.appendSlice(allocator, "->");
            i += 3;
            last_was_newline = false;
        } else {
            try out.append(allocator, raw_text[i]);
            i += 1;
            last_was_newline = false;
        }
    }
}

/// Extracts UTF-8 cue payload text from an ISO/IEC 14496-30 `wvtt` MP4 sample (`vttc` -> `payl` boxes) (MED-18).
pub fn cleanWvttSample(out: *std.ArrayList(u8), allocator: std.mem.Allocator, raw_sample: []const u8) !void {
    var pos: usize = 0;
    while (pos + 8 <= raw_sample.len) {
        const box_size: usize = std.mem.readInt(u32, raw_sample[pos..][0..4], .big);
        if (box_size < 8 or pos + box_size > raw_sample.len) break;
        const box_type = raw_sample[pos + 4 ..][0..4];

        if (std.mem.eql(u8, box_type, "vttc")) {
            var inner: usize = pos + 8;
            const inner_end = pos + box_size;
            while (inner + 8 <= inner_end) {
                const sub_size: usize = std.mem.readInt(u32, raw_sample[inner..][0..4], .big);
                if (sub_size < 8 or inner + sub_size > inner_end) break;
                const sub_type = raw_sample[inner + 4 ..][0..4];
                if (std.mem.eql(u8, sub_type, "payl")) {
                    const payload = raw_sample[inner + 8 .. inner + sub_size];
                    if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') {
                        try out.append(allocator, '\n');
                    }
                    try sanitizeVttCueText(out, allocator, payload);
                }
                inner += sub_size;
            }
        }
        pos += box_size;
    }
}

pub fn cleanMovText(out: *std.ArrayList(u8), allocator: std.mem.Allocator, raw_sample: []const u8) !void {
    if (raw_sample.len < 2) return;
    const text_len: usize = @intCast(std.mem.readInt(u16, raw_sample[0..2], .big));
    if (text_len == 0) return;
    const available_text_len = @min(text_len, raw_sample.len - 2);
    const text_slice = raw_sample[2 .. 2 + available_text_len];
    try sanitizeVttCueText(out, allocator, text_slice);
}

fn isAllAsciiDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| {
        if (!std.ascii.isDigit(ch)) return false;
    }
    return true;
}

pub fn cleanAssText(out: *std.ArrayList(u8), allocator: std.mem.Allocator, ass_raw: []const u8) !void {
    var text = std.mem.trim(u8, ass_raw, " \t\r\n\x00");
    if (text.len == 0) return;

    var is_dialogue_prefix = false;

    if (text.len >= 9 and std.ascii.eqlIgnoreCase(text[0..9], "dialogue:")) {
        text = std.mem.trimStart(u8, text[9..], " \t");
        is_dialogue_prefix = true;
    } else if (text.len >= 8 and std.ascii.eqlIgnoreCase(text[0..8], "comment:")) {
        text = std.mem.trimStart(u8, text[8..], " \t");
        is_dialogue_prefix = true;
    }

    if (is_dialogue_prefix) {
        var commas: usize = 0;
        for (text, 0..) |ch, idx| {
            if (ch == ',') {
                commas += 1;
                if (commas == 9) {
                    text = text[idx + 1 ..];
                    break;
                }
            }
        }
    } else {
        var commas: usize = 0;
        var eighth_comma_idx: ?usize = null;

        for (text, 0..) |ch, idx| {
            if (ch == ',') {
                commas += 1;
                if (commas == 8) {
                    eighth_comma_idx = idx;
                    break;
                }
            }
        }

        if (eighth_comma_idx) |idx| {
            const prefix = text[0..idx];
            // Matroska S_TEXT/ASS blocks have format: ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
            var first_two_numeric = false;
            if (std.mem.indexOfScalar(u8, prefix, ',')) |c1| {
                const rest = prefix[c1 + 1 ..];
                if (std.mem.indexOfScalar(u8, rest, ',')) |c2| {
                    const f1 = std.mem.trim(u8, prefix[0..c1], " \t");
                    const f2 = std.mem.trim(u8, rest[0..c2], " \t");
                    if (isAllAsciiDigits(f1) and isAllAsciiDigits(f2)) {
                        first_two_numeric = true;
                    }
                }
            }
            if (first_two_numeric or
                std.mem.indexOf(u8, prefix, "Default") != null or
                std.mem.indexOf(u8, prefix, "0,0,0") != null or
                std.mem.indexOf(u8, prefix, "0:00:") != null)
            {
                text = text[idx + 1 ..];
            }
        }
    }

    var raw_cleaned = std.ArrayList(u8).empty;
    defer raw_cleaned.deinit(allocator);

    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '{') {
            while (i < text.len and text[i] != '}') : (i += 1) {}
            if (i < text.len) i += 1;
        } else if (i + 1 < text.len and text[i] == '\\' and (text[i + 1] == 'N' or text[i + 1] == 'n')) {
            try raw_cleaned.append(allocator, '\n');
            i += 2;
        } else if (i + 1 < text.len and text[i] == '\\' and (text[i + 1] == 'h' or text[i + 1] == 'H')) {
            try raw_cleaned.append(allocator, ' ');
            i += 2;
        } else {
            try raw_cleaned.append(allocator, text[i]);
            i += 1;
        }
    }
    try sanitizeVttCueText(out, allocator, raw_cleaned.items);
}
