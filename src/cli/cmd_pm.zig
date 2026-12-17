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
const paths_mod = @import("paths.zig");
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
    if (std.mem.eql(u8, sub, "path")) return printPath(ctx);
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
        \\  zilu pm path             打印该 eval 的搜索路径
        \\  zilu pm add --lua54 <包>  只装某个 Lua 版本的产物（默认 luau）
        \\  zilu pm add --all <包>     装该平台的全部产物
        \\  zilu pm add --local <包>   装到当前项目（.x-cmd/zulu/）
        \\
    , .{});
}

/// `zilu pm path` —— 打印该 `eval` 的环境变量。
///
/// 不想用 `zilu run` 的人（比如脚本自己起 Lua）可以：
///   eval $(zilu pm path)
fn printPath(ctx: *main_mod.Ctx) !void {
    const project = try projectPaths(ctx);

    var path: std.ArrayList(u8) = .empty;
    defer path.deinit(ctx.arena);
    var cpath: std.ArrayList(u8) = .empty;
    defer cpath.deinit(ctx.arena);

    const trees = [_][]const u8{
        project.modules,
        ctx.paths.root,
        ".lua_modules",
    };
    for (trees) |root| {
        const lib = try std.fs.path.join(ctx.arena, &.{ root, "lib", "lua" });
        const share = try std.fs.path.join(ctx.arena, &.{ root, "share", "lua" });

        // 每档 Lua 都列上 —— 用户自己挑
        for ([_][]const u8{ "5.1", "5.3", "5.4", "5.5" }) |flavor| {
            const lib_dir = try std.fs.path.join(ctx.arena, &.{ lib, flavor });
            try cpath.appendSlice(ctx.arena, try std.fmt.allocPrint(ctx.arena, "{s}/?.so;", .{lib_dir}));
            const share_dir = try std.fs.path.join(ctx.arena, &.{ share, flavor });
            try path.appendSlice(ctx.arena, try std.fmt.allocPrint(ctx.arena, "{s}/?.lua;", .{share_dir}));
        }
    }

    try ctx.out.print("export LUA_PATH='{s};./?.lua;./?/init.lua;;'\n", .{path.items});
    try ctx.out.print("export LUA_CPATH='{s};./?.so;;'\n", .{cpath.items});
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

/// `zilu pm ls` —— 全局的 + 项目的（如果有）。
fn list(ctx: *main_mod.Ctx) !void {
    const project = try projectPaths(ctx);

    // 项目里的先列 —— 它更贴近当前正在做的事
    try listPackages(ctx, project.packages, "项目");

    try listPackages(ctx, ctx.paths.packages, "全局");
}

/// 列一个目录下的包（每个子目录一份 zulu.toml）。
fn listPackages(ctx: *main_mod.Ctx, packages_dir: []const u8, scope: []const u8) !void {

    var dir = std.Io.Dir.cwd().openDir(ctx.io, packages_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => {
            if (std.mem.eql(u8, scope, "全局")) {
                try ctx.out.print("还没装过包（{s}）\n", .{packages_dir});
            }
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

/// `zilu pm add <包>... [--lua=<版本>] [--local]`
///
/// Lua 版本默认**全装**：pm 是个独立二进制，不知道机器上有哪个 Lua，
/// 而版本本来是**宿主的属性**（谁 require 谁就要那份）。
/// `--lua=5.4` 可以只装一个。
///
/// `--local` 装到当前项目（`.x-cmd/zulu/modules/`），不装到全局。
fn install(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    // 默认只装 Luau 那份 —— zilu 自己的宿主就是 Luau。
    // 要别的版本就 --lua54 这样点名；要全装就 --all。
    var flavor_filter: ?[]const u8 = "luau";
    var install_all = false;
    var local = false;
    var wanted_list: std.ArrayList([]const u8) = .empty;

    for (args) |arg| {
        if (luaflag.parse(arg)) |flavor| {
            flavor_filter = flavor;
        } else if (std.mem.eql(u8, arg, "--all")) {
            install_all = true;
        } else if (std.mem.eql(u8, arg, "--local") or std.mem.eql(u8, arg, "-L")) {
            local = true;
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
            try installModule(ctx, module, flavor_filter, local);
            break;
        }
        if (!found) {
            try ctx.out.eprint("zilu: 索引里没有 '{s}'（zilu search {s} 看看有什么）\n", .{ wanted, wanted });
        }
    }
}

/// 项目级的东西都放在 `.x-cmd/zulu/` —— 跟这个生态放项目态的地方一致。
const Project = struct {
    /// `.x-cmd/zulu`
    root: []const u8,
    /// `.x-cmd/zulu/modules` —— 模块树
    modules: []const u8,
    /// `.x-cmd/zulu/packages` —— 每个包一份清单
    packages: []const u8,
    /// `.x-cmd/zulu/zulu.toml` —— 项目清单（这个项目装了哪些包）
    manifest: []const u8,
};

fn projectPaths(ctx: *main_mod.Ctx) !Project {
    // 默认 `.x-cmd/zulu/` —— 跟这个生态放项目态的地方一致。
    // ZILU_PROJECT_DIR 可以改（monorepo、测试都用得上）。
    const root = try paths_mod.Paths.projectRoot(ctx.arena, ctx.environ);
    return .{
        .root = root,
        .modules = try std.fs.path.join(ctx.arena, &.{ root, "modules" }),
        .packages = try std.fs.path.join(ctx.arena, &.{ root, "packages" }),
        .manifest = try std.fs.path.join(ctx.arena, &.{ root, "zilu.toml" }),
    };
}

/// 包带的可执行文件不该进版本库 —— 它们是本机的东西。
///
/// 在 modules 目录里放一个自己的 .gitignore（只忽略 bin/），
/// 不去动项目的根 .gitignore —— 免得跟用户自己写的打架。
fn ensureBinIgnored(ctx: *main_mod.Ctx, project: Project) !void {
    const gitignore = try std.fs.path.join(ctx.arena, &.{ project.modules, ".gitignore" });

    const existing = std.Io.Dir.cwd().readFileAlloc(ctx.io, gitignore, ctx.arena, .limited(64 * 1024)) catch "";

    // 已经有了就别写
    var it = std.mem.splitScalar(u8, existing, '\n');
    while (it.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (std.mem.eql(u8, trimmed, "bin/") or std.mem.eql(u8, trimmed, "/bin/")) return;
    }

    var content: std.ArrayList(u8) = .empty;
    defer content.deinit(ctx.arena);
    try content.appendSlice(ctx.arena, existing);
    if (existing.len > 0 and !std.mem.endsWith(u8, existing, "\n")) {
        try content.append(ctx.arena, '\n');
    }
    try content.appendSlice(ctx.arena, "# zilu：包带的可执行文件是本机的东西，不进版本库\nbin/\n");

    try std.Io.Dir.cwd().createDirPath(ctx.io, project.modules);
    try std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = gitignore, .data = content.items });
}

/// 重新生成项目清单 —— 从每个包的清单里汇总。
fn writeProjectManifest(ctx: *main_mod.Ctx, project: Project) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(ctx.arena);
    try out.appendSlice(ctx.arena, "{\n  \"packages\": [\n");

    var dir = std.Io.Dir.cwd().openDir(ctx.io, project.packages, .{ .iterate = true }) catch {
        try out.appendSlice(ctx.arena, "  ]\n}\n");
        try std.Io.Dir.cwd().createDirPath(ctx.io, project.root);
        try std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = project.manifest, .data = out.items });
        return;
    };
    defer dir.close(ctx.io);

    var first = true;
    var it = dir.iterate();
    while (try it.next(ctx.io)) |entry| {
        if (entry.kind != .directory) continue;

        const path = try std.fs.path.join(ctx.arena, &.{ project.packages, entry.name, "zilu.toml" });
        const text = std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.arena, .limited(256 * 1024)) catch continue;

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

        if (!first) try out.appendSlice(ctx.arena, ",\n");
        first = false;
        try out.appendSlice(ctx.arena, "    { \"name\": \"");
        try out.appendSlice(ctx.arena, name);
        try out.appendSlice(ctx.arena, "\", \"version\": \"");
        try out.appendSlice(ctx.arena, version);
        try out.appendSlice(ctx.arena, "\" }");
    }

    try out.appendSlice(ctx.arena, "\n  ]\n}\n");
    try std.Io.Dir.cwd().createDirPath(ctx.io, project.root);
    try std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = project.manifest, .data = out.items });
}

fn installModule(ctx: *main_mod.Ctx, module: Module, flavor_filter: ?[]const u8, local: bool) !void {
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

    // 全局装到 ~/.zilu/，项目装到 .x-cmd/zulu/ —— 两套各管各的
    const project = try projectPaths(ctx);
    const tree = if (local) project.modules else ctx.paths.root;
    const packages_dir = if (local) project.packages else ctx.paths.packages;

    const package_dir = try std.fs.path.join(ctx.arena, &.{ packages_dir, module.package });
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

        const dest = try destPath(ctx, tree, module.name, file);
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

    if (local) {
        try ensureBinIgnored(ctx, project);
        try writeProjectManifest(ctx, project);
    }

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
fn destPath(ctx: *main_mod.Ctx, tree: []const u8, module_name: []const u8, file: Artifact) ![]const u8 {
    // 跟构建产物一个形状：lib/lua/<版本>/zulu/ 与 lib/luau/zulu/
    const base = if (std.mem.eql(u8, file.flavor, "luau"))
        try std.fs.path.join(ctx.arena, &.{ tree, "lib", "luau", "zulu" })
    else
        try std.fs.path.join(ctx.arena, &.{ tree, "lib", "lua", file.flavor, "zulu" });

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
