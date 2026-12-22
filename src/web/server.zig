const std = @import("std");
const catalog_index = @import("catalog/index.zig");
const catalog_library = @import("catalog/library.zig");
const catalog_details = @import("catalog/details.zig");
const db_mod = @import("../db/db.zig");
const session_mod = @import("../db/session.zig");
const config_mod = @import("../config.zig");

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

/// Handles an incoming HTTP connection from a client.
/// This function runs inside an isolated OS thread spawned specifically for this connection.
/// It parses headers, routes endpoints, and serves content synchronously.
pub fn handleConnection(stream: std.Io.net.Stream, io: std.Io, config: *const config_mod.Config, database: *db_mod.Database) void {
    defer stream.socket.close(io);

    // Enable TCP Keep-Alive and idle receive timeout to prevent NAT/proxy drops and stalled keep-alive threads
    if (@import("builtin").os.tag != .windows) {
        std.posix.setsockopt(stream.socket.handle, std.posix.SOL.SOCKET, std.posix.SO.KEEPALIVE, &std.mem.toBytes(@as(c_int, 1))) catch {};
        const rcv_timeout = std.posix.timeval{ .sec = 60, .usec = 0 };
        std.posix.setsockopt(stream.socket.handle, std.posix.SOL.SOCKET, std.posix.SO.RCVTIMEO, &std.mem.toBytes(rcv_timeout)) catch {};
    }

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
            api_v1_router.handleLogin(&request, allocator, database, &body_buf, io) catch return;
            continue;
        }

        // Route: Login Page
        if (std.mem.startsWith(u8, target, "/login")) {
            if (method == .POST) {
                var body_buf: [8192]u8 = undefined;
                auth_handler.handleLoginPost(&request, allocator, database, &body_buf, io) catch return;
            } else {
                auth_handler.serveLoginPage(&request, allocator, "") catch return;
            }
            continue;
        }

        // Route: Logout
        if (std.mem.eql(u8, target, "/logout")) {
            auth_handler.handleLogout(&request, allocator, database) catch return;
            continue;
        }

        // Route: Media Streamer (Public for Cast receivers & media elements)
        if (std.mem.startsWith(u8, target, "/stream?")) {
            var stream_resp_buf: [8192]u8 = undefined;
            player_stream.handleStream(&request, allocator, database, config, io, &stream_resp_buf) catch return;
            continue;
        } else if (std.mem.startsWith(u8, target, "/subtitles?")) {
            player_subtitles.handleSubtitles(&request, allocator, database, config, io) catch |err| {
                std.debug.print("Subtitles handler error: {}\n", .{err});
            };
            continue;
        } else if (std.mem.startsWith(u8, target, "/api/v1/play?")) {
            var stream_resp_buf: [8192]u8 = undefined;
            player_raw.handleRawPlay(&request, allocator, database, &stream_resp_buf, io) catch return;
            continue;
        }

        // Static assets handler (/style.css, /favicon.ico, /fonts/*, /images/*)
        const served_static = static_handler.serveStaticAsset(&request, allocator, io, config) catch |err| {
            std.debug.print("Static asset error: {}\n", .{err});
            return;
        };
        if (served_static) continue;

        // --- Auth middleware: all remaining routes require a valid session ---
        const session_token = auth_handler.extractCookieToken(&request);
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

        // Route: API v1 Handlers
        const handled_api_v1 = api_v1_router.route(&request, allocator, io, config, database, session_info, &resp_buf) catch |err| {
            std.debug.print("API v1 routing error on {s}: {}\n", .{ target, err });
            request.respond("Internal Server Error", .{ .status = .internal_server_error }) catch {};
            continue;
        };
        if (handled_api_v1) continue;

        // Route: HTML Player
        if (std.mem.startsWith(u8, target, "/player?")) {
            player_html.handlePlayer(&request, allocator, database, session_info.username, config, io) catch |err| {
                std.debug.print("Player handler error on {s}: {}\n", .{ target, err });
                request.respond("Internal Server Error", .{ .status = .internal_server_error }) catch {};
            };
            continue;
        }

        const handled_api = api_router.route(&request, allocator, io, config, database, session_info, &resp_buf) catch |err| {
            std.debug.print("API routing error on {s}: {}\n", .{ target, err });
            request.respond("Internal Server Error", .{ .status = .internal_server_error }) catch {};
            continue;
        };
        if (handled_api) continue;

        const handled_admin = admin_router.route(&request, allocator, io, database, session_info, &resp_buf) catch |err| {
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
