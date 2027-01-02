const std = @import("std");
const db_mod = @import("../../db/db.zig");
const users_mod = @import("../../db/users.zig");
const template_engine = @import("../../core/template.zig");
const static_handler = @import("static.zig");
const security = @import("../security.zig");
const utils = @import("../utils.zig");

/// Serves the User Management page at GET /admin/users
pub fn serveUserManagementPage(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    current_username: []const u8,
    notice_message: []const u8,
    csrf_token: []const u8,
) !void {
    const users = try users_mod.getAllUsers(database, allocator);
    defer {
        for (users) |u| {
            allocator.free(u.username);
        }
        allocator.free(users);
    }

    var rows_buf = std.ArrayList(u8).empty;
    defer rows_buf.deinit(allocator);

    for (users) |u| {
        const is_current_user = std.mem.eql(u8, u.username, current_username);

        try rows_buf.appendSlice(allocator, "<tr>\n  <td>\n    <div class=\"user-cell\">\n      <div class=\"user-avatar\">");
        if (u.username.len > 0) {
            const cp_len = std.unicode.utf8ByteSequenceLength(u.username[0]) catch 1;
            const safe_len = @min(cp_len, u.username.len);
            if (safe_len == 1 and u.username[0] < 0x80) {
                const initial = [1]u8{std.ascii.toUpper(u.username[0])};
                try utils.escapeHtml(&rows_buf, allocator, &initial);
            } else {
                try utils.escapeHtml(&rows_buf, allocator, u.username[0..safe_len]);
            }
        } else {
            try rows_buf.appendSlice(allocator, "U");
        }
        try rows_buf.appendSlice(allocator, "</div>\n      <span class=\"user-name\">");
        try utils.escapeHtml(&rows_buf, allocator, u.username);
        if (is_current_user) {
            try rows_buf.appendSlice(allocator, " <span class=\"you-badge\">(You)</span>");
        }
        try rows_buf.appendSlice(allocator, "</span>\n    </div>\n  </td>\n");

        // Role column
        if (u.is_admin) {
            try rows_buf.appendSlice(allocator, "  <td><span class=\"role-badge admin\">Admin</span></td>\n");
        } else {
            try rows_buf.appendSlice(allocator, "  <td><span class=\"role-badge user\">Standard User</span></td>\n");
        }

        // Actions column
        try rows_buf.appendSlice(allocator, "  <td style=\"text-align: right;\">\n    <div class=\"user-actions\">\n");

        // Toggle Admin form
        if (!is_current_user) {
            const toggle_html = try std.fmt.allocPrint(allocator,
                \\      <form method="POST" action="/admin/users/toggle-role" style="display:inline;">
                \\        <input type="hidden" name="_csrf" value="{s}">
                \\        <input type="hidden" name="user_id" value="{d}">
                \\        <button type="submit" class="action-btn toggle-btn" title="Toggle Admin Role">
                \\          {s}
                \\        </button>
                \\      </form>
                \\
            , .{
                csrf_token,
                u.id,
                if (u.is_admin) "Remove Admin" else "Make Admin",
            });
            defer allocator.free(toggle_html);
            try rows_buf.appendSlice(allocator, toggle_html);
        }

        const safe_js_username = try utils.escapeJsAttrAlloc(allocator, u.username);
        defer allocator.free(safe_js_username);

        // Reset Password button
        const reset_html = try std.fmt.allocPrint(allocator,
            \\      <button type="button" class="action-btn reset-btn" onclick="openResetModal({d}, '{s}')" title="Reset Password">
            \\        Reset Pwd
            \\      </button>
            \\
        , .{ u.id, safe_js_username });
        defer allocator.free(reset_html);
        try rows_buf.appendSlice(allocator, reset_html);

        // Delete form
        if (!is_current_user) {
            const delete_html = try std.fmt.allocPrint(allocator,
                \\      <form method="POST" action="/admin/users/delete" style="display:inline;" onsubmit="return confirm('Are you sure you want to delete user {s}?');">
                \\        <input type="hidden" name="_csrf" value="{s}">
                \\        <input type="hidden" name="user_id" value="{d}">
                \\        <button type="submit" class="action-btn delete-btn" title="Delete User">
                \\          Delete
                \\        </button>
                \\      </form>
                \\
            , .{ safe_js_username, csrf_token, u.id });
            defer allocator.free(delete_html);
            try rows_buf.appendSlice(allocator, delete_html);
        }

        try rows_buf.appendSlice(allocator, "    </div>\n  </td>\n</tr>\n");
    }

    const show_notice = if (notice_message.len > 0) "block" else "none";
    const safe_notice = try utils.escapeHtmlAlloc(allocator, notice_message);
    defer allocator.free(safe_notice);

    const html_content = try template_engine.render(allocator, @embedFile("../templates/users_management.html"), .{
        .STYLE_CSS_URL = static_handler.style_css_url,
        .USER_ROWS = rows_buf.items,
        .NOTICE_DISPLAY = show_notice,
        .NOTICE_MESSAGE = safe_notice,
        .CSRF_TOKEN = csrf_token,
    });
    defer allocator.free(html_content);

    request.respond(html_content, .{
        .status = .ok,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/html; charset=utf-8" },
        },
    }) catch return;
}

/// Handles POST /admin/users/create
pub fn handleCreateUserPost(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    io: std.Io,
    expected_csrf: ?[security.CSRF_TOKEN_HEX_LEN]u8,
    body_buf: *[8192]u8,
) !void {
    const csrf_hdr_owned = if (security.extractCsrfHeader(request)) |h| try allocator.dupe(u8, h) else null;
    defer if (csrf_hdr_owned) |h| allocator.free(h);

    const body = try utils.readRequestBody(request, allocator, body_buf);
    defer allocator.free(body);

    if (expected_csrf) |csrf| {
        if (!security.verifyFormOrHeaderCsrf(csrf_hdr_owned, body, csrf)) {
            request.respond("403 Forbidden: Invalid CSRF token", .{ .status = .forbidden }) catch return;
            return;
        }
    }

    const username_enc = utils.getFormValue(body, "username") orelse "";
    const password_enc = utils.getFormValue(body, "password") orelse "";
    const is_admin_val = utils.getFormValue(body, "is_admin") orelse "0";

    const username = try utils.urlDecode(allocator, username_enc);
    defer allocator.free(username);
    const password = try utils.urlDecode(allocator, password_enc);
    defer allocator.free(password);

    if (username.len > 0 and password.len > 0) {
        const is_admin = std.mem.eql(u8, is_admin_val, "1");
        users_mod.createUser(database, io, username, password, is_admin) catch |err| {
            std.debug.print("Create user error: {}\n", .{err});
        };
    }

    request.respond("", .{
        .status = .found,
        .extra_headers = &.{
            .{ .name = "location", .value = "/admin/users" },
        },
    }) catch return;
}

/// Handles POST /admin/users/delete
pub fn handleDeleteUserPost(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    current_username: []const u8,
    expected_csrf: ?[security.CSRF_TOKEN_HEX_LEN]u8,
    body_buf: *[8192]u8,
) !void {
    const csrf_hdr_owned = if (security.extractCsrfHeader(request)) |h| try allocator.dupe(u8, h) else null;
    defer if (csrf_hdr_owned) |h| allocator.free(h);

    const body = try utils.readRequestBody(request, allocator, body_buf);
    defer allocator.free(body);

    if (expected_csrf) |csrf| {
        if (!security.verifyFormOrHeaderCsrf(csrf_hdr_owned, body, csrf)) {
            request.respond("403 Forbidden: Invalid CSRF token", .{ .status = .forbidden }) catch return;
            return;
        }
    }

    const user_id_str = utils.getFormValue(body, "user_id") orelse "";
    if (std.fmt.parseInt(i64, user_id_str, 10)) |id| {
        const is_self = if (database.catalog) |cat| blk: {
            if (cat.getUserId(current_username)) |cur_id| break :blk (cur_id == id);
            break :blk false;
        } else false;
        if (!is_self) {
            users_mod.deleteUserById(database, id) catch |err| {
                std.debug.print("Delete user error: {}\n", .{err});
            };
        }
    } else |_| {}

    request.respond("", .{
        .status = .found,
        .extra_headers = &.{
            .{ .name = "location", .value = "/admin/users" },
        },
    }) catch return;
}

/// Handles POST /admin/users/toggle-role
pub fn handleToggleRolePost(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    current_username: []const u8,
    expected_csrf: ?[security.CSRF_TOKEN_HEX_LEN]u8,
    body_buf: *[8192]u8,
) !void {
    const csrf_hdr_owned = if (security.extractCsrfHeader(request)) |h| try allocator.dupe(u8, h) else null;
    defer if (csrf_hdr_owned) |h| allocator.free(h);

    const body = try utils.readRequestBody(request, allocator, body_buf);
    defer allocator.free(body);

    if (expected_csrf) |csrf| {
        if (!security.verifyFormOrHeaderCsrf(csrf_hdr_owned, body, csrf)) {
            request.respond("403 Forbidden: Invalid CSRF token", .{ .status = .forbidden }) catch return;
            return;
        }
    }

    const user_id_str = utils.getFormValue(body, "user_id") orelse "";
    if (std.fmt.parseInt(i64, user_id_str, 10)) |id| {
        const is_self = if (database.catalog) |cat| blk: {
            if (cat.getUserId(current_username)) |cur_id| break :blk (cur_id == id);
            break :blk false;
        } else false;
        if (!is_self) {
            users_mod.toggleAdminRole(database, id) catch |err| {
                std.debug.print("Toggle role error: {}\n", .{err});
            };
        }
    } else |_| {}

    request.respond("", .{
        .status = .found,
        .extra_headers = &.{
            .{ .name = "location", .value = "/admin/users" },
        },
    }) catch return;
}

/// Handles POST /admin/users/reset-password
pub fn handleResetPasswordPost(
    request: *std.http.Server.Request,
    allocator: std.mem.Allocator,
    database: *db_mod.Database,
    io: std.Io,
    expected_csrf: ?[security.CSRF_TOKEN_HEX_LEN]u8,
    body_buf: *[8192]u8,
) !void {
    const csrf_hdr_owned = if (security.extractCsrfHeader(request)) |h| try allocator.dupe(u8, h) else null;
    defer if (csrf_hdr_owned) |h| allocator.free(h);

    const body = try utils.readRequestBody(request, allocator, body_buf);
    defer allocator.free(body);

    if (expected_csrf) |csrf| {
        if (!security.verifyFormOrHeaderCsrf(csrf_hdr_owned, body, csrf)) {
            request.respond("403 Forbidden: Invalid CSRF token", .{ .status = .forbidden }) catch return;
            return;
        }
    }

    const user_id_str = utils.getFormValue(body, "user_id") orelse "";
    const new_pwd_enc = utils.getFormValue(body, "new_password") orelse "";

    const new_password = try utils.urlDecode(allocator, new_pwd_enc);
    defer allocator.free(new_password);

    if (new_password.len > 0) {
        if (std.fmt.parseInt(i64, user_id_str, 10)) |id| {
            users_mod.resetUserPassword(database, io, id, new_password) catch |err| {
                std.debug.print("Reset password error: {}\n", .{err});
            };
        } else |_| {}
    }

    request.respond("", .{
        .status = .found,
        .extra_headers = &.{
            .{ .name = "location", .value = "/admin/users" },
        },
    }) catch return;
}

