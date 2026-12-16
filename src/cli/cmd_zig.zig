const std = @import("std");
const builtin = @import("builtin");
const main_mod = @import("main.zig");

const download_index_url = "https://ziglang.org/download/index.json";

pub fn run(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try usage(ctx);
        return;
    }

    const sub = args[0];
    if (std.mem.eql(u8, sub, "install")) {
        const version = if (args.len > 1) args[1] else default_version;
        try install(ctx, version);
    } else if (std.mem.eql(u8, sub, "use")) {
        if (args.len < 2) {
            try ctx.out.eprint("zilu zig use: missing version\n", .{});
            return error.MissingVersion;
        }
        try use(ctx, args[1]);
    } else if (std.mem.eql(u8, sub, "list")) {
        try list(ctx);
    } else {
        try ctx.out.eprint("zilu zig: unknown subcommand '{s}'\n", .{sub});
        try usage(ctx);
        return error.UnknownSubcommand;
    }
}

fn usage(ctx: *main_mod.Ctx) !void {
    try ctx.out.print(
        \\Usage:
        \\  zilu zig install <version>   Download and unpack a Zig toolchain
        \\  zilu zig use <version>       Select the active toolchain
        \\  zilu zig list                List installed toolchains
        \\
    , .{});
}

/// 默认工具链版本 —— 编译 zilu 库本身用的版本。
pub const default_version = "0.17.1";

fn targetKey(arena: std.mem.Allocator) ![]const u8 {
    const arch = switch (builtin.target.cpu.arch) {
        .aarch64 => "aarch64",
        .x86_64 => "x86_64",
        else => return error.UnsupportedTarget,
    };

    const os_name = switch (builtin.target.os.tag) {
        .macos => "macos",
        .linux => "linux",
        .windows => "windows",
        else => return error.UnsupportedTarget,
    };

    return try std.fmt.allocPrint(arena, "{s}-{s}", .{ arch, os_name });
}

fn install(ctx: *main_mod.Ctx, version: []const u8) !void {
    const key = try targetKey(ctx.arena);
    const url = try resolveTarball(ctx, version, key);

    try std.Io.Dir.cwd().createDirPath(ctx.io, ctx.paths.cache);
    try std.Io.Dir.cwd().createDirPath(ctx.io, ctx.paths.toolchains);

    const archive_name = try std.fmt.allocPrint(ctx.arena, "zig-{s}-{s}.tar.xz", .{ version, key });
    const archive_path = try std.fs.path.join(ctx.arena, &.{ ctx.paths.cache, archive_name });

    try ctx.out.print("zilu: downloading {s}\n", .{url});
    const bytes = try fetch(ctx, url);
    defer ctx.gpa.free(bytes);
    try std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = archive_path, .data = bytes });

    const dest = try std.fs.path.join(ctx.arena, &.{ ctx.paths.toolchains, try std.fmt.allocPrint(ctx.arena, "zig-{s}", .{version}) });
    try std.Io.Dir.cwd().createDirPath(ctx.io, dest);
    try extractTarXz(ctx, archive_path, dest);

    try ctx.out.print("zilu: zig {s} installed into {s}\n", .{ version, dest });
}

fn use(ctx: *main_mod.Ctx, version: []const u8) !void {
    const dest = try std.fs.path.join(ctx.arena, &.{ ctx.paths.toolchains, try std.fmt.allocPrint(ctx.arena, "zig-{s}", .{version}) });

    var dir = std.Io.Dir.cwd().openDir(ctx.io, dest, .{}) catch {
        try ctx.out.eprint("zilu: zig {s} is not installed (run `zilu zig install {s}` first)\n", .{ version, version });
        return error.ToolchainNotInstalled;
    };
    dir.close(ctx.io);

    try ctx.paths.setActiveZigVersion(ctx.arena, ctx.io, version);
    try ctx.out.print("zilu: active zig toolchain is now {s}\n", .{version});
}

fn list(ctx: *main_mod.Ctx) !void {
    const active = (try ctx.paths.activeZigVersion(ctx.arena, ctx.io)) orelse "";

    var dir = std.Io.Dir.cwd().openDir(ctx.io, ctx.paths.toolchains, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => {
            try ctx.out.print("no toolchains installed\n", .{});
            return;
        },
        else => return err,
    };
    defer dir.close(ctx.io);

    var it = dir.iterate();
    while (try it.next(ctx.io)) |entry| {
        if (entry.kind != .directory) continue;
        if (!std.mem.startsWith(u8, entry.name, "zig-")) continue;

        const version = entry.name["zig-".len..];
        const marker = if (std.mem.eql(u8, version, active)) "*" else " ";
        try ctx.out.print("{s} {s}\n", .{ marker, version });
    }
}

/// 从官方下载索引里找对应平台压缩包地址。
/// 索引的顶层键就是版本号，没有再套一层 versions。
fn resolveTarball(ctx: *main_mod.Ctx, version: []const u8, key: []const u8) ![]const u8 {
    const body = try fetch(ctx, download_index_url);
    defer ctx.gpa.free(body);

    var parsed = try std.json.parseFromSlice(std.json.Value, ctx.arena, body, .{});
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |o| o,
        else => return error.BadDownloadIndex,
    };

    const entry = switch (root.get(version) orelse return error.NoSuchZigVersion) {
        .object => |o| o,
        else => return error.BadDownloadIndex,
    };

    const target = switch (entry.get(key) orelse return error.NoSuchZigTarget) {
        .object => |o| o,
        else => return error.BadDownloadIndex,
    };

    const tarball = target.get("tarball") orelse return error.NoTarballForTarget;
    return switch (tarball) {
        .string => |s| s,
        else => return error.BadDownloadIndex,
    };
}

fn fetch(ctx: *main_mod.Ctx, url: []const u8) ![]u8 {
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
        try ctx.out.eprint("zilu: {s} returned {d}\n", .{ url, @intFromEnum(res.status) });
        return error.HttpStatus;
    }

    return body.toOwnedSlice();
}

fn extractTarXz(ctx: *main_mod.Ctx, archive: []const u8, dest: []const u8) !void {
    var file = try std.Io.Dir.cwd().openFile(ctx.io, archive, .{});
    defer file.close(ctx.io);

    var read_buf: [64 * 1024]u8 = undefined;
    var file_reader = file.reader(ctx.io, &read_buf);

    var xz = try std.compress.xz.Decompress.init(&file_reader.interface, ctx.gpa, &.{});
    defer xz.deinit();

    var dir = try std.Io.Dir.cwd().openDir(ctx.io, dest, .{ .iterate = true });
    defer dir.close(ctx.io);

    // Zig 的压缩包顶层有一层 zig-<version>-<target>/，剥掉它。
    try std.tar.extract(ctx.io, dir, &xz.reader, .{ .strip_components = 1 });
}
