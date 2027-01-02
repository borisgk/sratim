const std = @import("std");
const builtin = @import("builtin");
const thumbnailer = @import("../media/native/thumbnailer.zig");

/// Parse an integer query parameter by name from a URL target string.
/// Robust against trailing whitespace, encoded characters, or fragment identifiers.
pub fn parseQueryInt(comptime T: type, target: []const u8, name: []const u8) ?T {
    const q_idx = std.mem.indexOfScalar(u8, target, '?') orelse return null;
    const after_q = target[q_idx + 1 ..];
    const query = if (std.mem.indexOfScalar(u8, after_q, '#')) |hash_idx|
        after_q[0..hash_idx]
    else
        after_q;
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |param| {
        if (std.mem.startsWith(u8, param, name) and param.len > name.len and param[name.len] == '=') {
            const raw = param[name.len + 1 ..];
            var end_idx: usize = 0;
            if (raw.len > 0 and (raw[0] == '+' or raw[0] == '-')) {
                end_idx = 1;
            }
            while (end_idx < raw.len and std.ascii.isDigit(raw[end_idx])) {
                end_idx += 1;
            }
            if (end_idx == 0 or (end_idx == 1 and (raw[0] == '+' or raw[0] == '-'))) return null;
            return std.fmt.parseInt(T, raw[0..end_idx], 10) catch null;
        }
    }
    return null;
}

/// Parse a float query parameter by name from a URL target string.
pub fn parseQueryFloat(target: []const u8, name: []const u8) ?f64 {
    const q_idx = std.mem.indexOfScalar(u8, target, '?') orelse return null;
    const after_q = target[q_idx + 1 ..];
    const query = if (std.mem.indexOfScalar(u8, after_q, '#')) |hash_idx|
        after_q[0..hash_idx]
    else
        after_q;
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |param| {
        if (std.mem.startsWith(u8, param, name) and param.len > name.len and param[name.len] == '=') {
            const raw = param[name.len + 1 ..];
            var end_idx: usize = 0;
            if (raw.len > 0 and (raw[0] == '+' or raw[0] == '-')) {
                end_idx = 1;
            }
            var has_dot = false;
            while (end_idx < raw.len) {
                const ch = raw[end_idx];
                if (std.ascii.isDigit(ch)) {
                    end_idx += 1;
                } else if (ch == '.' and !has_dot) {
                    has_dot = true;
                    end_idx += 1;
                } else {
                    break;
                }
            }
            if (end_idx == 0 or (end_idx == 1 and (raw[0] == '+' or raw[0] == '-'))) return null;
            return std.fmt.parseFloat(f64, raw[0..end_idx]) catch null;
        }
    }
    return null;
}

pub fn getLanIp(allocator: std.mem.Allocator) !?[]const u8 {
    if (builtin.os.tag == .linux) {
        const fd = std.posix.openatZ(std.posix.AT.FDCWD, "/proc/net/fib_trie", .{ .ACCMODE = .RDONLY }, 0) catch return null;
        defer _ = std.os.linux.close(fd);

        var content_buf = std.ArrayList(u8).empty;
        defer content_buf.deinit(allocator);
        var chunk: [4096]u8 = undefined;
        while (content_buf.items.len < 256 * 1024) {
            const n = std.posix.read(fd, &chunk) catch break;
            if (n == 0) break;
            content_buf.appendSlice(allocator, chunk[0..n]) catch break;
        }
        const content = content_buf.items;

        var it = std.mem.splitScalar(u8, content, '\n');
        var candidate_ip: ?[]const u8 = null;

        while (it.next()) |line| {
            const trimmed = std.mem.trim(u8, line, " \t\r");
            if (std.mem.startsWith(u8, trimmed, "|-- ")) {
                const ip_part = trimmed[4..];
                if (std.mem.indexOfScalar(u8, ip_part, '.') != null and !std.mem.startsWith(u8, ip_part, "127.")) {
                    candidate_ip = ip_part;
                }
            } else if (candidate_ip != null and std.mem.indexOf(u8, trimmed, "host LOCAL") != null) {
                return try allocator.dupe(u8, candidate_ip.?);
            }
        }
    }
    return null;
}

const video_extensions = [_][]const u8{ ".mkv", ".mp4", ".m4v", ".avi", ".ts", ".webm", ".mov" };

pub fn isVideoFile(basename: []const u8) bool {
    const dot_idx = std.mem.lastIndexOfScalar(u8, basename, '.') orelse return false;
    const ext = basename[dot_idx..];
    inline for (video_extensions) |valid_ext| {
        if (std.ascii.eqlIgnoreCase(ext, valid_ext)) return true;
    }
    return false;
}

/// Percent-encodes a path for use in an HTML href attribute.
pub fn writePercentEncoded(list: *std.ArrayList(u8), allocator: std.mem.Allocator, input: []const u8) !void {
    try list.ensureUnusedCapacity(allocator, input.len);
    var start: usize = 0;
    for (input, 0..) |ch, i| {
        const replacement = switch (ch) {
            ' ' => "%20",
            '#' => "%23",
            '?' => "%3F",
            '&' => "%26",
            '%' => "%25",
            '"' => "%22",
            '<' => "%3C",
            '>' => "%3E",
            '\'' => "%27",
            else => continue,
        };
        if (i > start) {
            try list.appendSlice(allocator, input[start..i]);
        }
        try list.appendSlice(allocator, replacement);
        start = i + 1;
    }
    if (start < input.len) {
        try list.appendSlice(allocator, input[start..]);
    }
}

/// Escapes HTML special characters for safe injection into text content.
pub fn escapeHtml(list: *std.ArrayList(u8), allocator: std.mem.Allocator, input: []const u8) !void {
    try list.ensureUnusedCapacity(allocator, input.len);
    var start: usize = 0;
    for (input, 0..) |ch, i| {
        const replacement = switch (ch) {
            '<' => "&lt;",
            '>' => "&gt;",
            '&' => "&amp;",
            '"' => "&quot;",
            '\'' => "&#39;",
            else => continue,
        };
        if (i > start) {
            try list.appendSlice(allocator, input[start..i]);
        }
        try list.appendSlice(allocator, replacement);
        start = i + 1;
    }
    if (start < input.len) {
        try list.appendSlice(allocator, input[start..]);
    }
}

/// HTML-escapes a string and returns a newly allocated slice.
pub fn escapeHtmlAlloc(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    if (std.mem.indexOfAny(u8, input, "<>&\"'") == null) {
        return try allocator.dupe(u8, input);
    }
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    try escapeHtml(&out, allocator, input);
    return out.toOwnedSlice(allocator);
}

/// Escapes a string for safe embedding inside a single-quoted JS string literal
/// within a double-quoted HTML attribute (e.g. `onclick="fn('{s}')"`).
pub fn escapeJsAttrAlloc(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var js_buf = std.ArrayList(u8).empty;
    defer js_buf.deinit(allocator);
    try escapeForJs(&js_buf, allocator, input);

    var html_buf = std.ArrayList(u8).empty;
    errdefer html_buf.deinit(allocator);
    try escapeHtml(&html_buf, allocator, js_buf.items);
    return html_buf.toOwnedSlice(allocator);
}

/// Validates a relative cached TMDB image path of the form `{category}/{size}/{filename}`
/// (e.g. `posters/w185/abc123.jpg`), rejecting traversal, query/fragment chars, and unknown folders.
pub fn isValidTmdbCacheRelPath(rel_path: []const u8) bool {
    if (rel_path.len == 0 or rel_path.len > 256) return false;
    var it = std.mem.splitScalar(u8, rel_path, '/');
    const category = it.next() orelse return false;
    const size = it.next() orelse return false;
    const filename = it.next() orelse return false;
    if (it.next() != null) return false;

    const valid_cat = std.mem.eql(u8, category, "posters") or
        std.mem.eql(u8, category, "backdrops") or
        std.mem.eql(u8, category, "stills") or
        std.mem.eql(u8, category, "profiles");
    if (!valid_cat) return false;

    const valid_size = std.mem.eql(u8, size, "w92") or
        std.mem.eql(u8, size, "w185") or
        std.mem.eql(u8, size, "w300") or
        std.mem.eql(u8, size, "w342") or
        std.mem.eql(u8, size, "w500") or
        std.mem.eql(u8, size, "w780") or
        std.mem.eql(u8, size, "w1280") or
        std.mem.eql(u8, size, "original");
    if (!valid_size) return false;

    return isValidTmdbFilename(filename);
}

/// Validates a single TMDB image filename (no slashes, traversal, query, or special chars).
pub fn isValidTmdbFilename(filename: []const u8) bool {
    if (filename.len == 0 or filename.len > 128) return false;
    if (filename[0] == '.' or std.mem.indexOf(u8, filename, "..") != null) return false;
    for (filename) |ch| {
        const ok = std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '_' or ch == '-';
        if (!ok) return false;
    }
    return true;
}

/// Atomically writes `data` to `sub_path` under `dir` using a unique temporary file and rename.
pub fn writeFileAtomic(dir: std.Io.Dir, io: std.Io, allocator: std.mem.Allocator, sub_path: []const u8, data: []const u8) !void {
    var rand_bytes: [8]u8 = undefined;
    io.random(&rand_bytes);
    const hex = "0123456789abcdef";
    var rand_hex: [16]u8 = undefined;
    for (rand_bytes, 0..) |b, i| {
        rand_hex[i * 2] = hex[b >> 4];
        rand_hex[i * 2 + 1] = hex[b & 0x0f];
    }

    const tmp_path = try std.fmt.allocPrint(allocator, "{s}.{s}.tmp", .{ sub_path, rand_hex });
    defer allocator.free(tmp_path);

    errdefer dir.deleteFile(io, tmp_path) catch {};
    try dir.writeFile(io, .{ .sub_path = tmp_path, .data = data });
    try dir.rename(tmp_path, dir, sub_path, io);
}

/// Percent-encodes a string for safe embedding as a URL query parameter value.
pub fn writePercentEncodedQueryParam(list: *std.ArrayList(u8), allocator: std.mem.Allocator, input: []const u8) !void {
    try list.ensureUnusedCapacity(allocator, input.len);
    var start: usize = 0;
    for (input, 0..) |ch, i| {
        const replacement = switch (ch) {
            ' ' => "%20",
            '/' => "%2F",
            '?' => "%3F",
            '=' => "%3D",
            '&' => "%26",
            '#' => "%23",
            '%' => "%25",
            '"' => "%22",
            '<' => "%3C",
            '>' => "%3E",
            '\'' => "%27",
            else => continue,
        };
        if (i > start) {
            try list.appendSlice(allocator, input[start..i]);
        }
        try list.appendSlice(allocator, replacement);
        start = i + 1;
    }
    if (start < input.len) {
        try list.appendSlice(allocator, input[start..]);
    }
}

/// Parse and percent-decode a string query parameter by name from a URL target string.
/// Caller owns the returned allocated slice if non-null.
pub fn parseQueryString(allocator: std.mem.Allocator, target: []const u8, name: []const u8) ?[]const u8 {
    const q_idx = std.mem.indexOfScalar(u8, target, '?') orelse return null;
    const after_q = target[q_idx + 1 ..];
    const query = if (std.mem.indexOfScalar(u8, after_q, '#')) |hash_idx|
        after_q[0..hash_idx]
    else
        after_q;
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |param| {
        if (std.mem.startsWith(u8, param, name) and param.len > name.len and param[name.len] == '=') {
            const raw = param[name.len + 1 ..];
            // Fast path: if no percent-encoding is present, dupe directly
            if (std.mem.indexOfScalar(u8, raw, '%') == null) {
                return allocator.dupe(u8, raw) catch null;
            }
            const decoded = allocator.dupe(u8, raw) catch return null;
            const res = std.Uri.percentDecodeInPlace(decoded);
            if (res.len != decoded.len) {
                const final = allocator.dupe(u8, res) catch {
                    allocator.free(decoded);
                    return null;
                };
                allocator.free(decoded);
                return final;
            }
            return decoded;
        }
    }
    return null;
}

/// Validates that a redirect target is a safe relative path on the same origin.
pub fn isValidRedirect(target: []const u8) bool {
    if (target.len == 0 or target[0] != '/') return false;
    if (target.len > 1 and target[1] == '/') return false;
    for (target) |ch| {
        if (ch <= 32 or ch >= 127) return false;
        switch (ch) {
            '\\', '"', '\'', '<', '>' => return false,
            else => {},
        }
    }
    return true;
}

/// Reads an HTTP request body completely into a newly allocated buffer.
/// Uses body_buf for reading chunks via request.readerExpectNone.
/// Caller owns the returned slice and must free it with allocator.
pub fn readRequestBody(request: *std.http.Server.Request, allocator: std.mem.Allocator, body_buf: []u8) ![]u8 {
    return readRequestBodyWithLimit(request, allocator, body_buf, 10 * 1024 * 1024);
}

/// Reads an HTTP request body up to max_size bytes into a newly allocated buffer.
/// Returns error.PayloadTooLarge if the incoming body exceeds max_size.
pub fn readRequestBodyWithLimit(request: *std.http.Server.Request, allocator: std.mem.Allocator, body_buf: []u8, max_size: usize) ![]u8 {
    if (request.head.content_length) |cl| {
        if (cl > max_size) return error.PayloadTooLarge;
    }

    var reader = request.readerExpectNone(body_buf);
    var body_data = std.ArrayList(u8).empty;
    errdefer body_data.deinit(allocator);

    if (request.head.content_length) |cl| {
        try body_data.ensureTotalCapacity(allocator, @intCast(cl));
    }

    var chunk_buf: [8192]u8 = undefined;
    while (true) {
        const n = reader.readSliceShort(&chunk_buf) catch |err| {
            if (err == error.EndOfStream) break;
            return err;
        };
        if (n == 0) break;
        if (body_data.items.len + n > max_size) {
            return error.PayloadTooLarge;
        }
        try body_data.appendSlice(allocator, chunk_buf[0..n]);
    }
    return try body_data.toOwnedSlice(allocator);
}

/// Escapes a string for safe embedding into JSON string literals (including inside HTML `<script>` blocks).
pub fn escapeJsonString(out: *std.ArrayList(u8), allocator: std.mem.Allocator, input: []const u8) !void {
    try out.ensureUnusedCapacity(allocator, input.len);
    var start: usize = 0;
    for (input, 0..) |ch, i| {
        const replacement: ?[]const u8 = switch (ch) {
            '\\' => "\\\\",
            '"' => "\\\"",
            '\n' => "\\n",
            '\r' => "\\r",
            '\t' => "\\t",
            '<' => "\\u003c",
            '>' => "\\u003e",
            '&' => "\\u0026",
            else => null,
        };
        if (replacement) |rep| {
            if (i > start) {
                try out.appendSlice(allocator, input[start..i]);
            }
            try out.appendSlice(allocator, rep);
            start = i + 1;
        } else if (ch < 0x20) {
            if (i > start) {
                try out.appendSlice(allocator, input[start..i]);
            }
            var esc_buf: [6]u8 = undefined;
            const hex = "0123456789abcdef";
            esc_buf[0] = '\\';
            esc_buf[1] = 'u';
            esc_buf[2] = '0';
            esc_buf[3] = '0';
            esc_buf[4] = hex[ch >> 4];
            esc_buf[5] = hex[ch & 0x0f];
            try out.appendSlice(allocator, &esc_buf);
            start = i + 1;
        }
    }
    if (start < input.len) {
        try out.appendSlice(allocator, input[start..]);
    }
}

/// Escapes a string for safe embedding into JSON string literals, returning an allocated slice.
pub fn escapeJsonAlloc(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var needs_escape = false;
    for (input) |ch| {
        if (ch < 0x20 or ch == '\\' or ch == '"' or ch == '<' or ch == '>' or ch == '&') {
            needs_escape = true;
            break;
        }
    }
    if (!needs_escape) {
        return try allocator.dupe(u8, input);
    }
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    try escapeJsonString(&out, allocator, input);
    return out.toOwnedSlice(allocator);
}

/// Escapes a string for safe embedding into JavaScript string literals inside HTML templates.
pub fn escapeForJs(out: *std.ArrayList(u8), allocator: std.mem.Allocator, input: []const u8) !void {
    try out.ensureUnusedCapacity(allocator, input.len);
    var start: usize = 0;
    for (input, 0..) |ch, i| {
        const replacement = switch (ch) {
            '\\' => "\\\\",
            '"' => "\\\"",
            '\'' => "\\'",
            '<' => "\\u003c",
            '>' => "\\u003e",
            '\n' => "\\n",
            '\r' => "\\r",
            else => continue,
        };
        if (i > start) {
            try out.appendSlice(allocator, input[start..i]);
        }
        try out.appendSlice(allocator, replacement);
        start = i + 1;
    }
    if (start < input.len) {
        try out.appendSlice(allocator, input[start..]);
    }
}

/// Extracts the raw (encoded) value for a given key from an application/x-www-form-urlencoded body.
pub fn getFormValue(body: []const u8, key: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, body, '&');
    while (it.next()) |pair| {
        if (std.mem.startsWith(u8, pair, key) and pair.len > key.len and pair[key.len] == '=') {
            return pair[key.len + 1 ..];
        }
    }
    return null;
}

inline fn hexDigit(ch: u8) ?u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => null,
    };
}

/// Decodes an application/x-www-form-urlencoded value: converts '+' to space and decodes %XX sequences.
/// Caller owns the returned slice and must free it with allocator.
pub fn urlDecode(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    // Fast path: if there are no '+' or '%' characters, dupe directly.
    if (std.mem.indexOfAny(u8, input, "+%") == null) {
        return try allocator.dupe(u8, input);
    }

    const out = try allocator.alloc(u8, input.len);
    errdefer allocator.free(out);

    var i: usize = 0;
    var out_idx: usize = 0;
    while (i < input.len) {
        if (input[i] == '+') {
            out[out_idx] = ' ';
            out_idx += 1;
            i += 1;
        } else if (input[i] == '%' and i + 2 < input.len) {
            const h1 = hexDigit(input[i + 1]);
            const h2 = hexDigit(input[i + 2]);
            if (h1 != null and h2 != null) {
                out[out_idx] = (h1.? << 4) | h2.?;
                out_idx += 1;
                i += 3;
            } else {
                out[out_idx] = '%';
                out_idx += 1;
                i += 1;
            }
        } else {
            out[out_idx] = input[i];
            out_idx += 1;
            i += 1;
        }
    }

    if (out_idx == input.len) {
        return out;
    }
    return try allocator.realloc(out, out_idx);
}

pub const LocalThumbRef = struct {
    prefix: u8, // 'm', 'e', or 's'
    id: i64,
    version: u8,
};

/// Parses a versioned virtual local thumbnail filename matching `^local_[mes]_[0-9]+_v[0-9]+\.jpg$`.
pub fn parseLocalThumbFilename(name: []const u8) ?LocalThumbRef {
    // Minimum valid: "local_m_1_v1.jpg" (16 chars)
    if (name.len < 16 or name.len > 48) return null;
    if (!std.mem.startsWith(u8, name, "local_")) return null;
    if (!std.mem.endsWith(u8, name, ".jpg")) return null;
    const prefix = name[6];
    if (prefix != 'm' and prefix != 'e' and prefix != 's') return null;
    if (name[7] != '_') return null;

    const body = name[8 .. name.len - 4];
    const v_idx = std.mem.indexOf(u8, body, "_v") orelse return null;
    const id_str = body[0..v_idx];
    const ver_str = body[v_idx + 2 ..];
    if (id_str.len == 0 or ver_str.len == 0) return null;
    for (id_str) |c| {
        if (!std.ascii.isDigit(c)) return null;
    }
    for (ver_str) |c| {
        if (!std.ascii.isDigit(c)) return null;
    }
    const id = std.fmt.parseInt(i64, id_str, 10) catch return null;
    const version = std.fmt.parseInt(u8, ver_str, 10) catch return null;
    return .{ .prefix = prefix, .id = id, .version = version };
}

/// Resolves an item's artwork path for Web UI and API rendering:
/// prefers TMDb `tmdb_path` when non-empty; otherwise falls back to `/local_{prefix}_{id}_v{ver}.jpg`
/// when `has_thumb` is true.
pub fn resolveArtworkPath(
    buf: *[48]u8,
    tmdb_path: ?[]const u8,
    has_thumb: bool,
    prefix: u8,
    id: i64,
) ?[]const u8 {
    if (tmdb_path) |p| {
        if (p.len > 0) return p;
    }
    if (has_thumb) {
        return std.fmt.bufPrint(buf, "/local_{c}_{d}_v{d}.jpg", .{ prefix, id, thumbnailer.CURRENT_THUMB_VERSION }) catch null;
    }
    return null;
}

/// Appends the resolved image `src` URL for a poster/still path into an HTML buffer.
/// Both TMDb paths and local `/local_{m|e|s}_{id}_v{ver}.jpg` paths are served under `tmdb_prefix`.
pub fn appendArtworkSrc(
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    tmdb_prefix: []const u8,
    artwork_path: []const u8,
) !void {
    try out.appendSlice(allocator, tmdb_prefix);
    try escapeHtml(out, allocator, artwork_path);
}

pub const RESUME_MIN_SECS: f64 = 10.0;
pub const WATCHED_RATIO: f64 = 0.95;
pub const WATCHED_END_MARGIN_SECS: f64 = 3.0;

pub const WatchState = enum {
    unwatched,
    in_progress,
    watched,
};

/// Classifies a user's playback progress for a movie or episode consistently across
/// Continue Watching, the TV show view, API v1, and player auto-resume.
pub fn classifyWatchState(position: f64, duration: f64) WatchState {
    if (!std.math.isFinite(position) or position <= RESUME_MIN_SECS) {
        return .unwatched;
    }
    if (std.math.isFinite(duration) and duration > 0.0 and
        (position >= duration * WATCHED_RATIO or position >= duration - WATCHED_END_MARGIN_SECS))
    {
        return .watched;
    }
    return .in_progress;
}

/// Formats a playback position in seconds as `M:SS` (or `H:MM:SS` for >= 1 hour).
pub fn formatTimestamp(buf: []u8, seconds: f64) []const u8 {
    if (!std.math.isFinite(seconds) or seconds <= 0.0) {
        return std.fmt.bufPrint(buf, "0:00", .{}) catch "0:00";
    }
    const max_secs: f64 = @floatFromInt(std.math.maxInt(u64));
    const clamped = @min(@floor(seconds), max_secs);
    const total_secs: u64 = @intFromFloat(clamped);
    const hours = total_secs / 3600;
    const mins = (total_secs % 3600) / 60;
    const secs = total_secs % 60;
    if (hours > 0) {
        return std.fmt.bufPrint(buf, "{d}:{d:0>2}:{d:0>2}", .{ hours, mins, secs }) catch "0:00";
    }
    return std.fmt.bufPrint(buf, "{d}:{d:0>2}", .{ mins, secs }) catch "0:00";
}

/// Returns true if the request advertises `gzip` in `Accept-Encoding` with non-zero quality.
pub fn acceptsGzip(request: *std.http.Server.Request) bool {
    var it = request.iterateHeaders();
    while (it.next()) |hdr| {
        if (!std.ascii.eqlIgnoreCase(hdr.name, "accept-encoding")) continue;
        var enc_it = std.mem.splitScalar(u8, hdr.value, ',');
        while (enc_it.next()) |entry| {
            const trimmed = std.mem.trim(u8, entry, " \t");
            if (trimmed.len == 0) continue;
            var param_it = std.mem.splitScalar(u8, trimmed, ';');
            const name = std.mem.trim(u8, param_it.next() orelse "", " \t");
            if (!std.ascii.eqlIgnoreCase(name, "gzip")) continue;
            var allowed = true;
            while (param_it.next()) |param| {
                const p = std.mem.trim(u8, param, " \t");
                if (p.len >= 2 and (p[0] == 'q' or p[0] == 'Q') and p[1] == '=') {
                    const q_val = std.fmt.parseFloat(f32, std.mem.trim(u8, p[2..], " \t")) catch 1.0;
                    if (q_val <= 0.0) allowed = false;
                }
            }
            if (allowed) return true;
        }
    }
    return false;
}

/// Compresses `input` into a newly allocated gzip byte slice using heap-allocated flate state.
pub fn gzipCompressAlloc(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var out = try std.Io.Writer.Allocating.initCapacity(allocator, @max(64, input.len / 4));
    errdefer out.deinit();

    const window_buf = try allocator.alloc(u8, std.compress.flate.max_window_len);
    defer allocator.free(window_buf);

    const comp = try allocator.create(std.compress.flate.Compress);
    defer allocator.destroy(comp);

    comp.* = try std.compress.flate.Compress.init(&out.writer, window_buf, .gzip, .default);
    try comp.writer.writeAll(input);
    try comp.finish();

    return out.toOwnedSlice();
}

/// Responds with HTML content, transparently gzip-compressing payloads >= 1 KB when accepted.
pub fn respondHtml(request: *std.http.Server.Request, allocator: std.mem.Allocator, html: []const u8) !void {
    if (html.len >= 1024 and acceptsGzip(request)) {
        if (gzipCompressAlloc(allocator, html)) |gz| {
            defer allocator.free(gz);
            if (gz.len < html.len) {
                try request.respond(gz, .{
                    .status = .ok,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "text/html; charset=utf-8" },
                        .{ .name = "content-encoding", .value = "gzip" },
                        .{ .name = "Vary", .value = "Accept-Encoding" },
                    },
                });
                return;
            }
        } else |_| {}
    }

    try request.respond(html, .{
        .status = .ok,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/html; charset=utf-8" },
            .{ .name = "Vary", .value = "Accept-Encoding" },
        },
    });
}

