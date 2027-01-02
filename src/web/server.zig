const std = @import("std");
const catalog_index = @import("catalog/index.zig");
const catalog_library = @import("catalog/library.zig");
const catalog_details = @import("catalog/details.zig");
const db_mod = @import("../db/db.zig");
const session_mod = @import("../db/session.zig");
const config_mod = @import("../config.zig");
const security = @import("security.zig");

const auth_handler = @import("handlers/auth.zig");
const static_handler = @import("handlers/static.zig");
const player_html = @import("handlers/player/html.zig");
const player_stream = @import("handlers/player/stream.zig");
const player_subtitles = @import("handlers/player/subtitles.zig");
const player_raw = @import("handlers/player/raw.zig");

const admin_router = @import("routers/admin.zig");
const api_router = @import("routers/api.zig");
const catalog_router = @import("routers/catalog.zig");
const api_v1_router = @import("routers/api_v1.zig");
const utils = @import("utils.zig");

/// Authorizes requests to `/stream?`, `/subtitles?`, and `/api/v1/play?` (WEB-01 Phase C).
/// When `?token=` is explicitly supplied, it MUST be valid for the requested media scope/ID
/// (no session fallback, so clients reliably receive 401 and refresh expired play tokens).
/// Otherwise requires a valid `Authorization: Bearer` or `Cookie: session=` session.
pub fn authorizePlaybackRequest(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    io: std.Io,
    database: *db_mod.Database,
    playback_secret: *const [security.PLAYBACK_SECRET_HEX_LEN]u8,
) bool {
    const target = request.head.target;
    if (utils.parseQueryString(allocator, target, "token")) |token| {
        defer allocator.free(token);

        const movie_id = utils.parseQueryInt(i64, target, "id");
        const episode_id = utils.parseQueryInt(i64, target, "episode_id");
        const now = std.Io.Timestamp.now(io, .real).toSeconds();

        if (movie_id) |mid| {
            return security.verifyPlaybackToken(playback_secret, token, .movie, mid, now);
        }
        if (episode_id) |eid| {
            return security.verifyPlaybackToken(playback_secret, token, .episode, eid, now);
        }
        return false;
    }

    const session_token = auth_handler.extractBearerToken(request) orelse auth_handler.extractCookieToken(request) orelse return false;
    if (session_mod.getSession(database, allocator, session_token) catch null) |si| {
        allocator.free(si.username);
        return true;
    }
    return false;
}

/// Handles an incoming HTTP connection from a client.
/// This function runs inside an isolated OS thread spawned specifically for this connection.
/// It parses headers, routes endpoints, and serves content synchronously.
pub fn handleConnection(
    stream: std.Io.net.Stream,
    io: std.Io,
    config: *const config_mod.Config,
    database: *db_mod.Database,
    rate_limiter: *security.LoginRateLimiter,
    playback_secret: *const [security.PLAYBACK_SECRET_HEX_LEN]u8,
) void {
    defer stream.socket.close(io);

    // Enable TCP Keep-Alive to prevent NAT routers and reverse proxies (e.g. Caddy) from dropping idle connections.
    // Note: Do NOT set SO_RCVTIMEO here — Zig 0.17.1's std.Io.Threaded.netReadPosix treats EAGAIN from
    // SO_RCVTIMEO expiration as an unexpected programmer bug and panics in Debug builds.
    if (@import("builtin").os.tag != .windows) {
        std.posix.setsockopt(stream.socket.handle, std.posix.SOL.SOCKET, std.posix.SO.KEEPALIVE, &std.mem.toBytes(@as(c_int, 1))) catch {};
    }

    var peer_ip_buf: [64]u8 = undefined;
    const peer_ip = security.formatPeerIp(stream.socket.address, &peer_ip_buf);

    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    var buf: [8192]u8 = undefined;
    var out_buf: [8192]u8 = undefined;
    var resp_buf: [8192]u8 = undefined;
    var in = stream.reader(io, &buf);
    var out = stream.writer(io, &out_buf);

    var httpserver = std.http.Server.init(&in.interface, &out.interface);

    while (true) {
        _ = arena.reset(.retain_capacity);
        var request = httpserver.receiveHead() catch |err| {
            if (err == error.HttpConnectionClosing or err == error.ConnectionResetByPeer) return;
            return;
        };

        const target = request.head.target;
        const method = request.head.method;

        // --- Public routes (no auth required) ---

        // Route: API v1 Login
        if (std.mem.eql(u8, target, "/api/v1/login")) {
            var body_buf: [8192]u8 = undefined;
            api_v1_router.handleLogin(&request, allocator, database, config, peer_ip, rate_limiter, &body_buf, io) catch return;
            continue;
        }

        // Route: Login Page
        if (std.mem.startsWith(u8, target, "/login")) {
            if (method == .POST) {
                var body_buf: [8192]u8 = undefined;
                auth_handler.handleLoginPost(&request, allocator, database, config, peer_ip, rate_limiter, &body_buf, io) catch return;
            } else {
                auth_handler.serveLoginPage(&request, allocator, "") catch return;
            }
            continue;
        }

        // Route: Logout (POST-only + CSRF for cookie sessions, WEB-13)
        if (std.mem.eql(u8, target, "/logout")) {
            var logout_method: ?security.AuthMethod = null;
            var logout_token: ?[]const u8 = null;
            if (auth_handler.extractBearerToken(&request)) |bt| {
                logout_method = .bearer;
                logout_token = bt;
            } else if (auth_handler.extractCookieToken(&request)) |ct| {
                logout_method = .cookie;
                logout_token = ct;
            }
            const logout_session_info = if (logout_token) |tok|
                session_mod.getSession(database, allocator, tok) catch null
            else
                null;
            var body_buf: [8192]u8 = undefined;
            auth_handler.handleLogout(&request, allocator, database, config, peer_ip, logout_method, logout_token, logout_session_info, &body_buf) catch return;
            continue;
        }

        // Route: Media Streamer (Phase C enforced: requires valid ?token= or Bearer/Cookie session; OPTIONS passes through for CORS)
        if (std.mem.startsWith(u8, target, "/stream?")) {
            if (method != .OPTIONS and !authorizePlaybackRequest(&request, allocator, io, database, playback_secret)) {
                request.respond("Unauthorized", .{ .status = .unauthorized }) catch return;
                continue;
            }
            var stream_resp_buf: [8192]u8 = undefined;
            player_stream.handleStream(&request, allocator, database, config, io, &stream_resp_buf) catch return;
            continue;
        } else if (std.mem.startsWith(u8, target, "/subtitles?")) {
            if (method != .OPTIONS and !authorizePlaybackRequest(&request, allocator, io, database, playback_secret)) {
                request.respond("Unauthorized", .{ .status = .unauthorized }) catch return;
                continue;
            }
            player_subtitles.handleSubtitles(&request, allocator, database, config, io) catch |err| {
                std.debug.print("Subtitles handler error: {}\n", .{err});
            };
            continue;
        } else if (std.mem.startsWith(u8, target, "/api/v1/play?")) {
            if (method != .OPTIONS and !authorizePlaybackRequest(&request, allocator, io, database, playback_secret)) {
                request.respond("{\"success\":false,\"error\":\"Unauthorized\"}", .{
                    .status = .unauthorized,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "application/json" },
                    },
                }) catch return;
                continue;
            }
            var stream_resp_buf: [8192]u8 = undefined;
            player_raw.handleRawPlay(&request, allocator, database, config, &stream_resp_buf, io) catch return;
            continue;
        }

        // Public static assets handler (/style.css, /favicon.ico, /fonts/*, /assets/*)
        const served_static = static_handler.serveStaticAsset(&request) catch |err| {
            std.debug.print("Static asset error: {}\n", .{err});
            return;
        };
        if (served_static) continue;

        // --- Auth middleware: Bearer token (WEB-10) or Session cookie ---
        var auth_method: security.AuthMethod = .cookie;
        const session_token: ?[]const u8 = if (auth_handler.extractBearerToken(&request)) |bt| blk: {
            auth_method = .bearer;
            break :blk bt;
        } else auth_handler.extractCookieToken(&request);

        const session_info_opt = if (session_token) |token|
            session_mod.getSession(database, allocator, token) catch null
        else
            null;

        if (session_info_opt == null) {
            if (std.mem.startsWith(u8, target, "/api/")) {
                request.respond("{\"success\":false,\"error\":\"Unauthorized\"}", .{
                    .status = .unauthorized,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "application/json" },
                    },
                }) catch return;
                continue;
            }

            if (std.mem.startsWith(u8, target, "/images/")) {
                request.respond("Unauthorized", .{
                    .status = .unauthorized,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "text/plain" },
                    },
                }) catch return;
                continue;
            }

            var loc_buf = std.ArrayList(u8).empty;
            defer loc_buf.deinit(allocator);
            loc_buf.appendSlice(allocator, "/login") catch return;

            // Only append redirect if target is not root "/" or another login attempt
            if (target.len > 1 and !std.mem.startsWith(u8, target, "/login")) {
                loc_buf.appendSlice(allocator, "?redirect=") catch return;
                utils.writePercentEncodedQueryParam(&loc_buf, allocator, target) catch return;
            }

            request.respond("", .{
                .status = .found,
                .extra_headers = &.{
                    .{ .name = "location", .value = loc_buf.items },
                },
            }) catch return;
            continue;
        }

        const session_info = session_info_opt.?;

        // Authenticated artwork routes (/images/*, WEB-07 Phase C)
        const served_image = static_handler.serveImageAsset(&request, allocator, io, config) catch |err| {
            std.debug.print("Image asset error: {}\n", .{err});
            return;
        };
        if (served_image) continue;

        // Centralized strict CSRF guard for all cookie-authenticated mutating API requests (WEB-13 / Phase C).
        // Bearer-authenticated requests are CSRF-exempt; form-POST routes validate CSRF inside their handlers.
        const is_mutation = (method == .POST or method == .PUT or method == .DELETE);
        if (auth_method == .cookie and is_mutation and std.mem.startsWith(u8, target, "/api/")) {
            if (!security.validateRequestCsrf(&request, session_info.csrf_token, false)) {
                request.respond("{\"success\":false,\"error\":\"Invalid CSRF token\"}", .{
                    .status = .forbidden,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "application/json" },
                    },
                }) catch return;
                continue;
            }
        }

        // Route: API v1 Handlers
        const handled_api_v1 = api_v1_router.route(&request, allocator, io, config, database, rate_limiter, playback_secret, peer_ip, session_info, &resp_buf) catch |err| {
            std.debug.print("API v1 routing error on {s}: {}\n", .{ target, err });
            request.respond("Internal Server Error", .{ .status = .internal_server_error }) catch {};
            continue;
        };
        if (handled_api_v1) continue;

        // Route: HTML Player
        if (std.mem.startsWith(u8, target, "/player?")) {
            player_html.handlePlayer(&request, allocator, database, session_info, config, playback_secret, io) catch |err| {
                std.debug.print("Player handler error on {s}: {}\n", .{ target, err });
                request.respond("Internal Server Error", .{ .status = .internal_server_error }) catch {};
            };
            continue;
        }

        const handled_api = api_router.route(&request, allocator, io, config, database, session_info, auth_method, &resp_buf) catch |err| {
            std.debug.print("API routing error on {s}: {}\n", .{ target, err });
            request.respond("Internal Server Error", .{ .status = .internal_server_error }) catch {};
            continue;
        };
        if (handled_api) continue;

        const handled_admin = admin_router.route(&request, allocator, io, database, session_info, auth_method, &resp_buf) catch |err| {
            std.debug.print("Admin routing error on {s}: {}\n", .{ target, err });
            request.respond("Internal Server Error", .{ .status = .internal_server_error }) catch {};
            continue;
        };
        if (handled_admin) continue;

        const handled_catalog = catalog_router.route(&request, allocator, io, config, database, session_info) catch |err| {
            std.debug.print("Catalog routing error on {s}: {}\n", .{ target, err });
            request.respond("Internal Server Error", .{ .status = .internal_server_error }) catch {};
            continue;
        };
        if (handled_catalog) continue;

        // Unknown route
        request.respond("Not found", .{ .status = .not_found }) catch return;
    }
}

test "WEB-01 Phase C: authorizePlaybackRequest enforces token or session with no fallback on explicit token" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const test_dir = "tmp/test_server_playback_auth";
    try std.Io.Dir.cwd().createDirPath(io, test_dir);
    defer std.Io.Dir.cwd().deleteTree(io, test_dir) catch {};

    var catalog = db_mod.engine.SratimStorage.init(
        allocator,
        io,
        test_dir ++ "/sratim.json",
        test_dir ++ "/sratim.wal",
        test_dir ++ "/persons",
    );
    defer catalog.deinit();

    var database = db_mod.Database{ .catalog = &catalog, .logs = null };
    const session_tok = try session_mod.createSession(&database, allocator, io, "alice", false);
    defer allocator.free(session_tok);

    const raw_secret: [32]u8 = @splat(0x5a);
    const secret: [security.PLAYBACK_SECRET_HEX_LEN]u8 = std.fmt.bytesToHex(raw_secret, .lower);
    const now = std.Io.Timestamp.now(io, .real).toSeconds();

    const valid_movie_tok = try security.signPlaybackToken(allocator, &secret, .movie, 42, now);
    defer allocator.free(valid_movie_tok);
    const expired_movie_tok = try security.signPlaybackToken(allocator, &secret, .movie, 42, now - security.PLAY_TOKEN_TTL_SECS - 60);
    defer allocator.free(expired_movie_tok);

    const checkReq = struct {
        fn run(a: std.mem.Allocator, io_ctx: std.Io, db: *db_mod.Database, sec: *const [security.PLAYBACK_SECRET_HEX_LEN]u8, raw: []const u8) !bool {
            var in_reader = std.Io.Reader.fixed(raw);
            var out = std.Io.Writer.Allocating.init(a);
            defer out.deinit();
            var srv = std.http.Server.init(&in_reader, &out.writer);
            var req = try srv.receiveHead();
            return authorizePlaybackRequest(&req, a, io_ctx, db, sec);
        }
    }.run;

    // 1. Unauthenticated -> denied
    try std.testing.expect(!try checkReq(allocator, io, &database, &secret, "GET /stream?id=42 HTTP/1.1\r\nHost: localhost\r\n\r\n"));

    // 2. Valid ?token= without session -> allowed
    {
        const raw = try std.fmt.allocPrint(allocator, "GET /stream?id=42&token={s} HTTP/1.1\r\nHost: localhost\r\n\r\n", .{valid_movie_tok});
        defer allocator.free(raw);
        try std.testing.expect(try checkReq(allocator, io, &database, &secret, raw));
    }

    // 3. Wrong ID with valid movie token -> denied
    {
        const raw = try std.fmt.allocPrint(allocator, "GET /stream?id=99&token={s} HTTP/1.1\r\nHost: localhost\r\n\r\n", .{valid_movie_tok});
        defer allocator.free(raw);
        try std.testing.expect(!try checkReq(allocator, io, &database, &secret, raw));
    }

    // 4. Wrong scope (episode_id) with valid movie token -> denied
    {
        const raw = try std.fmt.allocPrint(allocator, "GET /stream?episode_id=42&token={s} HTTP/1.1\r\nHost: localhost\r\n\r\n", .{valid_movie_tok});
        defer allocator.free(raw);
        try std.testing.expect(!try checkReq(allocator, io, &database, &secret, raw));
    }

    // 5. Expired ?token= with valid Bearer session -> MUST still be denied (no fallback)
    {
        const raw = try std.fmt.allocPrint(allocator, "GET /stream?id=42&token={s} HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {s}\r\n\r\n", .{ expired_movie_tok, session_tok });
        defer allocator.free(raw);
        try std.testing.expect(!try checkReq(allocator, io, &database, &secret, raw));
    }

    // 6. Tampered ?token= with valid Cookie session -> MUST still be denied
    {
        const tampered = try allocator.dupe(u8, valid_movie_tok);
        defer allocator.free(tampered);
        tampered[tampered.len - 1] = if (tampered[tampered.len - 1] == '0') '1' else '0';
        const raw = try std.fmt.allocPrint(allocator, "GET /stream?id=42&token={s} HTTP/1.1\r\nHost: localhost\r\nCookie: session={s}\r\n\r\n", .{ tampered, session_tok });
        defer allocator.free(raw);
        try std.testing.expect(!try checkReq(allocator, io, &database, &secret, raw));
    }

    // 7. Missing ?token= with valid Bearer -> allowed
    {
        const raw = try std.fmt.allocPrint(allocator, "GET /stream?id=42 HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {s}\r\n\r\n", .{session_tok});
        defer allocator.free(raw);
        try std.testing.expect(try checkReq(allocator, io, &database, &secret, raw));
    }

    // 8. Missing ?token= with valid Cookie -> allowed
    {
        const raw = try std.fmt.allocPrint(allocator, "GET /subtitles?episode_id=7&track=0 HTTP/1.1\r\nHost: localhost\r\nCookie: session={s}\r\n\r\n", .{session_tok});
        defer allocator.free(raw);
        try std.testing.expect(try checkReq(allocator, io, &database, &secret, raw));
    }

    // 9. Missing ?token= with invalid Bearer -> denied
    try std.testing.expect(!try checkReq(allocator, io, &database, &secret, "GET /api/v1/play?id=42 HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer invalid_token\r\n\r\n"));
}
