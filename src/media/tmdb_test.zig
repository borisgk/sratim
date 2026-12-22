const std = @import("std");
const tmdb = @import("tmdb.zig");

test "parseYearAndCleanName tests" {
    const allocator = std.testing.allocator;

    {
        const res = try tmdb.parseYearAndCleanName(allocator, "Inception (2010)");
        defer allocator.free(res.clean);
        defer if (res.year) |y| allocator.free(y);
        try std.testing.expectEqualStrings("Inception", res.clean);
        try std.testing.expectEqualStrings("2010", res.year.?);
    }

    {
        const res = try tmdb.parseYearAndCleanName(allocator, "Inception.2010.1080p");
        defer allocator.free(res.clean);
        defer if (res.year) |y| allocator.free(y);
        try std.testing.expectEqualStrings("Inception", res.clean);
        try std.testing.expectEqualStrings("2010", res.year.?);
    }

    {
        const res = try tmdb.parseYearAndCleanName(allocator, "Inception");
        defer allocator.free(res.clean);
        defer if (res.year) |y| allocator.free(y);
        try std.testing.expectEqualStrings("Inception", res.clean);
        try std.testing.expect(res.year == null);
    }
}

test "MED-01: isValidTmdbImagePath rejects traversal and URL injection" {
    try std.testing.expect(tmdb.images.isValidTmdbImagePath("/abc123_DEF-4.jpg"));
    try std.testing.expect(!tmdb.images.isValidTmdbImagePath(""));
    try std.testing.expect(!tmdb.images.isValidTmdbImagePath("/"));
    try std.testing.expect(!tmdb.images.isValidTmdbImagePath("abc123.jpg"));
    try std.testing.expect(!tmdb.images.isValidTmdbImagePath("/../etc/passwd"));
    try std.testing.expect(!tmdb.images.isValidTmdbImagePath("/a/b.jpg"));
    try std.testing.expect(!tmdb.images.isValidTmdbImagePath("/abc.jpg?foo=bar"));
    try std.testing.expect(!tmdb.images.isValidTmdbImagePath("/abc.jpg#frag"));
}

test "MED-19: parseYearAndCleanName preserves year-titled movies (1917, 2001, Blade Runner 2049)" {
    const allocator = std.testing.allocator;

    {
        const res = try tmdb.parseYearAndCleanName(allocator, "1917");
        defer allocator.free(res.clean);
        defer if (res.year) |y| allocator.free(y);
        try std.testing.expectEqualStrings("1917", res.clean);
        try std.testing.expect(res.year == null);
    }

    {
        const res = try tmdb.parseYearAndCleanName(allocator, "1917 (2019)");
        defer allocator.free(res.clean);
        defer if (res.year) |y| allocator.free(y);
        try std.testing.expectEqualStrings("1917", res.clean);
        try std.testing.expectEqualStrings("2019", res.year.?);
    }

    {
        const res = try tmdb.parseYearAndCleanName(allocator, "2001 A Space Odyssey (1968)");
        defer allocator.free(res.clean);
        defer if (res.year) |y| allocator.free(y);
        try std.testing.expectEqualStrings("2001 A Space Odyssey", res.clean);
        try std.testing.expectEqualStrings("1968", res.year.?);
    }

    {
        const res = try tmdb.parseYearAndCleanName(allocator, "Blade Runner 2049 (2017)");
        defer allocator.free(res.clean);
        defer if (res.year) |y| allocator.free(y);
        try std.testing.expectEqualStrings("Blade Runner 2049", res.clean);
        try std.testing.expectEqualStrings("2017", res.year.?);
    }
}
