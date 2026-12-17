//! 网络与解压 —— pm 与 zulu-rock 共用。

const std = @import("std");

/// 取一个 URL 的内容。
pub fn fetch(ctx: anytype, url: []const u8) ![]u8 {
    var client: std.http.Client = .{ .allocator = ctx.gpa, .io = ctx.io };
    defer client.deinit();

    var body: std.Io.Writer.Allocating = .init(ctx.gpa);
    defer body.deinit();

    const res = try client.fetch(.{
        .location = .{ .url = url },
        .method = .GET,
        .response_writer = &body.writer,
    });

    if (res.status != .ok) {
        try ctx.out.eprint("zilu: {s} 返回 {d}\n", .{ url, @intFromEnum(res.status) });
        return error.HttpStatus;
    }

    return body.toOwnedSlice();
}

/// 解一个 tar.gz 到目录。
///
/// 只支持 tar.gz —— luarocks 的源码包九成是它；
/// zip 与 git 以后再说。
pub fn extractTarGz(ctx: anytype, archive: []const u8, dest: []const u8) !void {
    var src: std.Io.Reader = .fixed(archive);

    // 这块 buffer 是解压的窗口 —— 用完要还回去
    const buffer = try ctx.gpa.alloc(u8, 1 << 20);
    defer ctx.gpa.free(buffer);

    var decomp: std.compress.flate.Decompress = .init(&src, .gzip, buffer);

    var dir = try std.Io.Dir.cwd().createDirPathOpen(ctx.io, dest, .{});
    defer dir.close(ctx.io);

    try std.tar.extract(ctx.io, dir, &decomp.reader, .{});
}

/// 把一个文件复制到另一个地方。
pub fn copyFile(ctx: anytype, from: []const u8, to: []const u8) !void {
    if (std.fs.path.dirname(to)) |dir| try std.Io.Dir.cwd().createDirPath(ctx.io, dir);

    const data = try std.Io.Dir.cwd().readFileAlloc(ctx.io, from, ctx.gpa, .limited(256 * 1024 * 1024));
    defer ctx.gpa.free(data);

    try std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = to, .data = data });
}
