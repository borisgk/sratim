const std = @import("std");
const db_mod = @import("../../../db/db.zig");
const metadata_mod = @import("../../../db/metadata.zig");
const config_mod = @import("../../../config.zig");
const security = @import("../../security.zig");
const utils = @import("../../utils.zig");
const common = @import("common.zig");

pub fn handleRawPlay(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    config: *const config_mod.Config,
    resp_buf: []u8,
    io: std.Io,
) !void {
    const allowed_origin = security.resolveAllowedCorsOrigin(request, config.allowed_origins);

    if (request.head.method == .OPTIONS) {
        var opt_headers = std.ArrayList(std.http.Header).empty;
        defer opt_headers.deinit(allocator);
        try opt_headers.append(allocator, .{ .name = "vary", .value = "Origin" });
        if (allowed_origin) |origin| {
            try opt_headers.append(allocator, .{ .name = "access-control-allow-origin", .value = origin });
            try opt_headers.append(allocator, .{ .name = "access-control-allow-methods", .value = "GET, OPTIONS, HEAD" });
            try opt_headers.append(allocator, .{ .name = "access-control-allow-headers", .value = "Range, Content-Type, Authorization" });
            try opt_headers.append(allocator, .{ .name = "access-control-max-age", .value = "86400" });
        }
        try request.respond("", .{
            .status = .no_content,
            .extra_headers = opt_headers.items,
        });
        return;
    }

    if (request.head.method != .GET and request.head.method != .HEAD) {
        try request.respond("Method not allowed", .{ .status = .method_not_allowed });
        return;
    }

    var res_media = (try common.resolveRequestMedia(request, allocator, database)) orelse return;
    defer res_media.deinit(allocator);

    const file_path = res_media.resolved_path;
    var file = std.Io.Dir.cwd().openFile(io, file_path, .{ .mode = .read_only }) catch {
        try request.respond("File not found on disk", .{ .status = .not_found });
        return;
    };
    defer file.close(io);

    const stat = file.stat(io) catch {
        try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        return;
    };
    const file_size = stat.size;

    const ext = std.fs.path.extension(file_path);
    var content_type: []const u8 = "video/mp4";
    if (std.ascii.eqlIgnoreCase(ext, ".mkv")) {
        content_type = "video/x-matroska";
    } else if (std.ascii.eqlIgnoreCase(ext, ".webm")) {
        content_type = "video/webm";
    } else if (std.ascii.eqlIgnoreCase(ext, ".avi")) {
        content_type = "video/x-msvideo";
    }

    if (file_size == 0) {
        var has_range = false;
        var headers_iter = request.iterateHeaders();
        while (headers_iter.next()) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, "range")) {
                has_range = true;
                break;
            }
        }
        if (has_range) {
            var r_headers = std.ArrayList(std.http.Header).empty;
            defer r_headers.deinit(allocator);
            try r_headers.append(allocator, .{ .name = "content-range", .value = "bytes */0" });
            try r_headers.append(allocator, .{ .name = "vary", .value = "Origin" });
            if (allowed_origin) |origin| {
                try r_headers.append(allocator, .{ .name = "access-control-allow-origin", .value = origin });
            }
            try request.respond("Requested Range Not Satisfiable", .{
                .status = .range_not_satisfiable,
                .extra_headers = r_headers.items,
            });
        } else {
            var r_headers = std.ArrayList(std.http.Header).empty;
            defer r_headers.deinit(allocator);
            try r_headers.append(allocator, .{ .name = "content-type", .value = content_type });
            try r_headers.append(allocator, .{ .name = "accept-ranges", .value = "bytes" });
            try r_headers.append(allocator, .{ .name = "vary", .value = "Origin" });
            if (allowed_origin) |origin| {
                try r_headers.append(allocator, .{ .name = "access-control-allow-origin", .value = origin });
            }
            try request.respond("", .{
                .status = .ok,
                .extra_headers = r_headers.items,
            });
        }
        return;
    }

    var range_start: u64 = 0;
    var range_end: u64 = file_size - 1;
    var is_partial = false;
    var invalid_range = false;

    var headers_iter = request.iterateHeaders();
    while (headers_iter.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "range")) {
            const prefix = "bytes=";
            if (std.mem.startsWith(u8, header.value, prefix)) {
                const range_str = std.mem.trim(u8, header.value[prefix.len..], " \t");
                if (std.mem.indexOfScalar(u8, range_str, ',') != null) {
                    // Multi-range not supported: serve full file cleanly with 200 OK
                    break;
                }
                const dash_idx = std.mem.indexOfScalar(u8, range_str, '-') orelse {
                    invalid_range = true;
                    break;
                };
                const start_str = range_str[0..dash_idx];
                const end_str = range_str[dash_idx + 1 ..];

                if (start_str.len == 0 and end_str.len == 0) {
                    invalid_range = true;
                    break;
                } else if (start_str.len > 0) {
                    range_start = std.fmt.parseInt(u64, start_str, 10) catch {
                        invalid_range = true;
                        break;
                    };
                    if (end_str.len > 0) {
                        range_end = std.fmt.parseInt(u64, end_str, 10) catch {
                            invalid_range = true;
                            break;
                        };
                    }
                    if (range_end >= file_size) {
                        range_end = file_size - 1;
                    }
                    is_partial = true;
                } else {
                    const suffix_len = std.fmt.parseInt(u64, end_str, 10) catch {
                        invalid_range = true;
                        break;
                    };
                    if (suffix_len == 0) {
                        invalid_range = true;
                        break;
                    }
                    range_start = if (suffix_len > file_size) 0 else file_size - suffix_len;
                    range_end = file_size - 1;
                    is_partial = true;
                }
                break;
            }
        }
    }

    if (invalid_range or range_start > range_end or range_start >= file_size) {
        const cr = try std.fmt.allocPrint(allocator, "bytes */{d}", .{file_size});
        defer allocator.free(cr);
        var r_headers = std.ArrayList(std.http.Header).empty;
        defer r_headers.deinit(allocator);
        try r_headers.append(allocator, .{ .name = "content-range", .value = cr });
        try r_headers.append(allocator, .{ .name = "vary", .value = "Origin" });
        if (allowed_origin) |origin| {
            try r_headers.append(allocator, .{ .name = "access-control-allow-origin", .value = origin });
        }
        try request.respond("Requested Range Not Satisfiable", .{
            .status = .range_not_satisfiable,
            .extra_headers = r_headers.items,
        });
        return;
    }

    const chunk_size = range_end - range_start + 1;

    const content_range = try std.fmt.allocPrint(allocator, "bytes {d}-{d}/{d}", .{ range_start, range_end, file_size });
    defer allocator.free(content_range);

    var extra_headers = std.ArrayList(std.http.Header).empty;
    defer extra_headers.deinit(allocator);

    try extra_headers.append(allocator, .{ .name = "content-type", .value = content_type });
    try extra_headers.append(allocator, .{ .name = "accept-ranges", .value = "bytes" });
    try extra_headers.append(allocator, .{ .name = "vary", .value = "Origin" });
    if (allowed_origin) |origin| {
        try extra_headers.append(allocator, .{ .name = "access-control-allow-origin", .value = origin });
    }

    if (is_partial) {
        try extra_headers.append(allocator, .{ .name = "content-range", .value = content_range });
    }

    var resp = try request.respondStreaming(resp_buf, .{
        .content_length = chunk_size,
        .respond_options = .{
            .status = if (is_partial) .partial_content else .ok,
            .extra_headers = extra_headers.items,
        },
    });

    if (request.head.method == .HEAD) {
        try resp.http_protocol_output.flush();
        return;
    }

    var remaining = chunk_size;
    var current_offset = range_start;
    var buffer: [32768]u8 = undefined;
    while (remaining > 0) {
        const to_read = @min(remaining, buffer.len);
        const bytes_read = file.readPositionalAll(io, buffer[0..to_read], current_offset) catch return error.FileReadFailed;
        if (bytes_read == 0) return error.UnexpectedEof;

        try resp.writer.writeAll(buffer[0..bytes_read]);
        remaining -= bytes_read;
        current_offset += bytes_read;
    }

    try resp.end();
}

fn countHeaderOccurrences(headers: []const u8, needle: []const u8) usize {
    var count: usize = 0;
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, headers, pos, needle)) |idx| {
        count += 1;
        pos = idx + needle.len;
    }
    return count;
}

fn runRawPlayRequest(
    allocator: std.mem.Allocator,
    io: std.Io,
    database: *db_mod.Database,
    config: *const config_mod.Config,
    raw_http_request: []const u8,
) ![]u8 {
    var in_reader = std.Io.Reader.fixed(raw_http_request);
    var out_writer = std.Io.Writer.Allocating.init(allocator);
    errdefer out_writer.deinit();

    var http_server = std.http.Server.init(&in_reader, &out_writer.writer);
    var req = try http_server.receiveHead();

    var resp_buf: [4096]u8 = undefined;
    try handleRawPlay(&req, allocator, database, config, &resp_buf, io);

    return try out_writer.toOwnedSlice();
}

test "handleRawPlay emits single content-length without chunked encoding for GET, Range, HEAD, and empty files" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const test_dir = "tmp/test_raw_play";
    try std.Io.Dir.cwd().createDirPath(io, test_dir);
    defer std.Io.Dir.cwd().deleteTree(io, test_dir) catch {};

    const payload = "0123456789";
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = test_dir ++ "/sample.mp4", .data = payload });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = test_dir ++ "/empty.mp4", .data = "" });

    var storage = db_mod.engine.SratimStorage.init(
        allocator,
        io,
        test_dir ++ "/sratim.json",
        test_dir ++ "/sratim.wal",
        test_dir ++ "/persons",
    );
    defer storage.deinit();

    const lib = try storage.addLibrary("Test Movies", test_dir, .Movies);
    const movie_id = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = lib.id,
        .file_path = "sample.mp4",
        .clean_name = "sample",
        .file_size = payload.len,
    });
    const empty_id = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = lib.id,
        .file_path = "empty.mp4",
        .clean_name = "empty",
        .file_size = 0,
    });

    var database = db_mod.Database{ .catalog = &storage, .logs = null };
    const cfg = config_mod.Config{ .port = 8000 };

    // 1. GET full file -> 200 OK, single content-length: 10, no transfer-encoding, raw body
    {
        const req_str = try std.fmt.allocPrint(allocator, "GET /api/v1/play?id={d} HTTP/1.1\r\nHost: localhost\r\n\r\n", .{movie_id});
        defer allocator.free(req_str);
        const resp = try runRawPlayRequest(allocator, io, &database, &cfg, req_str);
        defer allocator.free(resp);

        const sep = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse return error.MissingHeaderSeparator;
        const head = resp[0..sep];
        const body = resp[sep + 4 ..];

        try std.testing.expect(std.mem.startsWith(u8, head, "HTTP/1.1 200 OK\r\n"));
        try std.testing.expectEqual(@as(usize, 1), countHeaderOccurrences(head, "content-length:"));
        try std.testing.expect(std.mem.indexOf(u8, head, "content-length: 10\r\n") != null or std.mem.endsWith(u8, head, "content-length: 10"));
        try std.testing.expectEqual(@as(usize, 0), countHeaderOccurrences(head, "transfer-encoding:"));
        try std.testing.expectEqualStrings(payload, body);
    }

    // 2. GET Range -> 206 Partial Content, single content-length: 4, no transfer-encoding, exact 4 raw bytes
    {
        const req_str = try std.fmt.allocPrint(allocator, "GET /api/v1/play?id={d} HTTP/1.1\r\nHost: localhost\r\nRange: bytes=2-5\r\n\r\n", .{movie_id});
        defer allocator.free(req_str);
        const resp = try runRawPlayRequest(allocator, io, &database, &cfg, req_str);
        defer allocator.free(resp);

        const sep = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse return error.MissingHeaderSeparator;
        const head = resp[0..sep];
        const body = resp[sep + 4 ..];

        try std.testing.expect(std.mem.startsWith(u8, head, "HTTP/1.1 206 Partial Content\r\n"));
        try std.testing.expectEqual(@as(usize, 1), countHeaderOccurrences(head, "content-length:"));
        try std.testing.expect(std.mem.indexOf(u8, head, "content-length: 4") != null);
        try std.testing.expect(std.mem.indexOf(u8, head, "content-range: bytes 2-5/10") != null);
        try std.testing.expectEqual(@as(usize, 0), countHeaderOccurrences(head, "transfer-encoding:"));
        try std.testing.expectEqualStrings("2345", body);
    }

    // 3. HEAD full file -> 200 OK, single content-length: 10, no transfer-encoding, empty body
    {
        const req_str = try std.fmt.allocPrint(allocator, "HEAD /api/v1/play?id={d} HTTP/1.1\r\nHost: localhost\r\n\r\n", .{movie_id});
        defer allocator.free(req_str);
        const resp = try runRawPlayRequest(allocator, io, &database, &cfg, req_str);
        defer allocator.free(resp);

        const sep = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse return error.MissingHeaderSeparator;
        const head = resp[0..sep];
        const body = resp[sep + 4 ..];

        try std.testing.expect(std.mem.startsWith(u8, head, "HTTP/1.1 200 OK\r\n"));
        try std.testing.expectEqual(@as(usize, 1), countHeaderOccurrences(head, "content-length:"));
        try std.testing.expect(std.mem.indexOf(u8, head, "content-length: 10") != null);
        try std.testing.expectEqual(@as(usize, 0), countHeaderOccurrences(head, "transfer-encoding:"));
        try std.testing.expectEqualStrings("", body);
    }

    // 4. HEAD Range -> 206 Partial Content, single content-length: 4, no transfer-encoding, empty body
    {
        const req_str = try std.fmt.allocPrint(allocator, "HEAD /api/v1/play?id={d} HTTP/1.1\r\nHost: localhost\r\nRange: bytes=2-5\r\n\r\n", .{movie_id});
        defer allocator.free(req_str);
        const resp = try runRawPlayRequest(allocator, io, &database, &cfg, req_str);
        defer allocator.free(resp);

        const sep = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse return error.MissingHeaderSeparator;
        const head = resp[0..sep];
        const body = resp[sep + 4 ..];

        try std.testing.expect(std.mem.startsWith(u8, head, "HTTP/1.1 206 Partial Content\r\n"));
        try std.testing.expectEqual(@as(usize, 1), countHeaderOccurrences(head, "content-length:"));
        try std.testing.expect(std.mem.indexOf(u8, head, "content-length: 4") != null);
        try std.testing.expectEqual(@as(usize, 0), countHeaderOccurrences(head, "transfer-encoding:"));
        try std.testing.expectEqualStrings("", body);
    }

    // 5. GET 0-byte file -> 200 OK, single content-length: 0, no transfer-encoding, empty body
    {
        const req_str = try std.fmt.allocPrint(allocator, "GET /api/v1/play?id={d} HTTP/1.1\r\nHost: localhost\r\n\r\n", .{empty_id});
        defer allocator.free(req_str);
        const resp = try runRawPlayRequest(allocator, io, &database, &cfg, req_str);
        defer allocator.free(resp);

        const sep = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse return error.MissingHeaderSeparator;
        const head = resp[0..sep];
        const body = resp[sep + 4 ..];

        try std.testing.expect(std.mem.startsWith(u8, head, "HTTP/1.1 200 OK\r\n"));
        try std.testing.expectEqual(@as(usize, 1), countHeaderOccurrences(head, "content-length:"));
        try std.testing.expect(std.mem.indexOf(u8, head, "content-length: 0") != null);
        try std.testing.expectEqual(@as(usize, 0), countHeaderOccurrences(head, "transfer-encoding:"));
        try std.testing.expectEqualStrings("", body);
    }
}

test "WEB-01: handleRawPlay enforces allowed_origins CORS allowlist with Vary: Origin" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const test_dir = "tmp/test_raw_play_cors";
    try std.Io.Dir.cwd().createDirPath(io, test_dir);
    defer std.Io.Dir.cwd().deleteTree(io, test_dir) catch {};

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = test_dir ++ "/sample.mp4", .data = "abcd" });

    var storage = db_mod.engine.SratimStorage.init(
        allocator,
        io,
        test_dir ++ "/sratim.json",
        test_dir ++ "/sratim.wal",
        test_dir ++ "/persons",
    );
    defer storage.deinit();

    const lib = try storage.addLibrary("Test Movies", test_dir, .Movies);
    const movie_id = try storage.addOrUpdateMovie(.{
        .id = 0,
        .library_id = lib.id,
        .file_path = "sample.mp4",
        .clean_name = "sample",
        .file_size = 4,
    });
    var database = db_mod.Database{ .catalog = &storage, .logs = null };
    const cfg = config_mod.Config{ .port = 8000, .allowed_origins = &.{"https://cast.example.com"} };

    // 1. No Origin -> Vary: Origin, no Access-Control-Allow-Origin
    for ([_][]const u8{ "OPTIONS", "GET" }) |verb| {
        const req_str = try std.fmt.allocPrint(allocator, "{s} /api/v1/play?id={d} HTTP/1.1\r\nHost: sratim.local\r\n\r\n", .{ verb, movie_id });
        defer allocator.free(req_str);
        const resp = try runRawPlayRequest(allocator, io, &database, &cfg, req_str);
        defer allocator.free(resp);
        const sep = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse return error.MissingHeaderSeparator;
        const head = resp[0..sep];
        try std.testing.expect(std.mem.indexOf(u8, head, "vary: Origin") != null);
        try std.testing.expect(std.mem.indexOf(u8, head, "access-control-allow-origin:") == null);
    }

    // 2. Unlisted Origin -> Vary: Origin, no Access-Control-Allow-Origin
    for ([_][]const u8{ "OPTIONS", "GET" }) |verb| {
        const req_str = try std.fmt.allocPrint(allocator, "{s} /api/v1/play?id={d} HTTP/1.1\r\nHost: sratim.local\r\nOrigin: https://evil.example\r\n\r\n", .{ verb, movie_id });
        defer allocator.free(req_str);
        const resp = try runRawPlayRequest(allocator, io, &database, &cfg, req_str);
        defer allocator.free(resp);
        const sep = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse return error.MissingHeaderSeparator;
        const head = resp[0..sep];
        try std.testing.expect(std.mem.indexOf(u8, head, "vary: Origin") != null);
        try std.testing.expect(std.mem.indexOf(u8, head, "access-control-allow-origin:") == null);
    }

    // 3. Allowlisted Origin -> echoed Access-Control-Allow-Origin + Vary: Origin
    for ([_][]const u8{ "OPTIONS", "GET" }) |verb| {
        const req_str = try std.fmt.allocPrint(allocator, "{s} /api/v1/play?id={d} HTTP/1.1\r\nHost: sratim.local\r\nOrigin: https://cast.example.com\r\n\r\n", .{ verb, movie_id });
        defer allocator.free(req_str);
        const resp = try runRawPlayRequest(allocator, io, &database, &cfg, req_str);
        defer allocator.free(resp);
        const sep = std.mem.indexOf(u8, resp, "\r\n\r\n") orelse return error.MissingHeaderSeparator;
        const head = resp[0..sep];
        try std.testing.expect(std.mem.indexOf(u8, head, "vary: Origin") != null);
        try std.testing.expect(std.mem.indexOf(u8, head, "access-control-allow-origin: https://cast.example.com") != null);
    }
}
