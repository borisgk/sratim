const std = @import("std");
const db_mod = @import("../../db/db.zig");
const users_mod = @import("../../db/users.zig");
const logging_mod = @import("../../db/logging.zig");
const session_mod = @import("../../db/session.zig");
const template_engine = @import("../../core/template.zig");
const utils = @import("../utils.zig");
const global_css: []const u8 = @embedFile("../style.css");

pub fn serveLoginPage(request: *std.http.Server.Request, allocator: std.mem.Allocator, error_message: []const u8) !void {
    try serveLoginPageWithRedirect(request, allocator, error_message, null);
}

pub fn serveLoginPageWithRedirect(request: *std.http.Server.Request, allocator: std.mem.Allocator, error_message: []const u8, redirect_override: ?[]const u8) !void {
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
        .INLINE_CSS = global_css,
        .ERROR_DISPLAY = show_error,
        .ERROR_MESSAGE = msg,
        .REDIRECT = escaped_redirect orelse "",
    });
    defer allocator.free(html_content);

    request.respond(html_content, .{
        .status = .ok,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/html" },
        },
    }) catch return;
}

/// Handles POST /login — validates credentials and creates a session.
pub fn handleLoginPost(request: *std.http.Server.Request, allocator: std.mem.Allocator, database: *db_mod.Database, body_buf: *[8192]u8, io: std.Io) !void {
    // Dupe client_ip before reading body, because readerExpectNone invalidates request.head string memory
    var client_ip_owned: ?[]u8 = null;
    defer if (client_ip_owned) |ip| allocator.free(ip);
    var client_ip: []const u8 = "127.0.0.1";
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "x-forwarded-for") or std.ascii.eqlIgnoreCase(header.name, "x-real-ip")) {
            client_ip_owned = try allocator.dupe(u8, header.value);
            client_ip = client_ip_owned.?;
            break;
        }
    }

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

    // Verify credentials
    const valid = users_mod.verifyPassword(database, allocator, username.?, password.?) catch false;
    if (!valid) {
        if (username) |u| {
            logging_mod.logLoginAttempt(database, u, "failed", client_ip) catch |err| {
                std.debug.print("Failed to log failed auth attempt: {}\n", .{err});
            };
        }
        try serveLoginPageWithRedirect(request, allocator, "Invalid username or password.", redirect orelse "");
        return;
    }

    // Check if user is admin
    const is_admin = users_mod.isAdmin(database, username.?) catch false;

    // Log successful login
    logging_mod.logLoginAttempt(database, username.?, "success", client_ip) catch |err| {
        std.debug.print("Failed to log successful auth attempt: {}\n", .{err});
    };

    // Create session
    const token = try session_mod.createSession(database, allocator, io, username.?, is_admin);
    defer allocator.free(token);
    const cookie_value = try std.fmt.allocPrint(allocator, "session={s}; Path=/; HttpOnly; SameSite=Strict; Max-Age=86400", .{token});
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

/// Handles GET /logout — destroys session and redirects.
pub fn handleLogout(request: *std.http.Server.Request, allocator: std.mem.Allocator, database: *db_mod.Database) !void {
    const token = extractCookieToken(request);
    if (token) |t| {
        session_mod.destroySession(database, t) catch {};
    }
    _ = allocator;

    request.respond("", .{
        .status = .found,
        .extra_headers = &.{
            .{ .name = "location", .value = "/login" },
            .{ .name = "set-cookie", .value = "session=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0" },
        },
    }) catch return;
}

/// Extracts the session token from Cookie headers.
pub fn extractCookieToken(request: *std.http.Server.Request) ?[]const u8 {
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "cookie")) {
            var cookie_it = std.mem.splitSequence(u8, header.value, "; ");
            while (cookie_it.next()) |cookie| {
                if (std.mem.startsWith(u8, cookie, "session=")) {
                    return cookie[8..];
                }
            }
        }
    }
    return null;
}

test "handleLoginPost preserves client_ip across request body buffer refill" {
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
    try handleLoginPost(&req, allocator, &database, &body_buf, io);

    try std.testing.expectEqual(@as(usize, 1), logs.login_logs.items.len);
    try std.testing.expectEqualStrings("alice", logs.login_logs.items[0].username);
    try std.testing.expectEqualStrings("failed", logs.login_logs.items[0].status);
    try std.testing.expectEqualStrings("203.0.113.42", logs.login_logs.items[0].ip_address);
}
