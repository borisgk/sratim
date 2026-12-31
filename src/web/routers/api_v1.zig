const std = @import("std");
const db_mod = @import("../../db/db.zig");
const session_mod = @import("../../db/session.zig");
const config_mod = @import("../../config.zig");
const security = @import("../security.zig");

pub const auth = @import("../handlers/api_v1/auth.zig");
pub const library = @import("../handlers/api_v1/library.zig");
pub const media = @import("../handlers/api_v1/media.zig");

// Re-export handlers for backward compatibility
pub const handleLogin = auth.handleLogin;
pub const handleGetLibraries = library.handleGetLibraries;
pub const handleGetLibraryItems = library.handleGetLibraryItems;
pub const handleRenameLibrary = library.handleRenameLibrary;
pub const handleDeleteLibrary = library.handleDeleteLibrary;
pub const handleGetMovie = media.handleGetMovie;
pub const handleGetShow = media.handleGetShow;
pub const handleGetEpisode = media.handleGetEpisode;
pub const handleGetPlaybackToken = media.handleGetPlaybackToken;
pub const handleGetRecentlyWatched = media.handleGetRecentlyWatched;

/// Central router for /api/v1/* endpoints.
pub fn route(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    io: std.Io,
    config: *const config_mod.Config,
    database: *db_mod.Database,
    rate_limiter: *security.LoginRateLimiter,
    playback_secret: *const [security.PLAYBACK_SECRET_HEX_LEN]u8,
    peer_ip: []const u8,
    session_info: session_mod.SessionInfo,
    body_buf: *[8192]u8,
) !bool {
    const target = request.head.target;

    if (!std.mem.startsWith(u8, target, "/api/v1/")) {
        return false;
    }

    // Public route: login
    if (std.mem.eql(u8, target, "/api/v1/login")) {
        try auth.handleLogin(request, allocator, database, config, peer_ip, rate_limiter, body_buf, io);
        return true;
    }

    if (std.mem.eql(u8, target, "/api/v1/library/rename") or std.mem.eql(u8, target, "/api/v1/libraries/rename")) {
        try library.handleRenameLibrary(request, allocator, database, session_info.is_admin, body_buf);
        return true;
    } else if (std.mem.eql(u8, target, "/api/v1/library/delete") or std.mem.eql(u8, target, "/api/v1/libraries/delete")) {
        try library.handleDeleteLibrary(request, allocator, database, session_info.is_admin, body_buf);
        return true;
    } else if (std.mem.eql(u8, target, "/api/v1/libraries")) {
        try library.handleGetLibraries(request, allocator, database);
        return true;
    } else if (std.mem.startsWith(u8, target, "/api/v1/library?")) {
        try library.handleGetLibraryItems(request, allocator, database);
        return true;
    } else if (std.mem.startsWith(u8, target, "/api/v1/movie?")) {
        try media.handleGetMovie(request, allocator, database, config, playback_secret, io, session_info);
        return true;
    } else if (std.mem.startsWith(u8, target, "/api/v1/show?")) {
        try media.handleGetShow(request, allocator, database, config, io, session_info);
        return true;
    } else if (std.mem.eql(u8, target, "/api/v1/episode") or std.mem.startsWith(u8, target, "/api/v1/episode?")) {
        try media.handleGetEpisode(request, allocator, database, config, playback_secret, io, session_info);
        return true;
    } else if (std.mem.startsWith(u8, target, "/api/v1/playback-token?")) {
        try media.handleGetPlaybackToken(request, allocator, database, playback_secret, io);
        return true;
    } else if (std.mem.eql(u8, target, "/api/v1/recently-watched") or std.mem.startsWith(u8, target, "/api/v1/recently-watched?")) {
        try media.handleGetRecentlyWatched(request, allocator, database, session_info);
        return true;
    }

    return false;
}
