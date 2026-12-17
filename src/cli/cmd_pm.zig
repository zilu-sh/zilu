//! zilu pm —— 包管理器的命令。
//!
//! 这一层是"zilu pm == luarocks"的落地：能找包、能装包、能列、能卸。
//!
//! 产物在 **Cloudflare R2**，由 Worker 挂在 `zilu.ljh.sh` 上提供：
//!
//!   GET /index.json                     索引：有哪些模块、哪些平台的产物
//!   GET /zilu/<模块>/<产物>              产物
//!
//! 装的是**预编译二进制** —— 用户不需要编译器。

const std = @import("std");
const builtin = @import("builtin");
const main_mod = @import("main.zig");
const luaflag = @import("luaflag.zig");

/// 默认从 zilu.ljh.sh 取。ZILU_INDEX_URL 可以指到别处 —— 自建镜像、测试都用得上。
fn indexUrl(ctx: *main_mod.Ctx) []const u8 {
    if (ctx.environ.get("ZILU_INDEX_URL")) |url| return url;
    return "https://zilu.ljh.sh/index.json";
}

fn downloadBase(ctx: *main_mod.Ctx) []const u8 {
    if (ctx.environ.get("ZILU_DOWNLOAD_BASE")) |url| return url;
    return "https://zilu.ljh.sh/";
}

pub fn run(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try usage(ctx);
        return;
    }

    const sub = args[0];
    if (std.mem.eql(u8, sub, "ls")) return list(ctx);
    if (std.mem.eql(u8, sub, "search")) return search(ctx, args[1..]);
    if (std.mem.eql(u8, sub, "add")) return install(ctx, args[1..]);
    if (std.mem.eql(u8, sub, "rm")) return remove(ctx, args[1..]);
    if (std.mem.eql(u8, sub, "help") or std.mem.eql(u8, sub, "--help")) return usage(ctx);

    try ctx.out.eprint("zilu pm: 未知的子命令 '{s}'\n\n", .{sub});
    try usage(ctx);
    return error.UnknownSubcommand;
}

fn usage(ctx: *main_mod.Ctx) !void {
    try ctx.out.print(
        \\Usage:
        \\  zilu pm ls               列已装的包
        \\  zilu pm add <包>...      装包（预编译二进制）
        \\  zilu pm rm <包>...       卸包
        \\  zilu pm search <词>      搜包
        \\  zilu pm add --lua54 <包>  只装某个 Lua 版本的产物（默认 luau）
        \\  zilu pm add --all <包>     装该平台的全部产物
        \\
    , .{});
}

// ---------- 索引 ----------

const Artifact = struct {
    flavor: []const u8,
    os: []const u8,
    arch: []const u8,
    /// 动态库的扩展名 —— 普通 Lua 是 .so，Windows 是 .dll，Luau 在 macOS 上是 .dylib
    ext: []const u8,
    /// 产物在 R2 上的位置（tar.xz）
    path: []const u8,
};

const Module = struct {
    name: []const u8,
    package: []const u8,
    version: []const u8,
    description: []const u8,
    files: []Artifact,
};

fn fetchIndex(ctx: *main_mod.Ctx) ![]Module {
    const body = try fetch(ctx, indexUrl(ctx));
    defer ctx.gpa.free(body);

    var parsed = try std.json.parseFromSlice(std.json.Value, ctx.arena, body, .{});
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |o| o,
        else => return error.BadIndex,
    };
    const items = switch (root.get("modules") orelse return error.BadIndex) {
        .array => |a| a,
        else => return error.BadIndex,
    };

    var modules: std.ArrayList(Module) = .empty;
    for (items.items) |item| {
        const obj = switch (item) {
            .object => |o| o,
            else => continue,
        };
        const name = switch (obj.get("name") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        const package = switch (obj.get("package") orelse continue) {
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

        var files: std.ArrayList(Artifact) = .empty;
        const file_items = switch (obj.get("files") orelse continue) {
            .array => |a| a,
            else => continue,
        };
        for (file_items.items) |file_item| {
            const file_obj = switch (file_item) {
                .object => |o| o,
                else => continue,
            };
            const flavor = switch (file_obj.get("flavor") orelse continue) {
                .string => |s| s,
                else => continue,
            };
            const os_name = switch (file_obj.get("os") orelse continue) {
                .string => |s| s,
                else => continue,
            };
            const arch = switch (file_obj.get("arch") orelse continue) {
                .string => |s| s,
                else => continue,
            };
            const path = switch (file_obj.get("path") orelse continue) {
                .string => |s| s,
                else => continue,
            };
            const ext = switch (file_obj.get("ext") orelse continue) {
                .string => |s| s,
                else => continue,
            };
            try files.append(ctx.arena, .{
                .flavor = flavor,
                .os = os_name,
                .arch = arch,
                .ext = ext,
                .path = path,
            });
        }

        try modules.append(ctx.arena, .{
            .name = name,
            .package = package,
            .version = version,
            .description = description,
            .files = try files.toOwnedSlice(ctx.arena),
        });
    }

    return modules.toOwnedSlice(ctx.arena);
}

/// `zilu pm search <词>`
fn search(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    const modules = try fetchIndex(ctx);
    const term = if (args.len > 0) args[0] else "";

    var found: usize = 0;
    for (modules) |module| {
        if (term.len > 0 and
            std.mem.indexOf(u8, module.name, term) == null and
            std.mem.indexOf(u8, module.description, term) == null) continue;

        try ctx.out.print("{s: <16} {s: <10} {s}\n", .{
            module.package,
            module.version,
            module.description,
        });
        found += 1;
    }

    if (found == 0) {
        try ctx.out.print("没找到与 '{s}' 相关的包\n", .{term});
    }
}

/// `zilu pm ls`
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
        const source = switch (obj.get("source") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        const flavors = switch (obj.get("flavors") orelse continue) {
            .array => |a| a,
            else => continue,
        };

        var flavor_text: std.ArrayList(u8) = .empty;
        for (flavors.items, 0..) |item, i| {
            if (i > 0) try flavor_text.appendSlice(ctx.arena, " ");
            const value = switch (item) {
                .string => |v| v,
                else => continue,
            };
            try flavor_text.appendSlice(ctx.arena, value);
        }

        try ctx.out.print("{s: <16} {s: <10} {s: <16} {s}\n", .{ name, version, flavor_text.items, source });
        found += 1;
    }

    if (found == 0) {
        try ctx.out.print("还没装过包\n", .{});
    }
}

/// `zilu pm rm <包>...`
fn remove(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try ctx.out.eprint("zilu remove: 要给包名\n", .{});
        return error.MissingPackage;
    }

    for (args) |name| {
        const dir = try std.fs.path.join(ctx.arena, &.{ ctx.paths.packages, name });

        // 先按清单里的路径清产物 —— 只删包目录的话，装到 lib/lua/… 里的还留着
        const manifest_path = try std.fs.path.join(ctx.arena, &.{ dir, "zilu.toml" });
        const text = std.Io.Dir.cwd().readFileAlloc(ctx.io, manifest_path, ctx.arena, .limited(256 * 1024)) catch null;
        if (text) |manifest_text| {
            if (std.json.parseFromSlice(std.json.Value, ctx.arena, manifest_text, .{})) |parsed| {
                const obj = switch (parsed.value) {
                    .object => |o| o,
                    else => continue,
                };
                const paths = switch (obj.get("paths") orelse continue) {
                    .array => |a| a,
                    else => continue,
                };
                for (paths.items) |item| {
                    const path = switch (item) {
                        .string => |v| v,
                        else => continue,
                    };
                    std.Io.Dir.cwd().deleteFile(ctx.io, path) catch {};
                }
            } else |_| {}
        }

        std.Io.Dir.cwd().deleteTree(ctx.io, dir) catch |err| {
            try ctx.out.eprint("zilu: 卸不掉 {s}: {t}\n", .{ name, err });
            continue;
        };
        try ctx.out.print("zilu: 卸掉了 {s}\n", .{name});
    }
}

// ---------- 安装 ----------

fn hostOs() []const u8 {
    return switch (builtin.os.tag) {
        .macos => "macos",
        .linux => "linux",
        .windows => "windows",
        else => "unknown",
    };
}

fn hostArch() []const u8 {
    return switch (builtin.cpu.arch) {
        .aarch64 => "aarch64",
        .x86_64 => "x86_64",
        else => "unknown",
    };
}

/// `zilu pm add <包>... [--lua=<版本>]`
///
/// Lua 版本默认**全装**：pm 是个独立二进制，不知道机器上有哪个 Lua，
/// 而版本本来是**宿主的属性**（谁 require 谁就要那份）。
/// `--lua=5.4` 可以只装一个。
fn install(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    // 默认只装 Luau 那份 —— zilu 自己的宿主就是 Luau。
    // 要别的版本就 --lua54 这样点名；要全装就 --all。
    var flavor_filter: ?[]const u8 = "luau";
    var install_all = false;
    var wanted_list: std.ArrayList([]const u8) = .empty;

    for (args) |arg| {
        if (luaflag.parse(arg)) |flavor| {
            flavor_filter = flavor;
        } else if (std.mem.eql(u8, arg, "--all")) {
            install_all = true;
        } else {
            try wanted_list.append(ctx.arena, arg);
        }
    }
    if (install_all) flavor_filter = null;

    if (wanted_list.items.len == 0) {
        try ctx.out.eprint("zilu pm add: 要给包名\n", .{});
        return error.MissingPackage;
    }

    const modules = try fetchIndex(ctx);

    for (wanted_list.items) |wanted| {
        var found = false;
        for (modules) |module| {
            if (!std.mem.eql(u8, module.package, wanted) and !std.mem.eql(u8, module.name, wanted)) continue;
            found = true;
            try installModule(ctx, module, flavor_filter);
            break;
        }
        if (!found) {
            try ctx.out.eprint("zilu: 索引里没有 '{s}'（zilu search {s} 看看有什么）\n", .{ wanted, wanted });
        }
    }
}

fn installModule(ctx: *main_mod.Ctx, module: Module, flavor_filter: ?[]const u8) !void {
    const os_name = hostOs();
    const arch = hostArch();

    // LuaJIT 是 5.1 的 API —— 用 5.1 那份产物
    const wanted_flavor: ?[]const u8 = if (flavor_filter) |f|
        (if (std.mem.eql(u8, f, "luajit")) "5.1" else f)
    else
        null;

    // 挑出本平台可用的产物（每个 Lua 版本一条）
    var picked: std.ArrayList(Artifact) = .empty;
    for (module.files) |file| {
        if (!std.mem.eql(u8, file.os, os_name)) continue;
        if (!std.mem.eql(u8, file.arch, arch)) continue;
        if (wanted_flavor) |flavor| {
            if (!std.mem.eql(u8, file.flavor, flavor)) continue;
        }
        try picked.append(ctx.arena, file);
    }

    if (picked.items.len == 0) {
        try ctx.out.eprint("zilu: {s} 没有 {s}-{s} 的产物\n", .{ module.package, os_name, arch });
        return error.NoArtifactForPlatform;
    }

    const package_dir = try std.fs.path.join(ctx.arena, &.{ ctx.paths.packages, module.package });
    try std.Io.Dir.cwd().createDirPath(ctx.io, package_dir);

    // 重装先清掉上一轮装的 —— 换了 flavor 别留下孤儿文件
    try removeInstalled(ctx, package_dir);

    var installed: usize = 0;
    var flavors: std.ArrayList([]const u8) = .empty;
    var paths: std.ArrayList([]const u8) = .empty;

    // 一个包里各个 Lua 版本共用同一个产物 —— 只下一次
    var archives: std.StringHashMap([]const u8) = .init(ctx.arena);
    defer {
        // 下载的包是 gpa 分配的，用完要还回去（调试版的分配器会查泄漏）
        var it = archives.iterator();
        while (it.next()) |entry| ctx.gpa.free(entry.value_ptr.*);
    }

    for (picked.items) |file| {
        const archive = archives.get(file.path) orelse blk: {
            const url = try std.fmt.allocPrint(ctx.arena, "{s}{s}", .{ downloadBase(ctx), file.path });
            try ctx.out.print("zilu: 下载 {s}\n", .{file.path});
            const bytes = try fetch(ctx, url);
            try archives.put(file.path, bytes);
            break :blk bytes;
        };

        const member = try memberPath(ctx, module.name, file);
        const bytes = try extractMember(ctx, archive, member);
        defer ctx.gpa.free(bytes);

        const dest = try destPath(ctx, module.name, file);
        if (std.fs.path.dirname(dest)) |dir| try std.Io.Dir.cwd().createDirPath(ctx.io, dir);
        try std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = dest, .data = bytes });

        try flavors.append(ctx.arena, file.flavor);
        try paths.append(ctx.arena, dest);
        installed += 1;
    }

    // 清单里记下装了哪些 flavor、装到哪 —— rm 靠它清理
    var manifest: std.ArrayList(u8) = .empty;
    try manifest.appendSlice(ctx.arena, "{\n  \"name\": \"");
    try manifest.appendSlice(ctx.arena, module.package);
    try manifest.appendSlice(ctx.arena, "\",\n  \"version\": \"");
    try manifest.appendSlice(ctx.arena, module.version);
    try manifest.appendSlice(ctx.arena, "\",\n  \"source\": \"");
    try manifest.appendSlice(ctx.arena, indexUrl(ctx));
    try manifest.appendSlice(ctx.arena, "\",\n  \"flavors\": [");
    for (flavors.items, 0..) |flavor, i| {
        if (i > 0) try manifest.appendSlice(ctx.arena, ", ");
        try manifest.appendSlice(ctx.arena, "\"");
        try manifest.appendSlice(ctx.arena, flavor);
        try manifest.appendSlice(ctx.arena, "\"");
    }
    try manifest.appendSlice(ctx.arena, "],\n  \"paths\": [");
    for (paths.items, 0..) |path, i| {
        if (i > 0) try manifest.appendSlice(ctx.arena, ", ");
        try manifest.appendSlice(ctx.arena, "\"");
        try manifest.appendSlice(ctx.arena, path);
        try manifest.appendSlice(ctx.arena, "\"");
    }
    try manifest.appendSlice(ctx.arena, "]\n}\n");

    try std.Io.Dir.cwd().writeFile(ctx.io, .{
        .sub_path = try std.fs.path.join(ctx.arena, &.{ package_dir, "zilu.toml" }),
        .data = manifest.items,
    });

    try ctx.out.print("zilu: 装好了 {s} {s}（{d} 个产物）\n", .{ module.package, module.version, installed });
}

/// 清掉这个包之前装过的产物（按清单里记的路径）。
fn removeInstalled(ctx: *main_mod.Ctx, package_dir: []const u8) !void {
    const manifest_path = try std.fs.path.join(ctx.arena, &.{ package_dir, "zilu.toml" });
    const text = std.Io.Dir.cwd().readFileAlloc(ctx.io, manifest_path, ctx.arena, .limited(256 * 1024)) catch return;

    const parsed = std.json.parseFromSlice(std.json.Value, ctx.arena, text, .{}) catch return;
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |o| o,
        else => return,
    };
    const paths = switch (obj.get("paths") orelse return) {
        .array => |a| a,
        else => return,
    };

    for (paths.items) |item| {
        const path = switch (item) {
            .string => |v| v,
            else => continue,
        };
        std.Io.Dir.cwd().deleteFile(ctx.io, path) catch {};
    }
}

/// 产物该放到哪儿。
///
/// 普通 Lua 装到 ~/.zilu/lib/lua/<版本>/zilu/<名字>.<ext> ——
/// 用户的 package.cpath 指到那儿就能 require；
/// Luau 那一版装到 ~/.zilu/luau/zilu/。
fn destPath(ctx: *main_mod.Ctx, module_name: []const u8, file: Artifact) ![]const u8 {
    const base = if (std.mem.eql(u8, file.flavor, "luau"))
        try std.fs.path.join(ctx.arena, &.{ ctx.paths.root, "luau", "zilu" })
    else
        try std.fs.path.join(ctx.arena, &.{ ctx.paths.root, "lib", "lua", file.flavor, "zilu" });

    // 装完的文件叫 <模块名>.<ext> —— Lua 的 require 找的就是 zilu/csv.so
    const file_name = try std.fmt.allocPrint(ctx.arena, "{s}.{s}", .{ module_name, file.ext });

    return std.fs.path.join(ctx.arena, &.{ base, file_name });
}

/// 产物在 tar 包里的路径。
///
/// 一个包里装着这个模块的所有 Lua 版本，路径就是装完的样子：
///   zilu/lua/5.4/csv.so
///   zilu/luau/csv.dylib
fn memberPath(ctx: *main_mod.Ctx, module_name: []const u8, file: Artifact) ![]const u8 {
    if (std.mem.eql(u8, file.flavor, "luau")) {
        return std.fmt.allocPrint(ctx.arena, "zilu/luau/{s}.{s}", .{ module_name, file.ext });
    }
    return std.fmt.allocPrint(ctx.arena, "zilu/lua/{s}/{s}.{s}", .{ file.flavor, module_name, file.ext });
}

/// 从 tar.xz 里取出一个文件。
///
/// xz 是用户要的压缩格式。解压用 Zig 自带的 std.compress.xz ——
/// 机器上不必装 xz，Windows 上也一样能用。
fn extractMember(ctx: *main_mod.Ctx, archive: []const u8, member: []const u8) ![]u8 {
    var source: std.Io.Reader = .fixed(archive);

    var decompress = try std.compress.xz.Decompress.init(
        &source,
        ctx.gpa,
        try ctx.gpa.alloc(u8, 1 << 20),
    );
    defer decompress.deinit();

    var name_buf: [std.fs.max_path_bytes]u8 = undefined;
    var link_buf: [std.fs.max_path_bytes]u8 = undefined;
    var it = std.tar.Iterator.init(&decompress.reader, .{
        .file_name_buffer = &name_buf,
        .link_name_buffer = &link_buf,
    });

    while (try it.next()) |file| {
        // tar 里的名字可能带 "./" 前缀
        const name = std.mem.trimStart(u8, file.name, "./");
        if (!std.mem.eql(u8, name, member)) continue;

        var out: std.Io.Writer.Allocating = .init(ctx.gpa);
        errdefer out.deinit();
        try it.streamRemaining(file, &out.writer);
        return out.toOwnedSlice();
    }

    try ctx.out.eprint("zilu: 包里没有 {s}\n", .{member});
    return error.MemberNotFound;
}

// ---------- HTTP ----------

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
        try ctx.out.eprint("zilu: {s} 返回 {d}\n", .{ url, @intFromEnum(res.status) });
        return error.HttpStatus;
    }

    return body.toOwnedSlice();
}
