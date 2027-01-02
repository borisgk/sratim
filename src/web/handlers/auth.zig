const std = @import("std");
const db_mod = @import("../../db/db.zig");
const users_mod = @import("../../db/users.zig");
const logging_mod = @import("../../db/logging.zig");
const session_mod = @import("../../db/session.zig");
const config_mod = @import("../../config.zig");
const template_engine = @import("../../core/template.zig");
const security = @import("../security.zig");
const utils = @import("../utils.zig");
const static_handler = @import("static.zig");

pub fn serveLoginPage(request: *std.http.Server.Request, allocator: std.mem.Allocator, error_message: []const u8) !void {
    try serveLoginPageWithStatus(request, allocator, error_message, null, .ok, null);
}

pub fn serveLoginPageWithRedirect(request: *std.http.Server.Request, allocator: std.mem.Allocator, error_message: []const u8, redirect_override: ?[]const u8) !void {
    try serveLoginPageWithStatus(request, allocator, error_message, redirect_override, .ok, null);
}

fn serveLoginPageWithStatus(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    error_message: []const u8,
    redirect_override: ?[]const u8,
    status: std.http.Status,
    retry_after_secs: ?u64,
) !void {
    const show_error = if (error_message.len > 0) "block" else "none";
    const msg = if (error_message.len > 0) error_message else "";

    var redirect_val: []const u8 = "";
    var redirect_alloc: ?[]const u8 = null;
    defer if (redirect_alloc) |r| allocator.free(r);

    if (redirect_override) |ro| {
        if (utils.isValidRedirect(ro)) {
            redirect_val = ro;
        }
    } else {
        if (utils.parseQueryString(allocator, request.head.target, "redirect")) |r| {
            redirect_alloc = r;
            if (utils.isValidRedirect(r)) {
                redirect_val = r;
            }
        }
    }

    var escaped_redirect: ?[]const u8 = null;
    defer if (escaped_redirect) |er| allocator.free(er);
    if (redirect_val.len > 0) {
        var list = std.ArrayList(u8).empty;
        defer list.deinit(allocator);
        try utils.escapeHtml(&list, allocator, redirect_val);
        escaped_redirect = try list.toOwnedSlice(allocator);
    }

    const html_content = try template_engine.render(allocator, @embedFile("../templates/login.html"), .{
        .STYLE_CSS_URL = static_handler.style_css_url,
        .ERROR_DISPLAY = show_error,
        .ERROR_MESSAGE = msg,
        .REDIRECT = escaped_redirect orelse "",
    });
    defer allocator.free(html_content);

    if (retry_after_secs) |secs| {
        var retry_buf: [32]u8 = undefined;
        const retry_str = std.fmt.bufPrint(&retry_buf, "{d}", .{secs}) catch "60";
        request.respond(html_content, .{
            .status = status,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "text/html" },
                .{ .name = "retry-after", .value = retry_str },
            },
        }) catch return;
    } else {
        request.respond(html_content, .{
            .status = status,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "text/html" },
            },
        }) catch return;
    }
}

/// Handles POST /login — validates credentials, enforces rate limiting, and creates a session.
pub fn handleLoginPost(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    config: *const config_mod.Config,
    peer_ip: []const u8,
    rate_limiter: *security.LoginRateLimiter,
    body_buf: *[8192]u8,
    io: std.Io,
) !void {
    // Resolve client_ip and secure flag BEFORE reading body, because readerExpectNone invalidates request.head string memory.
    const client_ip = try security.resolveClientIp(allocator, request, peer_ip, config.trusted_proxies);
    defer allocator.free(client_ip);
    const is_secure = security.isSecureRequest(request, peer_ip, config);

    // Extract query redirect before reading body, because readerExpectNone invalidates request.head string memory
    const query_redirect = utils.parseQueryString(allocator, request.head.target, "redirect");
    defer if (query_redirect) |r| allocator.free(r);

    // Read request body
    const body_data = utils.readRequestBody(request, allocator, body_buf) catch {
        try serveLoginPageWithRedirect(request, allocator, "Invalid request body.", query_redirect orelse "");
        return;
    };
    defer allocator.free(body_data);

    // Parse form data (application/x-www-form-urlencoded)
    const username_raw = utils.getFormValue(body_data, "username");
    const password_raw = utils.getFormValue(body_data, "password");
    const redirect_raw = utils.getFormValue(body_data, "redirect");

    const username: ?[]const u8 = if (username_raw) |u| try utils.urlDecode(allocator, u) else null;
    defer if (username) |u| allocator.free(u);
    const password: ?[]const u8 = if (password_raw) |p| try utils.urlDecode(allocator, p) else null;
    defer if (password) |p| allocator.free(p);
    var redirect: ?[]const u8 = if (redirect_raw) |r| (if (r.len > 0) try utils.urlDecode(allocator, r) else null) else null;
    defer if (redirect) |r| allocator.free(r);

    if (redirect == null or redirect.?.len == 0) {
        if (query_redirect) |qr| {
            redirect = try allocator.dupe(u8, qr);
        }
    }

    if (username == null or password == null) {
        try serveLoginPageWithRedirect(request, allocator, "Please enter both username and password.", redirect orelse "");
        return;
    }

    // Enforce login rate limiting (WEB-17)
    if (rate_limiter.check(io, client_ip, username.?)) |retry_after| {
        const msg = try std.fmt.allocPrint(allocator, "Too many failed login attempts. Please try again in {d} seconds.", .{retry_after});
        defer allocator.free(msg);
        try serveLoginPageWithStatus(request, allocator, msg, redirect orelse "", .too_many_requests, retry_after);
        return;
    }

    // Verify credentials
    const valid = users_mod.verifyPassword(database, allocator, username.?, password.?) catch false;
    if (!valid) {
        rate_limiter.recordFailure(io, client_ip, username.?);
        logging_mod.logLoginAttempt(database, username.?, "failed", client_ip) catch |err| {
            std.debug.print("Failed to log failed auth attempt: {}\n", .{err});
        };
        try serveLoginPageWithRedirect(request, allocator, "Invalid username or password.", redirect orelse "");
        return;
    }

    rate_limiter.recordSuccess(io, client_ip, username.?);

    // Check if user is admin
    const is_admin = users_mod.isAdmin(database, username.?) catch false;

    // Log successful login
    logging_mod.logLoginAttempt(database, username.?, "success", client_ip) catch |err| {
        std.debug.print("Failed to log successful auth attempt: {}\n", .{err});
    };

    // Create session
    const token = try session_mod.createSession(database, allocator, io, username.?, is_admin);
    defer allocator.free(token);
    const cookie_value = if (is_secure)
        try std.fmt.allocPrint(allocator, "session={s}; Path=/; HttpOnly; SameSite=Strict; Secure; Max-Age=86400", .{token})
    else
        try std.fmt.allocPrint(allocator, "session={s}; Path=/; HttpOnly; SameSite=Strict; Max-Age=86400", .{token});
    defer allocator.free(cookie_value);

    var target_location: []const u8 = "/";
    if (redirect) |r| {
        if (utils.isValidRedirect(r)) {
            target_location = r;
        }
    }

    request.respond("", .{
        .status = .found,
        .extra_headers = &.{
            .{ .name = "location", .value = target_location },
            .{ .name = "set-cookie", .value = cookie_value },
        },
    }) catch return;
}

/// Handles POST /logout — requires POST + CSRF token for cookie sessions, destroys session,
/// clears cookies/storage/cache, and redirects to /login (WEB-13).
pub fn handleLogout(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    config: *const config_mod.Config,
    peer_ip: []const u8,
    auth_method: ?security.AuthMethod,
    session_token_opt: ?[]const u8,
    session_info_opt: ?session_mod.SessionInfo,
    body_buf: *[8192]u8,
) !void {
    if (request.head.method != .POST) {
        request.respond("Method Not Allowed", .{
            .status = .method_not_allowed,
            .extra_headers = &.{
                .{ .name = "allow", .value = "POST" },
            },
        }) catch return;
        return;
    }

    const is_secure = security.isSecureRequest(request, peer_ip, config);
    const csrf_hdr_owned = if (security.extractCsrfHeader(request)) |h| try allocator.dupe(u8, h) else null;
    defer if (csrf_hdr_owned) |h| allocator.free(h);

    const body_owned = utils.readRequestBody(request, allocator, body_buf) catch null;
    defer if (body_owned) |b| allocator.free(b);
    const body = body_owned orelse "";

    if (auth_method == .cookie) {
        if (session_info_opt) |si| {
            if (!security.verifyFormOrHeaderCsrf(csrf_hdr_owned, body, si.csrf_token)) {
                request.respond("403 Forbidden: Invalid CSRF token", .{ .status = .forbidden }) catch return;
                return;
            }
        }
    }

    if (session_token_opt) |t| {
        session_mod.destroySession(database, t) catch {};
    }

    const clear_cookie = if (is_secure)
        "session=; Path=/; HttpOnly; SameSite=Strict; Secure; Max-Age=0"
    else
        "session=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0";

    request.respond("", .{
        .status = .see_other,
        .extra_headers = &.{
            .{ .name = "location", .value = "/login" },
            .{ .name = "set-cookie", .value = clear_cookie },
            .{ .name = "clear-site-data", .value = "\"cookies\", \"storage\", \"cache\"" },
        },
    }) catch return;
}

/// Extracts the session token from Cookie headers.
pub fn extractCookieToken(request: *std.http.Server.Request) ?[]const u8 {
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "cookie")) {
            var cookie_it = std.mem.splitScalar(u8, header.value, ';');
            while (cookie_it.next()) |raw_cookie| {
                const cookie = std.mem.trim(u8, raw_cookie, " \t");
                if (std.mem.startsWith(u8, cookie, "session=")) {
                    return cookie[8..];
                }
            }
        }
    }
    return null;
}

/// Extracts the session token from an `Authorization: Bearer <token>` header (WEB-10).
pub fn extractBearerToken(request: *std.http.Server.Request) ?[]const u8 {
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "authorization")) {
            const val = std.mem.trim(u8, header.value, " \t");
            if (val.len > 7 and std.ascii.eqlIgnoreCase(val[0..7], "bearer ")) {
                const token = std.mem.trim(u8, val[7..], " \t");
                if (token.len > 0) return token;
            }
        }
    }
    return null;
}

test "handleLoginPost preserves client_ip from trusted proxy across request body buffer refill" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const test_dir = "tmp/test_auth_client_ip";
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

    var logs = db_mod.logs_engine.LogsStorage.init(
        allocator,
        io,
        test_dir ++ "/logs.json",
        test_dir ++ "/logs.wal",
    );
    defer logs.deinitWithoutSnapshot();

    var database = db_mod.Database.init(&catalog, &logs);
    var limiter = security.LoginRateLimiter.init(allocator);
    defer limiter.deinit();

    const cfg = config_mod.Config{ .port = 8000, .trusted_proxies = &.{"127.0.0.1"} };

    // Build a POST request whose headers + body exceed the 256-byte reader buffer so reading the body refills/overwrites it.
    const body = "username=alice&password=SuperSecretPassword1234567890_PaddingToForceReaderBufferRefill_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
    const raw_req = try std.fmt.allocPrint(
        allocator,
        "POST /login HTTP/1.1\r\nHost: localhost\r\nX-Forwarded-For: 203.0.113.42\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: {d}\r\n\r\n{s}",
        .{ body.len, body },
    );
    defer allocator.free(raw_req);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = test_dir ++ "/req.http", .data = raw_req });
    var req_file = try std.Io.Dir.cwd().openFile(io, test_dir ++ "/req.http", .{ .mode = .read_only });
    defer req_file.close(io);

    var read_buf: [256]u8 = undefined;
    var file_reader = req_file.reader(io, &read_buf);
    var out_writer = std.Io.Writer.Allocating.init(allocator);
    defer out_writer.deinit();

    var http_server = std.http.Server.init(&file_reader.interface, &out_writer.writer);
    var req = try http_server.receiveHead();

    var body_buf: [8192]u8 = undefined;
    try handleLoginPost(&req, allocator, &database, &cfg, "127.0.0.1", &limiter, &body_buf, io);

    try std.testing.expectEqual(@as(usize, 1), logs.login_logs.items.len);
    try std.testing.expectEqualStrings("alice", logs.login_logs.items[0].username);
    try std.testing.expectEqualStrings("failed", logs.login_logs.items[0].status);
    try std.testing.expectEqualStrings("203.0.113.42", logs.login_logs.items[0].ip_address);
}

test "WEB-17: handleLoginPost ignores X-Forwarded-For from untrusted peer and enforces 429 lockout" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const test_dir = "tmp/test_auth_ratelimit";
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

    var logs = db_mod.logs_engine.LogsStorage.init(
        allocator,
        io,
        test_dir ++ "/logs.json",
        test_dir ++ "/logs.wal",
    );
    defer logs.deinitWithoutSnapshot();

    var database = db_mod.Database.init(&catalog, &logs);
    var limiter = security.LoginRateLimiter.init(allocator);
    defer limiter.deinit();
    const cfg = config_mod.Config{ .port = 8000 };

    const body = "username=alice&password=wrong";
    const raw_req = try std.fmt.allocPrint(
        allocator,
        "POST /login HTTP/1.1\r\nHost: localhost\r\nX-Forwarded-For: 198.51.100.99\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: {d}\r\n\r\n{s}",
        .{ body.len, body },
    );
    defer allocator.free(raw_req);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = test_dir ++ "/req.http", .data = raw_req });

    for (0..6) |attempt| {
        var req_file = try std.Io.Dir.cwd().openFile(io, test_dir ++ "/req.http", .{ .mode = .read_only });
        defer req_file.close(io);
        var read_buf: [1024]u8 = undefined;
        var fr = req_file.reader(io, &read_buf);
        var out_writer = std.Io.Writer.Allocating.init(allocator);
        defer out_writer.deinit();
        var http_server = std.http.Server.init(&fr.interface, &out_writer.writer);
        var req = try http_server.receiveHead();
        var body_buf: [8192]u8 = undefined;
        try handleLoginPost(&req, allocator, &database, &cfg, "10.20.30.40", &limiter, &body_buf, io);
        if (attempt == 5) {
            try std.testing.expect(std.mem.indexOf(u8, out_writer.written(), "429 Too Many Requests") != null);
            try std.testing.expect(std.mem.indexOf(u8, out_writer.written(), "retry-after:") != null);
        }
    }

    try std.testing.expectEqualStrings("10.20.30.40", logs.login_logs.items[0].ip_address);
}

test "WEB-13: handleLogout rejects GET with 405 and requires CSRF for cookie POST" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const test_dir = "tmp/test_auth_logout";
    try std.Io.Dir.cwd().createDirPath(io, test_dir);
    defer std.Io.Dir.cwd().deleteTree(io, test_dir) catch {};

    var catalog = db_mod.engine.SratimStorage.init(allocator, io, test_dir ++ "/sratim.json", test_dir ++ "/sratim.wal", test_dir ++ "/persons");
    defer catalog.deinit();
    var logs = db_mod.logs_engine.LogsStorage.init(allocator, io, test_dir ++ "/logs.json", test_dir ++ "/logs.wal");
    defer logs.deinitWithoutSnapshot();
    var database = db_mod.Database.init(&catalog, &logs);
    const cfg = config_mod.Config{ .port = 8000, .trusted_proxies = &.{"127.0.0.1"} };

    const csrf = security.deriveCsrfToken("tok123");
    const sess = session_mod.SessionInfo{ .username = "alice", .is_admin = false, .csrf_token = csrf };

    // GET /logout -> 405
    {
        const raw = "GET /logout HTTP/1.1\r\nHost: localhost\r\n\r\n";
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = test_dir ++ "/get.http", .data = raw });
        var file = try std.Io.Dir.cwd().openFile(io, test_dir ++ "/get.http", .{ .mode = .read_only });
        defer file.close(io);
        var rbuf: [1024]u8 = undefined;
        var fr = file.reader(io, &rbuf);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&fr.interface, &out.writer);
        var req = try srv.receiveHead();
        var body_buf: [8192]u8 = undefined;
        try handleLogout(&req, allocator, &database, &cfg, "127.0.0.1", .cookie, "tok123", sess, &body_buf);
        try std.testing.expect(std.mem.indexOf(u8, out.written(), "405 Method Not Allowed") != null);
    }

    // POST /logout without CSRF -> 403
    {
        const raw = "POST /logout HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n";
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = test_dir ++ "/post_nocsrf.http", .data = raw });
        var file = try std.Io.Dir.cwd().openFile(io, test_dir ++ "/post_nocsrf.http", .{ .mode = .read_only });
        defer file.close(io);
        var rbuf: [1024]u8 = undefined;
        var fr = file.reader(io, &rbuf);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&fr.interface, &out.writer);
        var req = try srv.receiveHead();
        var body_buf: [8192]u8 = undefined;
        try handleLogout(&req, allocator, &database, &cfg, "127.0.0.1", .cookie, "tok123", sess, &body_buf);
        try std.testing.expect(std.mem.indexOf(u8, out.written(), "403 Forbidden") != null);
    }

    // POST /logout with valid _csrf form field over trusted https proxy -> 303 + Secure + Clear-Site-Data
    {
        const body = try std.fmt.allocPrint(allocator, "_csrf={s}", .{&csrf});
        defer allocator.free(body);
        const raw = try std.fmt.allocPrint(allocator, "POST /logout HTTP/1.1\r\nHost: localhost\r\nX-Forwarded-Proto: https\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: {d}\r\n\r\n{s}", .{ body.len, body });
        defer allocator.free(raw);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = test_dir ++ "/post_ok.http", .data = raw });
        var file = try std.Io.Dir.cwd().openFile(io, test_dir ++ "/post_ok.http", .{ .mode = .read_only });
        defer file.close(io);
        var rbuf: [1024]u8 = undefined;
        var fr = file.reader(io, &rbuf);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        var srv = std.http.Server.init(&fr.interface, &out.writer);
        var req = try srv.receiveHead();
        var body_buf: [8192]u8 = undefined;
        try handleLogout(&req, allocator, &database, &cfg, "127.0.0.1", .cookie, "tok123", sess, &body_buf);
        try std.testing.expect(std.mem.indexOf(u8, out.written(), "303 See Other") != null);
        try std.testing.expect(std.mem.indexOf(u8, out.written(), "; Secure;") != null);
        try std.testing.expect(std.mem.indexOf(u8, out.written(), "clear-site-data:") != null);
    }
}
