const std = @import("std");
const main = @import("../../main.zig");
const config_mod = @import("../../config.zig");
const tmdb_client = @import("../../media/tmdb/client.zig");
const utils = @import("../utils.zig");
pub const global_css: []const u8 =
    @embedFile("../css/base.css") ++ "\n" ++
    @embedFile("../css/login.css") ++ "\n" ++
    @embedFile("../css/admin.css") ++ "\n" ++
    @embedFile("../css/catalog.css") ++ "\n" ++
    @embedFile("../css/details.css");

pub const style_css_hash: [16]u8 = blk: {
    @setEvalBranchQuota(500_000);
    const digest = std.hash.Fnv1a_64.hash(global_css);
    break :blk std.fmt.bytesToHex(std.mem.toBytes(std.mem.nativeToBig(u64, digest)), .lower);
};

pub const style_css_url: []const u8 = "/style.css?v=" ++ &style_css_hash;
pub const favicon_ico = @embedFile("../favicon.ico");
pub const font_rubik_latin = @embedFile("../fonts/rubik-latin.woff2");
pub const font_rubik_latin_ext = @embedFile("../fonts/rubik-latin-ext.woff2");
pub const font_rubik_hebrew = @embedFile("../fonts/rubik-hebrew.woff2");
pub const font_rubik_cyrillic = @embedFile("../fonts/rubik-cyrillic.woff2");
pub const font_rubik_cyrillic_ext = @embedFile("../fonts/rubik-cyrillic-ext.woff2");
pub const bg_movies = @embedFile("../assets/movies.webp");
pub const bg_shows = @embedFile("../assets/shows.webp");
pub const bg_other = @embedFile("../assets/other.webp");

var css_gzip_mutex: std.atomic.Mutex = .unlocked;
var cached_css_gzip: ?[]const u8 = null;

fn getGzipGlobalCss() ?[]const u8 {
    while (!css_gzip_mutex.tryLock()) {
        std.atomic.spinLoopHint();
    }
    defer css_gzip_mutex.unlock();

    if (cached_css_gzip) |gz| return gz;
    const gz = utils.gzipCompressAlloc(std.heap.page_allocator, global_css) catch return null;
    if (gz.len >= global_css.len) {
        std.heap.page_allocator.free(gz);
        return null;
    }
    cached_css_gzip = gz;
    return gz;
}

/// Checks if the request target matches a known public static asset route.
/// If matched, serves the static asset and returns `true`. Otherwise returns `false`.
pub fn serveStaticAsset(request: *std.http.Server.Request) !bool {
    const target = request.head.target;

    // Route: Stylesheet
    if (std.mem.startsWith(u8, target, "/style.css")) {
        if (utils.acceptsGzip(request)) {
            if (getGzipGlobalCss()) |gz| {
                try request.respond(gz, .{
                    .status = .ok,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "text/css; charset=utf-8" },
                        .{ .name = "content-encoding", .value = "gzip" },
                        .{ .name = "Vary", .value = "Accept-Encoding" },
                        .{ .name = "Cache-Control", .value = "public, max-age=31536000, immutable" },
                    },
                });
                return true;
            }
        }
        try request.respond(global_css, .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "text/css; charset=utf-8" },
                .{ .name = "Vary", .value = "Accept-Encoding" },
                .{ .name = "Cache-Control", .value = "public, max-age=31536000, immutable" },
            },
        });
        return true;
    }

    // Route: Favicon
    if (std.mem.startsWith(u8, target, "/favicon.ico")) {
        try request.respond(favicon_ico, .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "image/x-icon" },
                .{ .name = "Cache-Control", .value = "public, max-age=31536000, immutable" },
            },
        });
        return true;
    }

    // Route: Fonts (Rubik variable subsets — Latin, Latin-Ext, Hebrew, Cyrillic, Cyrillic-Ext)
    const font_routes = [_]struct { path: []const u8, data: []const u8 }{
        .{ .path = "/fonts/rubik-latin.woff2", .data = font_rubik_latin },
        .{ .path = "/fonts/rubik-latin-ext.woff2", .data = font_rubik_latin_ext },
        .{ .path = "/fonts/rubik-hebrew.woff2", .data = font_rubik_hebrew },
        .{ .path = "/fonts/rubik-cyrillic.woff2", .data = font_rubik_cyrillic },
        .{ .path = "/fonts/rubik-cyrillic-ext.woff2", .data = font_rubik_cyrillic_ext },
    };
    inline for (font_routes) |fr| {
        if (std.mem.startsWith(u8, target, fr.path)) {
            try request.respond(fr.data, .{
                .status = .ok,
                .extra_headers = &.{
                    .{ .name = "content-type", .value = "font/woff2" },
                    .{ .name = "Cache-Control", .value = "public, max-age=31536000, immutable" },
                },
            });
            return true;
        }
    }

    // Route: Asset images
    if (std.mem.startsWith(u8, target, "/assets/movies.webp")) {
        try request.respond(bg_movies, .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "image/webp" },
                .{ .name = "Cache-Control", .value = "public, max-age=31536000, immutable" },
            },
        });
        return true;
    }

    if (std.mem.startsWith(u8, target, "/assets/shows.webp")) {
        try request.respond(bg_shows, .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "image/webp" },
                .{ .name = "Cache-Control", .value = "public, max-age=31536000, immutable" },
            },
        });
        return true;
    }

    if (std.mem.startsWith(u8, target, "/assets/other.webp")) {
        try request.respond(bg_other, .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "image/webp" },
                .{ .name = "Cache-Control", .value = "public, max-age=31536000, immutable" },
            },
        });
        return true;
    }

    return false;
}

/// Serves authenticated TMDB and locally generated artwork under `/images/*` (WEB-07).
/// Must only be called after authentication has succeeded.
pub fn serveImageAsset(request: *std.http.Server.Request, allocator: std.mem.Allocator, io: std.Io, config: *const config_mod.Config) !bool {
    const target = request.head.target;

    if (!std.mem.startsWith(u8, target, "/images/")) {
        return false;
    }

    if (request.head.method != .GET and request.head.method != .HEAD) {
        try request.respond("Method Not Allowed", .{
            .status = .method_not_allowed,
            .extra_headers = &.{
                .{ .name = "allow", .value = "GET, HEAD" },
            },
        });
        return true;
    }

    const query_idx = std.mem.indexOf(u8, target, "?");
    const clean_target = if (query_idx) |idx| target[0..idx] else target;
    const raw_rel_path = clean_target["/images/".len..];

    const decoded = allocator.dupe(u8, raw_rel_path) catch {
        try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        return true;
    };
    defer allocator.free(decoded);
    const rel_path = std.Uri.percentDecodeInPlace(decoded);

    // Strictly validate "{category}/{size}/{filename}" (no traversal, query/fragment, or arbitrary dirs)
    if (!utils.isValidTmdbCacheRelPath(rel_path)) {
        try request.respond("Invalid path", .{ .status = .bad_request });
        return true;
    }

    // Intercept versioned local video thumbnails (e.g. /images/posters/w185/local_m_42_v7.jpg)
    // and serve them directly from .sratim/cache/thumbs/{prefix}_{id}.jpg without ever querying TMDB.
    const filename = rel_path[(std.mem.lastIndexOfScalar(u8, rel_path, '/') orelse 0) + 1 ..];
    if (utils.parseLocalThumbFilename(filename)) |thumb_ref| {
        const thumb_file_path = try std.fmt.allocPrint(allocator, "cache/thumbs/{c}_{d}.jpg", .{ thumb_ref.prefix, thumb_ref.id });
        defer allocator.free(thumb_file_path);

        if (main.app_dir.readFileAlloc(io, thumb_file_path, allocator, std.Io.Limit.limited(4 * 1024 * 1024))) |file_contents| {
            defer allocator.free(file_contents);
            try request.respond(file_contents, .{
                .status = .ok,
                .extra_headers = &.{
                    .{ .name = "content-type", .value = "image/jpeg" },
                    .{ .name = "Cache-Control", .value = "private, max-age=31536000, immutable" },
                },
            });
            return true;
        } else |_| {}

        try request.respond("Not Found", .{ .status = .not_found });
        return true;
    }

    const file_path = try std.fmt.allocPrint(allocator, "images/{s}", .{rel_path});
    defer allocator.free(file_path);

    // 1. Serve from local cache if present
    if (main.app_dir.readFileAlloc(io, file_path, allocator, std.Io.Limit.limited(10 * 1024 * 1024))) |file_contents| {
        defer allocator.free(file_contents);
        try request.respond(file_contents, .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "image/jpeg" },
                .{ .name = "Cache-Control", .value = "private, max-age=31536000, immutable" },
            },
        });
        return true;
    } else |_| {}

    // 2. On-demand proxy fetch from TMDB and cache to disk
    // rel_path format is "{category}/{size}/{filename}", e.g. "profiles/w185/abc.jpg"
    if (std.mem.indexOfScalar(u8, rel_path, '/')) |slash_idx| {
        const tmdb_subpath = rel_path[slash_idx + 1 ..];
        const tmdb_url = try std.fmt.allocPrint(allocator, "https://image.tmdb.org/t/p/{s}", .{tmdb_subpath});
        defer allocator.free(tmdb_url);

        if (tmdb_client.createClient(allocator, config.tmdb_proxy)) |*client_val| {
            var client = client_val.*;
            defer client.deinit();

            if (client.get(tmdb_url, .{})) |response| {
                var res = response;
                defer res.deinit();

                if (res.status.isSuccess() and res.body != null and res.body.?.len > 0) {
                    const body = res.body.?;
                    if (std.mem.lastIndexOfScalar(u8, file_path, '/')) |last_slash| {
                        main.app_dir.createDirPath(io, file_path[0..last_slash]) catch {};
                    }
                    utils.writeFileAtomic(main.app_dir, io, allocator, file_path, body) catch {};

                    try request.respond(body, .{
                        .status = .ok,
                        .extra_headers = &.{
                            .{ .name = "content-type", .value = "image/jpeg" },
                            .{ .name = "Cache-Control", .value = "private, max-age=31536000, immutable" },
                        },
                    });
                    return true;
                }
            } else |_| {}
        } else |_| {}
    }

    try request.respond("Not Found", .{ .status = .not_found });
    return true;
}

test "serveStaticAsset serves cache-busted /style.css?v=<hash> with immutable CSS headers" {
    const allocator = std.testing.allocator;

    try std.testing.expect(std.mem.startsWith(u8, style_css_url, "/style.css?v="));
    try std.testing.expectEqual(@as(usize, "/style.css?v=".len + 16), style_css_url.len);
    for (style_css_url["/style.css?v=".len..]) |ch| {
        try std.testing.expect((ch >= '0' and ch <= '9') or (ch >= 'a' and ch <= 'f'));
    }

    const raw_req = try std.fmt.allocPrint(allocator, "GET {s} HTTP/1.1\r\nHost: localhost\r\n\r\n", .{style_css_url});
    defer allocator.free(raw_req);

    var in_reader = std.Io.Reader.fixed(raw_req);
    var out = std.Io.Writer.Allocating.init(allocator);
    defer out.deinit();

    var srv = std.http.Server.init(&in_reader, &out.writer);
    var req = try srv.receiveHead();
    const served = try serveStaticAsset(&req);
    try std.testing.expect(served);

    const resp = out.written();
    const sep = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse return error.MissingHeaderSeparator;
    const head = resp[0..sep];
    const body = resp[sep + 4 ..];

    try std.testing.expect(std.mem.startsWith(u8, head, "HTTP/1.1 200 OK\r\n"));
    try std.testing.expect(std.mem.indexOf(u8, head, "content-type: text/css; charset=utf-8") != null);
    try std.testing.expect(std.mem.indexOf(u8, head, "Vary: Accept-Encoding") != null);
    try std.testing.expect(std.mem.indexOf(u8, head, "Cache-Control: public, max-age=31536000, immutable") != null);
    try std.testing.expectEqualStrings(global_css, body);
}

test "serveStaticAsset serves gzipped /style.css and WebP assets" {
    const allocator = std.testing.allocator;

    // Gzipped stylesheet
    {
        const raw_req = try std.fmt.allocPrint(allocator, "GET {s} HTTP/1.1\r\nHost: localhost\r\nAccept-Encoding: gzip, deflate, br\r\n\r\n", .{style_css_url});
        defer allocator.free(raw_req);

        var in_reader = std.Io.Reader.fixed(raw_req);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();

        var srv = std.http.Server.init(&in_reader, &out.writer);
        var req = try srv.receiveHead();
        try std.testing.expect(try serveStaticAsset(&req));

        const resp = out.written();
        const sep = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse return error.MissingHeaderSeparator;
        const head = resp[0..sep];
        const body = resp[sep + 4 ..];

        try std.testing.expect(std.mem.startsWith(u8, head, "HTTP/1.1 200 OK\r\n"));
        try std.testing.expect(std.mem.indexOf(u8, head, "content-type: text/css; charset=utf-8") != null);
        try std.testing.expect(std.mem.indexOf(u8, head, "content-encoding: gzip") != null);
        try std.testing.expect(std.mem.indexOf(u8, head, "Vary: Accept-Encoding") != null);
        try std.testing.expect(body.len < global_css.len);

        var gz_in = std.Io.Reader.fixed(body);
        const window_buf = try allocator.alloc(u8, std.compress.flate.max_window_len);
        defer allocator.free(window_buf);
        const decomp = try allocator.create(std.compress.flate.Decompress);
        defer allocator.destroy(decomp);
        decomp.* = std.compress.flate.Decompress.init(&gz_in, .gzip, window_buf);
        const inflated = try decomp.reader.allocRemaining(allocator, .limited(1024 * 1024));
        defer allocator.free(inflated);
        try std.testing.expectEqualStrings(global_css, inflated);
    }

    // WebP background asset
    {
        const raw_req = "GET /assets/movies.webp HTTP/1.1\r\nHost: localhost\r\n\r\n";
        var in_reader = std.Io.Reader.fixed(raw_req);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();

        var srv = std.http.Server.init(&in_reader, &out.writer);
        var req = try srv.receiveHead();
        try std.testing.expect(try serveStaticAsset(&req));

        const resp = out.written();
        const sep = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse return error.MissingHeaderSeparator;
        const head = resp[0..sep];
        const body = resp[sep + 4 ..];

        try std.testing.expect(std.mem.startsWith(u8, head, "HTTP/1.1 200 OK\r\n"));
        try std.testing.expect(std.mem.indexOf(u8, head, "content-type: image/webp") != null);
        try std.testing.expectEqualStrings(bg_movies, body);
    }
}
