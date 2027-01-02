const std = @import("std");
const client_mod = @import("client.zig");
const main = @import("../../main.zig");
const web_utils = @import("../../web/utils.zig");

/// Validates a TMDb image path of the form "/<filename>" using the strict allowlist (MED-01).
pub fn isValidTmdbImagePath(path: []const u8) bool {
    if (path.len < 2 or path[0] != '/') return false;
    return web_utils.isValidTmdbFilename(path[1..]);
}

fn downloadAndSaveImage(
    allocator: std.mem.Allocator,
    io: std.Io,
    client: anytype,
    url: []const u8,
    dest: []const u8,
    label: []const u8,
) void {
    if (client.get(url, .{})) |response| {
        var res = response;
        defer res.deinit();
        if (res.status.isSuccess()) {
            if (res.body) |body| {
                if (body.len > 0) {
                    web_utils.writeFileAtomic(main.app_dir, io, allocator, dest, body) catch |err| {
                        std.debug.print("Failed to save {s}: {}\n", .{ label, err });
                    };
                }
            }
        } else {
            std.debug.print("TMDB {s} returned HTTP {d}\n", .{ label, res.status.code });
        }
    } else |err| {
        std.debug.print("Failed to download {s}: {}\n", .{ label, err });
    }
}

pub fn downloadImages(allocator: std.mem.Allocator, io: std.Io, poster_path: ?[]const u8, backdrop_path: ?[]const u8, proxy_url: ?[]const u8) !void {
    main.app_dir.createDirPath(io, "images") catch |err| std.debug.print("Dir create err: {}\n", .{err});
    main.app_dir.createDirPath(io, "images/posters") catch |err| std.debug.print("Dir create err: {}\n", .{err});
    main.app_dir.createDirPath(io, "images/posters/original") catch |err| std.debug.print("Dir create err: {}\n", .{err});
    main.app_dir.createDirPath(io, "images/posters/w500") catch |err| std.debug.print("Dir create err: {}\n", .{err});
    main.app_dir.createDirPath(io, "images/posters/w185") catch |err| std.debug.print("Dir create err: {}\n", .{err});
    main.app_dir.createDirPath(io, "images/backdrops") catch |err| std.debug.print("Dir create err: {}\n", .{err});
    main.app_dir.createDirPath(io, "images/backdrops/original") catch |err| std.debug.print("Dir create err: {}\n", .{err});

    var client = try client_mod.createClient(allocator, proxy_url);
    defer client.deinit();

    if (poster_path) |poster| {
        if (!isValidTmdbImagePath(poster)) return error.InvalidImagePath;

        const poster_w185_url = try std.fmt.allocPrint(allocator, "https://image.tmdb.org/t/p/w185{s}", .{poster});
        defer allocator.free(poster_w185_url);
        const dest_w185 = try std.fmt.allocPrint(allocator, "images/posters/w185{s}", .{poster});
        defer allocator.free(dest_w185);
        downloadAndSaveImage(allocator, io, &client, poster_w185_url, dest_w185, "poster_w185");

        const poster_w500_url = try std.fmt.allocPrint(allocator, "https://image.tmdb.org/t/p/w500{s}", .{poster});
        defer allocator.free(poster_w500_url);
        const dest_w500 = try std.fmt.allocPrint(allocator, "images/posters/w500{s}", .{poster});
        defer allocator.free(dest_w500);
        downloadAndSaveImage(allocator, io, &client, poster_w500_url, dest_w500, "poster_w500");

        const poster_original_url = try std.fmt.allocPrint(allocator, "https://image.tmdb.org/t/p/original{s}", .{poster});
        defer allocator.free(poster_original_url);
        const dest_orig = try std.fmt.allocPrint(allocator, "images/posters/original{s}", .{poster});
        defer allocator.free(dest_orig);
        downloadAndSaveImage(allocator, io, &client, poster_original_url, dest_orig, "poster_original");
    }

    if (backdrop_path) |backdrop| {
        if (!isValidTmdbImagePath(backdrop)) return error.InvalidImagePath;

        const backdrop_original_url = try std.fmt.allocPrint(allocator, "https://image.tmdb.org/t/p/original{s}", .{backdrop});
        defer allocator.free(backdrop_original_url);
        const dest_bd = try std.fmt.allocPrint(allocator, "images/backdrops/original{s}", .{backdrop});
        defer allocator.free(dest_bd);
        downloadAndSaveImage(allocator, io, &client, backdrop_original_url, dest_bd, "backdrop_original");
    }
}

pub fn downloadProfileImage(allocator: std.mem.Allocator, io: std.Io, profile_path: []const u8, proxy_url: ?[]const u8) !void {
    if (!isValidTmdbImagePath(profile_path)) return error.InvalidImagePath;

    main.app_dir.createDirPath(io, "images") catch |err| std.debug.print("Dir create err: {}\n", .{err});
    main.app_dir.createDirPath(io, "images/profiles") catch |err| std.debug.print("Dir create err: {}\n", .{err});
    main.app_dir.createDirPath(io, "images/profiles/w185") catch |err| std.debug.print("Dir create err: {}\n", .{err});

    const dest = try std.fmt.allocPrint(allocator, "images/profiles/w185{s}", .{profile_path});
    defer allocator.free(dest);

    // Skip if already cached and non-empty
    if (main.app_dir.statFile(io, dest, .{})) |st| {
        if (st.size > 0) return;
    } else |_| {}

    var client = try client_mod.createClient(allocator, proxy_url);
    defer client.deinit();

    const profile_url = try std.fmt.allocPrint(allocator, "https://image.tmdb.org/t/p/w185{s}", .{profile_path});
    defer allocator.free(profile_url);

    downloadAndSaveImage(allocator, io, &client, profile_url, dest, "profile image");
}

pub fn downloadStillImage(allocator: std.mem.Allocator, io: std.Io, still_path: []const u8, proxy_url: ?[]const u8) !void {
    if (!isValidTmdbImagePath(still_path)) return error.InvalidImagePath;

    main.app_dir.createDirPath(io, "images") catch |err| std.debug.print("Dir create err: {}\n", .{err});
    main.app_dir.createDirPath(io, "images/stills") catch |err| std.debug.print("Dir create err: {}\n", .{err});
    main.app_dir.createDirPath(io, "images/stills/w300") catch |err| std.debug.print("Dir create err: {}\n", .{err});

    const dest = try std.fmt.allocPrint(allocator, "images/stills/w300{s}", .{still_path});
    defer allocator.free(dest);

    // Skip if already cached and non-empty
    if (main.app_dir.statFile(io, dest, .{})) |st| {
        if (st.size > 0) return;
    } else |_| {}

    var client = try client_mod.createClient(allocator, proxy_url);
    defer client.deinit();

    const still_url = try std.fmt.allocPrint(allocator, "https://image.tmdb.org/t/p/w300{s}", .{still_path});
    defer allocator.free(still_url);

    downloadAndSaveImage(allocator, io, &client, still_url, dest, "still_w300");
}
