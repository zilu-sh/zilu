//! zilu pm —— 包管理器的命令。
//!
//! 这一层是"zilu pm == luarocks"的落地：能找包、能装包、能列、能卸。
//! 装的是**预编译二进制**（GitHub Release）—— 用户不需要编译器。
//!
//! 包的来源有两种：
//!   - `zilu install zilu-csv`      —— 名字，先在注册表里查
//!   - `zilu install owner/repo`    —— 直接给仓库
//!
//! 产物在 Release 里按平台分档：一个档里装着这个库在各 Lua 版本下的 .so。

const std = @import("std");
const builtin = @import("builtin");
const main_mod = @import("main.zig");

/// 注册表放在核心仓里（私有）。私有仓的 raw 地址不带 token 是 404，
/// 所以走 API 的 contents 接口，用 Accept 头要原始内容。
const registry_url = "https://api.github.com/repos/zilu-sh/zilu/contents/registry.json";

/// GitHub 的 token：环境变量优先，否则问 gh。
fn githubToken(ctx: *main_mod.Ctx) ?[]const u8 {
    if (ctx.environ.get("GH_TOKEN")) |token| return token;
    if (ctx.environ.get("GITHUB_TOKEN")) |token| return token;

    const result = std.process.run(ctx.gpa, ctx.io, .{ .argv = &.{ "gh", "auth", "token" } }) catch return null;
    defer ctx.gpa.free(result.stdout);
    if (!result.term.success()) return null;

    const token = std.mem.trim(u8, result.stdout, " \t\r\n");
    if (token.len == 0) return null;
    return ctx.arena.dupe(u8, token) catch null;
}

pub fn run(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try usage(ctx);
        return;
    }

    const sub = args[0];
    if (std.mem.eql(u8, sub, "list")) return list(ctx);
    if (std.mem.eql(u8, sub, "search")) return search(ctx, args[1..]);
    if (std.mem.eql(u8, sub, "install")) return install(ctx, args[1..]);
    if (std.mem.eql(u8, sub, "remove")) return remove(ctx, args[1..]);
    if (std.mem.eql(u8, sub, "help") or std.mem.eql(u8, sub, "--help")) return usage(ctx);

    try ctx.out.eprint("zilu: 未知的子命令 '{s}'\n\n", .{sub});
    try usage(ctx);
    return error.UnknownSubcommand;
}

fn usage(ctx: *main_mod.Ctx) !void {
    try ctx.out.print(
        \\Usage:
        \\  zilu install <包>...      装包（优先预编译二进制）
        \\  zilu remove <包>...       卸包
        \\  zilu list                 列已装的包
        \\  zilu search <词>          搜包
        \\
    , .{});
}

// ---------- 注册表 ----------

const Package = struct {
    name: []const u8,
    repo: []const u8,
    version: []const u8,
    description: []const u8,
};

fn fetchRegistry(ctx: *main_mod.Ctx) ![]Package {
    const body = try fetch(ctx, registry_url);
    defer ctx.gpa.free(body);

    var parsed = try std.json.parseFromSlice(std.json.Value, ctx.arena, body, .{});
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |o| o,
        else => return error.BadRegistry,
    };
    const items = switch (root.get("packages") orelse return error.BadRegistry) {
        .array => |a| a,
        else => return error.BadRegistry,
    };

    var packages: std.ArrayList(Package) = .empty;
    for (items.items) |item| {
        const obj = switch (item) {
            .object => |o| o,
            else => continue,
        };
        const name = switch (obj.get("name") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        const repo = switch (obj.get("repo") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        const version = switch (obj.get("version") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        const description = switch (obj.get("description") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        try packages.append(ctx.arena, .{
            .name = name,
            .repo = repo,
            .version = version,
            .description = description,
        });
    }

    return packages.toOwnedSlice(ctx.arena);
}

/// `zilu search <词>`
fn search(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    const packages = try fetchRegistry(ctx);
    const term = if (args.len > 0) args[0] else "";

    var found: usize = 0;
    for (packages) |package| {
        if (term.len > 0 and
            std.mem.indexOf(u8, package.name, term) == null and
            std.mem.indexOf(u8, package.description, term) == null) continue;

        try ctx.out.print("{s: <16} {s: <24} {s}\n", .{
            package.name,
            package.repo,
            package.description,
        });
        found += 1;
    }

    if (found == 0) {
        try ctx.out.print("没找到与 '{s}' 相关的包\n", .{term});
    }
}

/// `zilu list`
fn list(ctx: *main_mod.Ctx) !void {
    const packages_dir = ctx.paths.packages;

    var dir = std.Io.Dir.cwd().openDir(ctx.io, packages_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => {
            try ctx.out.print("还没装过包（{s}）\n", .{packages_dir});
            return;
        },
        else => return err,
    };
    defer dir.close(ctx.io);

    var found: usize = 0;
    var it = dir.iterate();
    while (try it.next(ctx.io)) |entry| {
        if (entry.kind != .directory) continue;

        const manifest_path = try std.fs.path.join(ctx.arena, &.{ packages_dir, entry.name, "zilu.toml" });
        const text = std.Io.Dir.cwd().readFileAlloc(ctx.io, manifest_path, ctx.arena, .limited(64 * 1024)) catch continue;

        const parsed = std.json.parseFromSlice(std.json.Value, ctx.arena, text, .{}) catch continue;
        const obj = switch (parsed.value) {
            .object => |o| o,
            else => continue,
        };
        const name = switch (obj.get("name") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        const version = switch (obj.get("version") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        const repo = switch (obj.get("repo") orelse continue) {
            .string => |s| s,
            else => continue,
        };

        try ctx.out.print("{s: <16} {s: <10} {s}\n", .{ name, version, repo });
        found += 1;
    }

    if (found == 0) {
        try ctx.out.print("还没装过包\n", .{});
    }
}

/// `zilu remove <包>...`
fn remove(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try ctx.out.eprint("zilu remove: 要给包名\n", .{});
        return error.MissingPackage;
    }

    for (args) |name| {
        const dir = try std.fs.path.join(ctx.arena, &.{ ctx.paths.packages, name });
        std.Io.Dir.cwd().deleteTree(ctx.io, dir) catch |err| {
            try ctx.out.eprint("zilu: 卸不掉 {s}: {t}\n", .{ name, err });
            continue;
        };
        try ctx.out.print("zilu: 卸掉了 {s}\n", .{name});
    }
}

// ---------- 安装 ----------

/// 当前平台的标签：Release 里的资产名用它挑。
fn platformTag() []const u8 {
    const os_name = switch (builtin.os.tag) {
        .macos => "macos",
        .linux => "linux",
        .windows => "windows",
        else => "unknown",
    };
    const arch = switch (builtin.cpu.arch) {
        .aarch64 => "aarch64",
        .x86_64 => "x86_64",
        else => "unknown",
    };
    return os_name ++ "-" ++ arch;
}

/// `zilu install <包>...`
fn install(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try ctx.out.eprint("zilu install: 要给包名\n", .{});
        return error.MissingPackage;
    }

    const packages = try fetchRegistry(ctx);

    for (args) |wanted| {
        // 名字 → 注册表；带斜杠的当仓库直接用
        var repo: []const u8 = undefined;
        var version: ?[]const u8 = null;
        var name: []const u8 = wanted;

        if (std.mem.indexOf(u8, wanted, "/") != null) {
            repo = wanted;
        } else {
            var found = false;
            for (packages) |package| {
                if (std.mem.eql(u8, package.name, wanted)) {
                    repo = package.repo;
                    version = package.version;
                    name = package.name;
                    found = true;
                    break;
                }
            }
            if (!found) {
                try ctx.out.eprint("zilu: 注册表里没有 '{s}'（zilu search {s} 看看有什么）\n", .{ wanted, wanted });
                continue;
            }
        }

        try installFromRelease(ctx, name, repo, version);
    }
}

fn installFromRelease(ctx: *main_mod.Ctx, name: []const u8, repo: []const u8, version: ?[]const u8) !void {
    // 找 Release：指定版本就用那个 tag，否则用 latest
    const api_url = if (version) |v|
        try std.fmt.allocPrint(ctx.arena, "https://api.github.com/repos/{s}/releases/tags/v{s}", .{ repo, v })
    else
        try std.fmt.allocPrint(ctx.arena, "https://api.github.com/repos/{s}/releases/latest", .{repo});

    try ctx.out.print("zilu: 找 {s} 的发布版…\n", .{repo});

    const body = try fetch(ctx, api_url);
    defer ctx.gpa.free(body);

    var parsed = try std.json.parseFromSlice(std.json.Value, ctx.arena, body, .{});
    defer parsed.deinit();

    const release = switch (parsed.value) {
        .object => |o| o,
        else => return error.BadRelease,
    };

    const release_version = switch (release.get("tag_name") orelse return error.BadRelease) {
        .string => |s| s,
        else => return error.BadRelease,
    };
    const assets = switch (release.get("assets") orelse return error.BadRelease) {
        .array => |a| a,
        else => return error.BadRelease,
    };

    const platform = platformTag();

    // 挑资产：名字里带平台标签
    var asset_url: ?[]const u8 = null;
    var asset_name: []const u8 = "";
    for (assets.items) |asset| {
        const obj = switch (asset) {
            .object => |o| o,
            else => continue,
        };
        const asset_name_value = switch (obj.get("name") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        if (std.mem.indexOf(u8, asset_name_value, platform) == null) continue;
        const url = switch (obj.get("browser_download_url") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        asset_url = url;
        asset_name = asset_name_value;
        break;
    }

    const url = asset_url orelse {
        try ctx.out.eprint("zilu: {s} 的发布版里没有 {s} 的产物\n", .{ repo, platform });
        return error.NoAssetForPlatform;
    };

    try ctx.out.print("zilu: 下载 {s}\n", .{asset_name});
    const archive = try fetch(ctx, url);
    defer ctx.gpa.free(archive);

    // 解开：里面是 5.1/ 5.4/ luau/ 三个目录
    const staging = try std.fs.path.join(ctx.arena, &.{ ctx.paths.cache, name });
    std.Io.Dir.cwd().deleteTree(ctx.io, staging) catch {};
    try std.Io.Dir.cwd().createDirPath(ctx.io, staging);

    try extractTarGz(ctx, archive, staging);

    // 落到该去的地方
    const package_dir = try std.fs.path.join(ctx.arena, &.{ ctx.paths.packages, name });
    try std.Io.Dir.cwd().createDirPath(ctx.io, package_dir);

    try installFlavor(ctx, staging, "5.1", "5.1");
    try installFlavor(ctx, staging, "5.4", "5.4");
    try installFlavor(ctx, staging, "luau", "luau");

    const manifest = try std.fmt.allocPrint(ctx.arena,
        \\{{
        \\  "name": "{s}",
        \\  "version": "{s}",
        \\  "repo": "{s}",
        \\  "asset": "{s}"
        \\}}
        \\
    , .{ name, release_version, repo, asset_name });
    try std.Io.Dir.cwd().writeFile(ctx.io, .{
        .sub_path = try std.fs.path.join(ctx.arena, &.{ package_dir, "zilu.toml" }),
        .data = manifest,
    });

    try ctx.out.print("zilu: 装好了 {s} {s}\n", .{ name, release_version });
}

/// 把某一档（5.1 / 5.4 / luau）里的文件放到对应位置。
fn installFlavor(
    ctx: *main_mod.Ctx,
    staging: []const u8,
    flavor: []const u8,
    dest_flavor: []const u8,
) !void {
    const src = try std.fs.path.join(ctx.arena, &.{ staging, flavor });
    _ = std.Io.Dir.cwd().statFile(ctx.io, src, .{}) catch return;

    // 普通 Lua 装到 luarocks 的目录（Lua 默认 cpath 里有），Luau 装到 ~/.zilu/luau
    const dest_root = if (std.mem.eql(u8, dest_flavor, "luau"))
        try std.fs.path.join(ctx.arena, &.{ ctx.paths.root, "luau" })
    else
        try std.fs.path.join(ctx.arena, &.{ ctx.paths.root, "lib", "lua", dest_flavor });

    var dir = std.Io.Dir.cwd().openDir(ctx.io, src, .{ .iterate = true }) catch return;
    defer dir.close(ctx.io);

    var it = dir.iterate();
    while (try it.next(ctx.io)) |entry| {
        if (entry.kind != .directory and entry.kind != .file) continue;
        const from = try std.fs.path.join(ctx.arena, &.{ src, entry.name });
        const to = try std.fs.path.join(ctx.arena, &.{ dest_root, entry.name });
        try copyPath(ctx, from, to);
    }
}

fn copyPath(ctx: *main_mod.Ctx, from: []const u8, to: []const u8) !void {
    const stat = std.Io.Dir.cwd().statFile(ctx.io, from, .{}) catch return;

    if (stat.kind == .directory) {
        try std.Io.Dir.cwd().createDirPath(ctx.io, to);
        var dir = std.Io.Dir.cwd().openDir(ctx.io, from, .{ .iterate = true }) catch return;
        defer dir.close(ctx.io);
        var it = dir.iterate();
        while (try it.next(ctx.io)) |entry| {
            try copyPath(ctx, try std.fs.path.join(ctx.arena, &.{ from, entry.name }), try std.fs.path.join(ctx.arena, &.{ to, entry.name }));
        }
        return;
    }

    const data = std.Io.Dir.cwd().readFileAlloc(ctx.io, from, ctx.gpa, .limited(256 * 1024 * 1024)) catch return;
    defer ctx.gpa.free(data);

    if (std.fs.path.dirname(to)) |dir| try std.Io.Dir.cwd().createDirPath(ctx.io, dir);
    try std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = to, .data = data });
}

/// 解开 .tar.gz
fn extractTarGz(ctx: *main_mod.Ctx, archive: []const u8, dest: []const u8) !void {
    var file = try std.Io.Dir.cwd().createFile(ctx.io, try std.fs.path.join(ctx.arena, &.{ ctx.paths.cache, "tmp.tar.gz" }), .{});
    defer file.close(ctx.io);
    try file.writeStreamingAll(ctx.io, archive);

    var read_file = try std.Io.Dir.cwd().openFile(ctx.io, try std.fs.path.join(ctx.arena, &.{ ctx.paths.cache, "tmp.tar.gz" }), .{});
    defer read_file.close(ctx.io);

    var buffer: [64 * 1024]u8 = undefined;
    var reader = read_file.reader(ctx.io, &buffer);

    var gz = std.compress.flate.Decompress.init(&reader.interface, .gzip, &.{});

    var dir = try std.Io.Dir.cwd().openDir(ctx.io, dest, .{ .iterate = true });
    defer dir.close(ctx.io);

    try std.tar.extract(ctx.io, dir, &gz.reader, .{});
}

// ---------- HTTP ----------

fn fetch(ctx: *main_mod.Ctx, url: []const u8) ![]u8 {
    var client: std.http.Client = .{ .allocator = ctx.gpa, .io = ctx.io };
    defer client.deinit();

    var body: std.Io.Writer.Allocating = .init(ctx.gpa);
    defer body.deinit();

    var headers: std.http.Client.Request.Headers = .{};
    if (githubToken(ctx)) |token| {
        headers.authorization = .{ .override = try std.fmt.allocPrint(ctx.arena, "Bearer {s}", .{token}) };
    }

    // contents 接口默认返回 JSON，加这个头要原始内容
    var extra: [1]std.http.Header = undefined;
    var extra_count: usize = 0;
    if (std.mem.indexOf(u8, url, "/contents/") != null) {
        extra[extra_count] = .{ .name = "Accept", .value = "application/vnd.github.raw" };
        extra_count += 1;
    }

    const res = try client.fetch(.{
        .location = .{ .url = url },
        .method = .GET,
        .response_writer = &body.writer,
        .headers = headers,
        .extra_headers = extra[0..extra_count],
    });

    if (res.status != .ok) {
        try ctx.out.eprint("zilu: {s} 返回 {d}\n", .{ url, @intFromEnum(res.status) });
        return error.HttpStatus;
    }

    return body.toOwnedSlice();
}
