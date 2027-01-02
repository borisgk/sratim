const std = @import("std");
const config_mod = @import("../../../config.zig");
const tmdb = @import("../../../media/tmdb.zig");
const tmdb_client = @import("../../../media/tmdb/client.zig");
const main = @import("../../../main.zig");
const utils = @import("../../utils.zig");

pub fn handleApiImageCache(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    io: std.Io,
    config: *const config_mod.Config,
    is_admin: bool,
) !void {
    if (request.head.method != .POST) {
        request.respond("{\"success\":false,\"error\":\"Method not allowed\"}", .{
            .status = .method_not_allowed,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "application/json" },
                .{ .name = "allow", .value = "POST" },
            },
        }) catch return;
        return;
    }

    if (!is_admin) {
        request.respond("{\"success\":false,\"error\":\"Admin access required\"}", .{
            .status = .forbidden,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "application/json" },
            },
        }) catch return;
        return;
    }

    var raw_path: []const u8 = "";
    if (std.mem.indexOf(u8, request.head.target, "?")) |q_idx| {
        const params = request.head.target[q_idx + 1 ..];
        var it = std.mem.splitScalar(u8, params, '&');
        while (it.next()) |param| {
            if (std.mem.startsWith(u8, param, "path=")) {
                raw_path = param[5..];
            }
        }
    }

    if (raw_path.len == 0) {
        request.respond("Missing path parameter", .{ .status = .bad_request }) catch return;
        return;
    }

    const decoded = try allocator.dupe(u8, raw_path);
    defer allocator.free(decoded);
    const path = std.Uri.percentDecodeInPlace(decoded);

    // Disallow path traversal
    if (std.mem.indexOf(u8, path, "..") != null) {
        request.respond("Invalid path", .{ .status = .bad_request }) catch return;
        return;
    }

    var clean = path;
    if (std.mem.startsWith(u8, clean, "/")) clean = clean[1..];
    if (std.mem.startsWith(u8, clean, "images/")) clean = clean[7..];

    // Local video thumbnails never exist on TMDB
    const fname = if (std.mem.lastIndexOfScalar(u8, clean, '/')) |idx| clean[idx + 1 ..] else clean;
    if (utils.parseLocalThumbFilename(fname) != null) {
        var headers_buf: [2]std.http.Header = .{
            .{ .name = "content-type", .value = "application/json" },
            .{ .name = "cache-control", .value = "no-cache" },
        };
        request.respond("{\"success\":true}", .{ .extra_headers = &headers_buf, .status = .ok }) catch return;
        return;
    }

    // If it's a direct profile filename without directories (e.g. "abc.jpg")
    if (std.mem.indexOfScalar(u8, clean, '/') == null) {
        if (!utils.isValidTmdbFilename(clean)) {
            request.respond("Invalid path", .{ .status = .bad_request }) catch return;
            return;
        }
        const p = try std.fmt.allocPrint(allocator, "/{s}", .{clean});
        defer allocator.free(p);
        tmdb.downloadProfileImage(allocator, io, p, config.tmdb_proxy) catch |err| {
            std.debug.print("handleApiImageCache downloadProfileImage error: {}\n", .{err});
        };
    } else if (!utils.isValidTmdbCacheRelPath(clean)) {
        request.respond("Invalid path", .{ .status = .bad_request }) catch return;
        return;
    } else if (std.mem.startsWith(u8, clean, "profiles/w185/")) {
        const p = clean["profiles/w185".len..];
        tmdb.downloadProfileImage(allocator, io, p, config.tmdb_proxy) catch |err| {
            std.debug.print("handleApiImageCache downloadProfileImage error: {}\n", .{err});
        };
    } else {
        // Format: {category}/{size}/{filename}, e.g. "posters/w500/abc.jpg"
        if (std.mem.indexOfScalar(u8, clean, '/')) |slash_idx| {
            const tmdb_subpath = clean[slash_idx + 1 ..];
            const dest_file = try std.fmt.allocPrint(allocator, "images/{s}", .{clean});
            defer allocator.free(dest_file);

            if (main.app_dir.statFile(io, dest_file, .{})) |_| {
                // Already cached
            } else |_| {
                const tmdb_url = try std.fmt.allocPrint(allocator, "https://image.tmdb.org/t/p/{s}", .{tmdb_subpath});
                defer allocator.free(tmdb_url);

                if (tmdb_client.createClient(allocator, config.tmdb_proxy)) |*client_val| {
                    var client = client_val.*;
                    defer client.deinit();

                    if (client.get(tmdb_url, .{})) |response| {
                        var res = response;
                        defer res.deinit();
                        if (res.status.isSuccess() and res.body != null and res.body.?.len > 0) {
                            if (std.mem.lastIndexOfScalar(u8, dest_file, '/')) |last_slash| {
                                main.app_dir.createDirPath(io, dest_file[0..last_slash]) catch {};
                            }
                            utils.writeFileAtomic(main.app_dir, io, allocator, dest_file, res.body.?) catch {};
                        }
                    } else |_| {}
                } else |_| {}
            }
        }
    }

    var headers_buf: [2]std.http.Header = .{
        .{ .name = "content-type", .value = "application/json" },
        .{ .name = "cache-control", .value = "no-cache" },
    };
    request.respond("{\"success\":true}", .{ .extra_headers = &headers_buf, .status = .ok }) catch return;
}

test "WEB-07: handleApiImageCache requires POST and admin access" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    const cfg = config_mod.Config{ .port = 8000 };

    const send = struct {
        fn run(a: std.mem.Allocator, io_ctx: std.Io, c: *const config_mod.Config, admin: bool, raw: []const u8) ![]u8 {
            var in_reader = std.Io.Reader.fixed(raw);
            var out = std.Io.Writer.Allocating.init(a);
            errdefer out.deinit();
            var srv = std.http.Server.init(&in_reader, &out.writer);
            var req = try srv.receiveHead();
            try handleApiImageCache(&req, a, io_ctx, c, admin);
            return try out.toOwnedSlice();
        }
    }.run;

    // 1. GET -> 405 Method Not Allowed with Allow: POST
    {
        const resp = try send(allocator, io, &cfg, true, "GET /api/images/cache?path=/abc.jpg HTTP/1.1\r\nHost: localhost\r\n\r\n");
        defer allocator.free(resp);
        try std.testing.expect(std.mem.startsWith(u8, resp, "HTTP/1.1 405 Method Not Allowed\r\n"));
        try std.testing.expect(std.mem.indexOf(u8, resp, "allow: POST") != null);
    }

    // 2. POST non-admin -> 403 Forbidden
    {
        const resp = try send(allocator, io, &cfg, false, "POST /api/images/cache?path=/abc.jpg HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n");
        defer allocator.free(resp);
        try std.testing.expect(std.mem.startsWith(u8, resp, "HTTP/1.1 403 Forbidden\r\n"));
    }

    // 3. POST admin missing path -> 400 Bad Request
    {
        const resp = try send(allocator, io, &cfg, true, "POST /api/images/cache HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n");
        defer allocator.free(resp);
        try std.testing.expect(std.mem.startsWith(u8, resp, "HTTP/1.1 400 Bad Request\r\n"));
    }

    // 4. POST admin local thumb -> 200 OK (no TMDB fetch)
    {
        const resp = try send(allocator, io, &cfg, true, "POST /api/images/cache?path=local_m_42_v7.jpg HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n");
        defer allocator.free(resp);
        try std.testing.expect(std.mem.startsWith(u8, resp, "HTTP/1.1 200 OK\r\n"));
    }
}
