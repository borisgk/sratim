const std = @import("std");
const db_mod = @import("../../../db/db.zig");
const metadata_mod = @import("../../../db/metadata.zig");
const subtitles_mod = @import("../../../media/subtitles.zig");
const config_mod = @import("../../../config.zig");
const main = @import("../../../main.zig");
const security = @import("../../security.zig");
const utils = @import("../../utils.zig");
const common = @import("common.zig");

fn DualWriter(comptime W1: type, comptime W2: type) type {
    return struct {
        w1: W1,
        w2: W2,

        pub const Error = anyerror;

        pub fn writeAll(self: *@This(), bytes: []const u8) !void {
            try self.w1.writeAll(bytes);
            try self.w2.writeAll(bytes);
        }

        pub fn print(self: *@This(), comptime format: []const u8, args: anytype) !void {
            var buf: [4096]u8 = undefined;
            const formatted = try std.fmt.bufPrint(&buf, format, args);
            try self.writeAll(formatted);
        }
    };
}

/// Handles the subtitle endpoint (/subtitles).
pub fn handleSubtitles(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    config: *const config_mod.Config,
    io: std.Io,
) !void {
    const allowed_origin = security.resolveAllowedCorsOrigin(request, config.allowed_origins);

    if (request.head.method == .OPTIONS) {
        var opt_headers = std.ArrayList(std.http.Header).empty;
        defer opt_headers.deinit(allocator);
        try opt_headers.append(allocator, .{ .name = "vary", .value = "Origin" });
        if (allowed_origin) |origin| {
            try opt_headers.append(allocator, .{ .name = "access-control-allow-origin", .value = origin });
            try opt_headers.append(allocator, .{ .name = "access-control-allow-methods", .value = "GET, OPTIONS" });
            try opt_headers.append(allocator, .{ .name = "access-control-allow-headers", .value = "Content-Type, Authorization" });
            try opt_headers.append(allocator, .{ .name = "access-control-max-age", .value = "86400" });
        }
        try request.respond("", .{
            .status = .no_content,
            .extra_headers = opt_headers.items,
        });
        return;
    }

    const target = request.head.target;
    const movie_id = utils.parseQueryInt(i64, target, "id");
    const episode_id = utils.parseQueryInt(i64, target, "episode_id");
    const track_idx = utils.parseQueryInt(usize, target, "track");
    const start_offset = utils.parseQueryFloat(target, "start") orelse utils.parseQueryFloat(target, "offset") orelse 0.0;

    if (track_idx == null) {
        try request.respond("Missing parameters", .{ .status = .bad_request });
        return;
    }

    var res_media = (try common.resolveRequestMedia(request, allocator, database)) orelse return;
    defer res_media.deinit(allocator);

    // Ensure cache directory exists under app_dir
    main.app_dir.createDirPath(io, ".sratim/cache/subs") catch {};

    const cache_filename = if (movie_id != null)
        try std.fmt.allocPrint(allocator, ".sratim/cache/subs/m_{d}_{d}.vtt", .{ movie_id.?, track_idx.? })
    else
        try std.fmt.allocPrint(allocator, ".sratim/cache/subs/e_{d}_{d}.vtt", .{ episode_id.?, track_idx.? });
    defer allocator.free(cache_filename);

    if (start_offset == 0.0) {
        const cached_vtt = main.app_dir.readFileAlloc(io, cache_filename, allocator, std.Io.Limit.limited(10 * 1024 * 1024)) catch null;
        if (cached_vtt) |vtt_data| {
            defer allocator.free(vtt_data);
            if (vtt_data.len > 0) {
                var cached_headers = std.ArrayList(std.http.Header).empty;
                defer cached_headers.deinit(allocator);
                try cached_headers.append(allocator, .{ .name = "content-type", .value = "text/vtt; charset=utf-8" });
                try cached_headers.append(allocator, .{ .name = "vary", .value = "Origin" });
                if (allowed_origin) |origin| {
                    try cached_headers.append(allocator, .{ .name = "access-control-allow-origin", .value = origin });
                }
                try cached_headers.append(allocator, .{ .name = "cache-control", .value = "private, max-age=86400" });
                try request.respond(vtt_data, .{
                    .status = .ok,
                    .extra_headers = cached_headers.items,
                });
                return;
            }
        }
    }

    const c_full_path = try allocator.dupeSentinel(u8, res_media.resolved_path, 0);
    defer allocator.free(c_full_path);

    const resp_buf = try allocator.alloc(u8, 8192);
    defer allocator.free(resp_buf);

    var sub_headers = std.ArrayList(std.http.Header).empty;
    defer sub_headers.deinit(allocator);
    try sub_headers.append(allocator, .{ .name = "content-type", .value = "text/vtt; charset=utf-8" });
    try sub_headers.append(allocator, .{ .name = "vary", .value = "Origin" });
    if (allowed_origin) |origin| {
        try sub_headers.append(allocator, .{ .name = "access-control-allow-origin", .value = origin });
    }
    try sub_headers.appendSlice(allocator, &.{
        .{ .name = "x-accel-buffering", .value = "no" },
        .{ .name = "cache-control", .value = "private, max-age=86400" },
    });

    var resp = try request.respondStreaming(resp_buf, .{
        .respond_options = .{
            .status = .ok,
            .extra_headers = sub_headers.items,
        },
    });

    var vtt_allocating = std.Io.Writer.Allocating.init(allocator);
    defer vtt_allocating.deinit();

    var dual_writer = DualWriter(@TypeOf(&resp.writer), @TypeOf(&vtt_allocating.writer)){
        .w1 = &resp.writer,
        .w2 = &vtt_allocating.writer,
    };

    var success = true;
    subtitles_mod.extractSubtitlesVtt(allocator, io, &dual_writer, c_full_path, track_idx.?, start_offset, config.media_engine.subtitles) catch |err| {
        if (err != error.WriteFailed and err != error.BrokenPipe and err != error.ConnectionResetByPeer and err != error.NotOpenForWriting) {
            std.debug.print("Subtitle extraction error: {}\n", .{err});
        }
        success = false;
    };

    resp.end() catch {};

    if (success) {
        const vtt_bytes = vtt_allocating.written();
        if (vtt_bytes.len > 0 and start_offset == 0.0) {
            utils.writeFileAtomic(main.app_dir, io, allocator, cache_filename, vtt_bytes) catch {};
        }
    }
}
