const std = @import("std");
const db_mod = @import("../../../db/db.zig");
const users_mod = @import("../../../db/users.zig");
const logging_mod = @import("../../../db/logging.zig");
const session_mod = @import("../../../db/session.zig");
const config_mod = @import("../../../config.zig");
const security = @import("../../security.zig");
const utils = @import("../../utils.zig");

const LoginPayload = struct {
    username: []const u8,
    password: []const u8,
};

pub fn handleLogin(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    config: *const config_mod.Config,
    peer_ip: []const u8,
    rate_limiter: *security.LoginRateLimiter,
    body_buf: *[8192]u8,
    io: std.Io,
) !void {
    if (request.head.method != .POST) {
        try request.respond("{\"success\":false,\"error\":\"Method not allowed\"}", .{ .status = .method_not_allowed });
        return;
    }

    // Resolve client_ip BEFORE reading body, because readerExpectNone invalidates request.head string memory.
    const client_ip = try security.resolveClientIp(allocator, request, peer_ip, config.trusted_proxies);
    defer allocator.free(client_ip);

    const body_data = utils.readRequestBodyWithLimit(request, allocator, body_buf, 64 * 1024) catch {
        try request.respond("{\"success\":false,\"error\":\"Payload too large\"}", .{ .status = .payload_too_large });
        return;
    };
    defer allocator.free(body_data);

    const parsed = std.json.parseFromSlice(LoginPayload, allocator, body_data, .{
        .ignore_unknown_fields = true,
    }) catch |err| {
        std.debug.print("Failed to parse login JSON: {any}\n", .{err});
        try request.respond("{\"success\":false,\"error\":\"Bad request\"}", .{ .status = .bad_request });
        return;
    };
    defer parsed.deinit();

    const username = parsed.value.username;
    const password = parsed.value.password;

    // Enforce login rate limiting (WEB-17)
    if (rate_limiter.check(io, client_ip, username)) |retry_after| {
        var retry_buf: [32]u8 = undefined;
        const retry_str = std.fmt.bufPrint(&retry_buf, "{d}", .{retry_after}) catch "60";
        const resp_json = try std.fmt.allocPrint(
            allocator,
            "{{\"success\":false,\"error\":\"Too many login attempts. Please try again later.\",\"retry_after\":{d}}}",
            .{retry_after},
        );
        defer allocator.free(resp_json);
        try request.respond(resp_json, .{
            .status = .too_many_requests,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "application/json" },
                .{ .name = "retry-after", .value = retry_str },
            },
        });
        return;
    }

    const valid = users_mod.verifyPassword(database, allocator, username, password) catch false;
    if (!valid) {
        rate_limiter.recordFailure(io, client_ip, username);
        logging_mod.logLoginAttempt(database, username, "failed", client_ip) catch |err| {
            std.debug.print("Failed to log failed auth attempt: {}\n", .{err});
        };
        try request.respond("{\"success\":false,\"error\":\"Invalid credentials\"}", .{ .status = .unauthorized });
        return;
    }

    rate_limiter.recordSuccess(io, client_ip, username);
    const is_admin = users_mod.isAdmin(database, username) catch false;

    logging_mod.logLoginAttempt(database, username, "success", client_ip) catch |err| {
        std.debug.print("Failed to log successful auth attempt: {}\n", .{err});
    };

    const token = try session_mod.createSession(database, allocator, io, username, is_admin);
    defer allocator.free(token);

    const is_admin_str = if (is_admin) "true" else "false";
    const resp_json = try std.fmt.allocPrint(allocator, "{{\"success\":true,\"token\":\"{s}\",\"is_admin\":{s}}}", .{ token, is_admin_str });
    defer allocator.free(resp_json);

    try request.respond(resp_json, .{
        .status = .ok,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "application/json" },
        },
    });
}

test "api_v1 handleLogin preserves client_ip from trusted proxy across request body buffer refill" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const test_dir = "tmp/test_api_v1_auth_client_ip";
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

    const body = "{\"username\":\"bob\",\"password\":\"SuperSecretPassword1234567890_PaddingToForceReaderBufferRefill_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB\"}";
    const raw_req = try std.fmt.allocPrint(
        allocator,
        "POST /api/v1/login HTTP/1.1\r\nHost: localhost\r\nX-Real-IP: 198.51.100.7\r\nContent-Type: application/json\r\nContent-Length: {d}\r\n\r\n{s}",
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
    try handleLogin(&req, allocator, &database, &cfg, "127.0.0.1", &limiter, &body_buf, io);

    try std.testing.expectEqual(@as(usize, 1), logs.login_logs.items.len);
    try std.testing.expectEqualStrings("bob", logs.login_logs.items[0].username);
    try std.testing.expectEqualStrings("failed", logs.login_logs.items[0].status);
    try std.testing.expectEqualStrings("198.51.100.7", logs.login_logs.items[0].ip_address);
}

test "WEB-17: api_v1 handleLogin returns 429 with Retry-After after 5 failed attempts" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const test_dir = "tmp/test_api_v1_auth_ratelimit";
    try std.Io.Dir.cwd().createDirPath(io, test_dir);
    defer std.Io.Dir.cwd().deleteTree(io, test_dir) catch {};

    var catalog = db_mod.engine.SratimStorage.init(allocator, io, test_dir ++ "/sratim.json", test_dir ++ "/sratim.wal", test_dir ++ "/persons");
    defer catalog.deinit();
    var logs = db_mod.logs_engine.LogsStorage.init(allocator, io, test_dir ++ "/logs.json", test_dir ++ "/logs.wal");
    defer logs.deinitWithoutSnapshot();
    var database = db_mod.Database.init(&catalog, &logs);
    var limiter = security.LoginRateLimiter.init(allocator);
    defer limiter.deinit();
    const cfg = config_mod.Config{ .port = 8000 };

    const body = "{\"username\":\"charlie\",\"password\":\"wrong\"}";
    const raw_req = try std.fmt.allocPrint(allocator, "POST /api/v1/login HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: {d}\r\n\r\n{s}", .{ body.len, body });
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
        try handleLogin(&req, allocator, &database, &cfg, "10.0.0.9", &limiter, &body_buf, io);
        if (attempt == 5) {
            try std.testing.expect(std.mem.indexOf(u8, out_writer.written(), "429 Too Many Requests") != null);
            try std.testing.expect(std.mem.indexOf(u8, out_writer.written(), "retry-after:") != null);
            try std.testing.expect(std.mem.indexOf(u8, out_writer.written(), "\"retry_after\":") != null);
        }
    }
}
