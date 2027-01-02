const std = @import("std");
const db_mod = @import("../../db/db.zig");
const session_mod = @import("../../db/session.zig");
const config_mod = @import("../../config.zig");
const security = @import("../security.zig");

const library_handler = @import("../handlers/library.zig");
const browse_handler = @import("../handlers/browse.zig");
const watch_handler = @import("../handlers/watch.zig");
const metadata_handler = @import("../handlers/metadata.zig");
const analytics_admin_handler = @import("../handlers/analytics_admin.zig");

pub fn route(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    io: std.Io,
    config: *const config_mod.Config,
    database: *db_mod.Database,
    session_info: session_mod.SessionInfo,
    auth_method: security.AuthMethod,
    resp_buf: *[8192]u8,
) !bool {
    const target = request.head.target;
    const method = request.head.method;

    if (!std.mem.startsWith(u8, target, "/api/") and !std.mem.startsWith(u8, target, "/libraries/add")) {
        return false;
    }

    if (std.mem.startsWith(u8, target, "/api/v1/admin/analytics") and method == .GET) {
        if (!session_info.is_admin) {
            try request.respond("403 Forbidden: Admin access required", .{ .status = .forbidden });
            return true;
        }
        analytics_admin_handler.handleApiAnalytics(request, allocator, database) catch |err| {
            std.debug.print("API Admin Analytics error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/libraries/add") and method == .POST) {
        if (!session_info.is_admin) {
            try request.respond("403 Forbidden: Admin access required", .{ .status = .forbidden });
            return true;
        }
        const expected_csrf: ?[security.CSRF_TOKEN_HEX_LEN]u8 = if (auth_method == .cookie) session_info.csrf_token else null;
        try library_handler.handleLibraryAdd(request, allocator, database, expected_csrf, resp_buf);
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/library/rescan") and method == .POST) {
        library_handler.handleLibraryRescan(request, allocator, io, database, session_info.is_admin, resp_buf) catch |err| {
            std.debug.print("API Library Rescan error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/library/rename") and method == .POST) {
        if (!session_info.is_admin) {
            try request.respond("403 Forbidden: Admin access required", .{ .status = .forbidden });
            return true;
        }
        library_handler.handleLibraryRename(request, allocator, database, session_info.is_admin, resp_buf) catch |err| {
            std.debug.print("API Library Rename error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/library/delete") and method == .POST) {
        if (!session_info.is_admin) {
            try request.respond("403 Forbidden: Admin access required", .{ .status = .forbidden });
            return true;
        }
        library_handler.handleLibraryDelete(request, allocator, database, session_info.is_admin, resp_buf) catch |err| {
            std.debug.print("API Library Delete error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/library/updates") and method == .GET) {
        library_handler.handleApiLibraryUpdates(request, allocator, database) catch |err| {
            std.debug.print("API Library Updates error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/browse")) {
        if (!session_info.is_admin) {
            try request.respond("403 Forbidden: Admin access required", .{ .status = .forbidden });
            return true;
        }
        browse_handler.handleApiBrowse(request, allocator, io) catch |err| {
            std.debug.print("API Browse error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/watch/event") and method == .POST) {
        watch_handler.handleApiWatchEvent(request, allocator, database, session_info.username, resp_buf) catch |err| {
            std.debug.print("API Watch Event error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/metadata/search") and method == .GET) {
        if (!session_info.is_admin) {
            try request.respond("403 Forbidden: Admin access required", .{ .status = .forbidden });
            return true;
        }
        metadata_handler.handleApiMetadataSearch(request, allocator, io, config) catch |err| {
            std.debug.print("API Metadata Search error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/metadata/link") and method == .POST) {
        if (!session_info.is_admin) {
            try request.respond("403 Forbidden: Admin access required", .{ .status = .forbidden });
            return true;
        }
        metadata_handler.handleApiMetadataLink(request, allocator, io, database, config, resp_buf) catch |err| {
            std.debug.print("API Metadata Link error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/metadata/auto-link") and method == .POST) {
        if (!session_info.is_admin) {
            try request.respond("403 Forbidden: Admin access required", .{ .status = .forbidden });
            return true;
        }
        metadata_handler.handleApiMetadataAutoLink(request, allocator, io, database, config, resp_buf) catch |err| {
            std.debug.print("API Metadata Auto Link error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/metadata/manual-link") and method == .POST) {
        if (!session_info.is_admin) {
            try request.respond("403 Forbidden: Admin access required", .{ .status = .forbidden });
            return true;
        }
        metadata_handler.handleApiMetadataManualLink(request, allocator, io, database, config, resp_buf) catch |err| {
            std.debug.print("API Metadata Manual Link error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/metadata/refetch-credits") and method == .POST) {
        if (!session_info.is_admin) {
            try request.respond("403 Forbidden: Admin access required", .{ .status = .forbidden });
            return true;
        }
        metadata_handler.handleApiMetadataRefetchCredits(request, allocator, io, database, config, resp_buf) catch |err| {
            std.debug.print("API Metadata Refetch Credits error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/metadata/sync-credits")) {
        metadata_handler.handleApiMetadataSyncCredits(request, allocator, database, session_info.is_admin) catch |err| {
            std.debug.print("API Metadata Sync Credits error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/metadata/person/refresh") and method == .POST) {
        if (!session_info.is_admin) {
            try request.respond("403 Forbidden: Admin access required", .{ .status = .forbidden });
            return true;
        }
        metadata_handler.handleApiPersonRefresh(request, allocator, io, database, config, resp_buf) catch |err| {
            std.debug.print("API Metadata Person Refresh error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    if (std.mem.startsWith(u8, target, "/api/images/cache")) {
        metadata_handler.handleApiImageCache(request, allocator, io, config, session_info.is_admin) catch |err| {
            std.debug.print("API Image Cache error: {}\n", .{err});
            try request.respond("Internal Server Error", .{ .status = .internal_server_error });
        };
        return true;
    }

    return false;
}
