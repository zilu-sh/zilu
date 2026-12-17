//! zulu rock —— luarocks 的 drop-in 替身。
//!
//! 与 luarocks 的区别：**不依赖 Lua**。
//! luarocks 自己是用 Lua 写的，装它先得有 Lua、还得编译；
//! zulu-rock 是原生二进制，内嵌的解释器只用来读 rockspec
//! （rockspec 就是一段 Lua 代码，只有真跑一遍才知道结果）。
//!
//! 业务逻辑（树、编译、安装、清单）都在 Zig 侧 —— 与 pm 共用同一套。

const std = @import("std");
const builtin = @import("builtin");
const main_mod = @import("main.zig");
const net = @import("net.zig");
const rockspec_mod = @import("rockspec.zig");

/// 默认的树 —— 跟 luarocks 一个位置，drop-in 才成立。
fn defaultTree(ctx: *main_mod.Ctx) ![]const u8 {
    if (ctx.environ.get("LUAROCKS_TREE")) |tree| return tree;
    const home = ctx.environ.get("HOME") orelse ctx.environ.get("USERPROFILE") orelse return error.NoHomeDirectory;
    return std.fs.path.join(ctx.arena, &.{ home, ".luarocks" });
}

/// 默认的 Lua 版本。
fn defaultLuaVersion(ctx: *main_mod.Ctx) []const u8 {
    _ = ctx;
    return "5.4";
}

pub fn run(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try usage(ctx);
        return;
    }

    const sub = args[0];
    if (std.mem.eql(u8, sub, "install")) return install(ctx, args[1..]);
    if (std.mem.eql(u8, sub, "list")) return list(ctx, args[1..]);
    if (std.mem.eql(u8, sub, "path")) return path(ctx, args[1..]);
    if (std.mem.eql(u8, sub, "remove")) return remove(ctx, args[1..]);
    if (std.mem.eql(u8, sub, "help") or std.mem.eql(u8, sub, "--help")) return usage(ctx);

    try ctx.out.eprint("zulu rock: 未知的子命令 '{s}'\n\n", .{sub});
    try usage(ctx);
    return error.UnknownSubcommand;
}

fn usage(ctx: *main_mod.Ctx) !void {
    try ctx.out.print(
        \\zulu rock —— luarocks 的替身
        \\
        \\Usage:
        \\  zulu rock install <rockspec>    装一个包（读 rockspec，取源码，编译/复制，装进树）
        \\  zulu rock list                  列树里的包
        \\  zulu rock path                  打印该 eval 的环境变量
        \\  zulu rock remove <包>...         卸包
        \\
        \\旗标：
        \\  --tree <目录>        用哪棵树（默认 ~/.luarocks）
        \\  --lua-version <版本> 装进哪一档 Lua（默认 5.4）
        \\
    , .{});
}

/// 读一个 rockspec。
///
/// rockspec 就是一段 Lua 代码 —— 用内嵌的 Luau 求值，
/// 把关心的字段取出来（shim 那边输出 "键\t值" 每行一条）。
fn parseRockspec(ctx: *main_mod.Ctx, source: []const u8) !rockspec_mod.Rockspec {
    const gpa = ctx.gpa;

    var out_buf: [64 * 1024]u8 = undefined;
    var err_buf: [4096]u8 = undefined;

    const state = main_mod.zilu_state_open(0, &main_mod.module_entries, main_mod.module_entries.len) orelse
        return error.OutOfMemory;
    defer main_mod.zilu_state_close(state);

    if (main_mod.zilu_state_eval_rockspec(state, source.ptr, source.len, &out_buf, out_buf.len, &err_buf, err_buf.len) != 0) {
        try ctx.out.eprint("zulu rock: rockspec 读不了：{s}\n", .{std.mem.sliceTo(&err_buf, 0)});
        return error.BadRockspec;
    }

    var package: ?[]const u8 = null;
    var version: ?[]const u8 = null;
    var source_url: ?[]const u8 = null;
    var build_type: ?[]const u8 = null;
    var modules: std.ArrayList(rockspec_mod.Entry) = .empty;
    var install_lib: std.ArrayList(rockspec_mod.Entry) = .empty;
    var dependencies: std.ArrayList([]const u8) = .empty;

    var it = std.mem.splitScalar(u8, &out_buf, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        const key = line[0..tab];
        const value = line[tab + 1 ..];

        if (std.mem.eql(u8, key, "package")) {
            package = try gpa.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "version")) {
            version = try gpa.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "source.url")) {
            source_url = try gpa.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "build.type")) {
            build_type = try gpa.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "dependency")) {
            try dependencies.append(gpa, try gpa.dupe(u8, value));
        } else if (std.mem.startsWith(u8, key, "build.modules.")) {
            try modules.append(gpa, .{
                .name = try gpa.dupe(u8, key["build.modules.".len..]),
                .path = try gpa.dupe(u8, value),
            });
        } else if (std.mem.startsWith(u8, key, "build.install.lib.")) {
            try install_lib.append(gpa, .{
                .name = try gpa.dupe(u8, key["build.install.lib.".len..]),
                .path = try gpa.dupe(u8, value),
            });
        }
    }

    return .{
        .package = package orelse "",
        .version = version orelse "",
        .source_url = source_url,
        .build_type = build_type,
        .modules = try modules.toOwnedSlice(gpa),
        .install_lib = try install_lib.toOwnedSlice(gpa),
        .dependencies = try dependencies.toOwnedSlice(gpa),
    };
}

/// 从参数里挑出树与 Lua 版本。
const Options = struct {
    tree: []const u8,
    lua_version: []const u8,
};

const Parsed = struct { opts: Options, rest: []const [:0]const u8 };

fn parseOptions(ctx: *main_mod.Ctx, args: []const [:0]const u8) !Parsed {
    var tree: ?[]const u8 = null;
    var lua_version: ?[]const u8 = null;
    var rest: std.ArrayList([:0]const u8) = .empty;

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--tree") and i + 1 < args.len) {
            i += 1;
            tree = args[i];
        } else if (std.mem.eql(u8, arg, "--lua-version") and i + 1 < args.len) {
            i += 1;
            lua_version = args[i];
        } else {
            try rest.append(ctx.arena, arg);
        }
    }

    return .{
        .opts = .{
            .tree = tree orelse try defaultTree(ctx),
            .lua_version = lua_version orelse defaultLuaVersion(ctx),
        },
        .rest = rest.items,
    };
}

/// `zulu rock install <rockspec>`
fn install(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    const parsed = try parseOptions(ctx, args);
    const opts = parsed.opts;

    if (parsed.rest.len == 0) {
        try ctx.out.eprint("zulu rock install: 要给 rockspec\n", .{});
        return error.MissingRockspec;
    }

    const spec_path = parsed.rest[0];

    // 读 rockspec —— 本地文件，或者一个 URL
    var source_text: []const u8 = undefined;
    var owned: ?[]u8 = null;
    defer if (owned) |o| ctx.gpa.free(o);

    if (std.mem.startsWith(u8, spec_path, "http://") or std.mem.startsWith(u8, spec_path, "https://")) {
        const bytes = try net.fetch(ctx, spec_path);
        owned = bytes;
        source_text = bytes;
    } else {
        const bytes = std.Io.Dir.cwd().readFileAlloc(ctx.io, spec_path, ctx.gpa, .limited(4 * 1024 * 1024)) catch {
            try ctx.out.eprint("zulu rock: 读不了 {s}\n", .{spec_path});
            return error.CannotReadRockspec;
        };
        owned = bytes;
        source_text = bytes;
    }

    const spec = try parseRockspec(ctx, source_text);
    defer spec.deinit(ctx.gpa);

    if (spec.package.len == 0) {
        try ctx.out.eprint("zulu rock: rockspec 里没有 package\n", .{});
        return error.BadRockspec;
    }

    try ctx.out.print("zulu rock: 装 {s} {s}\n", .{ spec.package, spec.version });

    // 树里的位置
    const lib_dir = try std.fs.path.join(ctx.arena, &.{ opts.tree, "lib", "lua", opts.lua_version });
    const share_dir = try std.fs.path.join(ctx.arena, &.{ opts.tree, "share", "lua", opts.lua_version });

    // ---- 源码：解开 ----
    // 源码树是相对的根 —— install.lib 与 modules 里的路径都相对于它。
    const work = try std.fs.path.join(ctx.arena, &.{ ".zulu-rock-build", spec.package });
    defer std.Io.Dir.cwd().deleteTree(ctx.io, work) catch {};

    var source_root: []const u8 = ".";
    if (spec.source_url) |url| {
        const archive = try net.fetch(ctx, url);
        defer ctx.gpa.free(archive);
        try net.extractTarGz(ctx, archive, work);
        source_root = work;
    } else if (spec.modules.len > 0) {
        try ctx.out.eprint("zulu rock: {s} 没有 source.url，编不了\n", .{spec.package});
        return error.NoSource;
    }

    // ---- 已经编好的：直接复制 ----
    for (spec.install_lib) |entry| {
        const src = try std.fs.path.join(ctx.arena, &.{ source_root, entry.path });
        const dest_name = try moduleFileName(ctx, entry.name);
        const dest = try std.fs.path.join(ctx.arena, &.{ lib_dir, dest_name });
        try net.copyFile(ctx, src, dest);
        try ctx.out.print("  装了 {s}\n", .{dest_name});
    }

    // ---- 要编的 ----
    if (spec.modules.len > 0) {
        for (spec.modules) |entry| {
            if (std.mem.endsWith(u8, entry.path, ".lua")) {
                // 纯 Lua 模块：复制
                const src = try std.fs.path.join(ctx.arena, &.{ source_root, entry.path });
                const dest_name = try moduleFileName(ctx, entry.name);
                const dest = try std.fs.path.join(ctx.arena, &.{ share_dir, dest_name });
                try net.copyFile(ctx, src, dest);
                try ctx.out.print("  装了 {s}\n", .{dest_name});
            } else if (std.mem.endsWith(u8, entry.path, ".c")) {
                // C 模块：用 cc 编
                const src = try std.fs.path.join(ctx.arena, &.{ source_root, entry.path });
                const dest_name = try moduleFileName(ctx, entry.name);
                const dest = try std.fs.path.join(ctx.arena, &.{ lib_dir, dest_name });

                try compileC(ctx, src, dest, opts.lua_version);
                try ctx.out.print("  编了 {s}\n", .{dest_name});
            } else {
                try ctx.out.eprint("  不会编 {s}（{s}）\n", .{ entry.name, entry.path });
            }
        }
    }

    // ---- rock 目录：跟 luarocks 一个形状 ----
    const rocks_root = try std.fmt.allocPrint(ctx.arena, "rocks-{s}", .{opts.lua_version});
    const rock_dir = try std.fs.path.join(ctx.arena, &.{
        opts.tree, "lib", "luarocks", rocks_root, spec.package, spec.version,
    });
    try std.Io.Dir.cwd().createDirPath(ctx.io, rock_dir);

    var manifest: std.ArrayList(u8) = .empty;
    defer manifest.deinit(ctx.arena);
    try manifest.appendSlice(ctx.arena, spec.package);
    try manifest.append(ctx.arena, '\n');
    try manifest.appendSlice(ctx.arena, spec.version);
    try manifest.append(ctx.arena, '\n');
    try manifest.appendSlice(ctx.arena, try std.fmt.allocPrint(ctx.arena, "lua {s}\n", .{opts.lua_version}));

    try std.Io.Dir.cwd().writeFile(ctx.io, .{
        .sub_path = try std.fs.path.join(ctx.arena, &.{ rock_dir, "rock_manifest" }),
        .data = manifest.items,
    });

    try ctx.out.print("zulu rock: 装好了 {s} {s}\n", .{ spec.package, spec.version });
}

/// 模块名 → 文件名：点换成目录分隔符。
///
/// "zilu.csv" → "zulu/csv.so"（跟 Lua 的 require 约定一样）
fn moduleFileName(ctx: *main_mod.Ctx, name: []const u8) ![]const u8 {
    const ext = if (builtin.os.tag == .windows) ".dll" else ".so";

    // 点换成目录分隔符 —— 但只换名字里的点，扩展名的那个不能动
    const slashed = try std.mem.replaceOwned(u8, ctx.arena, name, ".", "/");
    return std.fmt.allocPrint(ctx.arena, "{s}{s}", .{ slashed, ext });
}

/// 用 cc 编一个 C 模块。
///
/// 头文件从哪来：ZILU_LUA_INCDIR / LUAROCKS_LUA_INCDIR，
/// 否则从解释器的 cpath 反推，再不行就用常见的几个地方。
fn compileC(ctx: *main_mod.Ctx, source: []const u8, dest: []const u8, lua_version: []const u8) !void {
    const include = try luaIncludeDir(ctx, lua_version);

    if (std.fs.path.dirname(dest)) |dir| try std.Io.Dir.cwd().createDirPath(ctx.io, dir);

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(ctx.arena);

    // 编译器：ZILU_CC > zig cc > cc
    //
    // zig cc 优先，因为它是自带的 clang —— 机器上的 cc 坏了也照样能编
    // （有些发行版的 SDK 桩是坏的，见 AGENTS.md 里记的那个坑）。
    try appendCompiler(ctx, &argv);
    try argv.append(ctx.arena, "-shared");
    try argv.append(ctx.arena, "-fPIC");
    try argv.append(ctx.arena, "-O2");

    // lua_* 由宿主在加载时提供 —— 这���不链接任何 Lua。
    // macOS 的链接器默认要所有符号都有定义，得说清楚。
    if (builtin.os.tag == .macos) {
        try argv.append(ctx.arena, "-undefined");
        try argv.append(ctx.arena, "dynamic_lookup");
    }
    if (include.len > 0) {
        try argv.append(ctx.arena, "-I");
        try argv.append(ctx.arena, include);
    }
    try argv.append(ctx.arena, source);
    try argv.append(ctx.arena, "-o");
    try argv.append(ctx.arena, dest);

    const result = std.process.run(ctx.gpa, ctx.io, .{
        .argv = argv.items,
        .stdout_limit = .limited(1024 * 1024),
        .stderr_limit = .limited(1024 * 1024),
    }) catch |err| {
        try ctx.out.eprint("zulu rock: 调不起编译器（{t}）\n", .{err});
        return error.CannotCompile;
    };

    const term = result.term;
    if (term.exited != 0) {
        try ctx.out.eprint("zulu rock: 编译失败\n{s}\n{s}\n", .{ result.stdout, result.stderr });
        return error.CompileFailed;
    }
}

/// 挑一个编译器。
///
/// 优先 zig cc（自带的 clang，不依赖系统 SDK），其次系统的 cc。
/// ZILU_CC 可以点名（可以带空格，比如 "zig cc"）。
fn appendCompiler(ctx: *main_mod.Ctx, argv: *std.ArrayList([]const u8)) !void {
    if (ctx.environ.get("ZILU_CC")) |cc| {
        var it = std.mem.tokenizeAny(u8, cc, " \t");
        while (it.next()) |word| try argv.append(ctx.arena, word);
        return;
    }

    // 找 zig：PATH 上的，或者我们自己在 ~/.zilu/toolchains 里装的
    var zig_path: ?[]const u8 = null;
    if (findExecutable(ctx, "zig")) |p| {
        zig_path = p;
    } else if (findToolchainZig(ctx)) |p| {
        zig_path = p;
    }

    if (zig_path) |p| {
        try argv.append(ctx.arena, p);
        try argv.append(ctx.arena, "cc");
        return;
    }

    try argv.append(ctx.arena, "cc");
}

/// 在 PATH 里找一个可执行文件。
fn findExecutable(ctx: *main_mod.Ctx, name: []const u8) ?[]const u8 {
    const path_env = ctx.environ.get("PATH") orelse return null;
    var it = std.mem.splitScalar(u8, path_env, ':');
    while (it.next()) |dir| {
        if (dir.len == 0) continue;
        const full = std.fs.path.join(ctx.arena, &.{ dir, name }) catch continue;
        std.Io.Dir.cwd().access(ctx.io, full, .{}) catch continue;
        return full;
    }
    return null;
}

/// 我们自己装的 Zig 工具链（`zulu zig install` 装的那份）。
fn findToolchainZig(ctx: *main_mod.Ctx) ?[]const u8 {
    var dir = std.Io.Dir.cwd().openDir(ctx.io, ctx.paths.toolchains, .{ .iterate = true }) catch return null;
    defer dir.close(ctx.io);

    var it = dir.iterate();
    while (it.next(ctx.io) catch return null) |entry| {
        if (entry.kind != .directory) continue;
        const zig = std.fs.path.join(ctx.arena, &.{ ctx.paths.toolchains, entry.name, "zig" }) catch continue;
        std.Io.Dir.cwd().access(ctx.io, zig, .{}) catch continue;
        return zig;
    }
    return null;
}

/// 找 Lua 的头文件目录。
fn luaIncludeDir(ctx: *main_mod.Ctx, lua_version: []const u8) ![]const u8 {
    if (ctx.environ.get("ZILU_LUA_INCDIR")) |dir| return dir;
    if (ctx.environ.get("LUAROCKS_LUA_INCDIR")) |dir| return dir;

    // 常见的几个地方
    const candidates = [_][]const u8{
        "/usr/local/include",
        "/usr/include",
        "/opt/homebrew/include",
    };
    for (candidates) |dir| {
        const lua_h = try std.fs.path.join(ctx.arena, &.{ dir, "lua.h" });
        std.Io.Dir.cwd().access(ctx.io, lua_h, .{}) catch continue;
        return dir;
    }

    _ = lua_version;
    return "";
}

/// `zulu rock list`
fn list(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    const parsed = try parseOptions(ctx, args);
    const opts = parsed.opts;

    const rocks_root = try std.fmt.allocPrint(ctx.arena, "rocks-{s}", .{opts.lua_version});
    const rocks_dir = try std.fs.path.join(ctx.arena, &.{ opts.tree, "lib", "luarocks", rocks_root });

    var dir = std.Io.Dir.cwd().openDir(ctx.io, rocks_dir, .{ .iterate = true }) catch {
        try ctx.out.print("树是空的（{s}）\n", .{rocks_dir});
        return;
    };
    defer dir.close(ctx.io);

    var it = dir.iterate();
    while (try it.next(ctx.io)) |entry| {
        if (entry.kind != .directory) continue;

        var pkg_dir = try dir.openDir(ctx.io, entry.name, .{ .iterate = true });
        defer pkg_dir.close(ctx.io);

        var vit = pkg_dir.iterate();
        while (try vit.next(ctx.io)) |ver| {
            if (ver.kind != .directory) continue;
            try ctx.out.print("{s} {s}\n", .{ entry.name, ver.name });
        }
    }
}

/// `zulu rock path` —— 跟 `luarocks path` 一样，eval 一下就能用。
fn path(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    const parsed = try parseOptions(ctx, args);
    const opts = parsed.opts;

    const lib_dir = try std.fs.path.join(ctx.arena, &.{ opts.tree, "lib", "lua", opts.lua_version });
    const share_dir = try std.fs.path.join(ctx.arena, &.{ opts.tree, "share", "lua", opts.lua_version });
    const bin_dir = try std.fs.path.join(ctx.arena, &.{ opts.tree, "bin" });

    try ctx.out.print("export LUA_PATH='{s}/?.lua;{s}/?/init.lua;;'\n", .{ share_dir, share_dir });
    try ctx.out.print("export LUA_CPATH='{s}/?.so;{s}/?/init.so;;'\n", .{ lib_dir, lib_dir });
    try ctx.out.print("export PATH='{s}:$PATH'\n", .{bin_dir});
}

/// `zulu rock remove <包>...`
fn remove(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    const parsed = try parseOptions(ctx, args);
    const opts = parsed.opts;

    if (parsed.rest.len == 0) {
        try ctx.out.eprint("zulu rock remove: 要给包名\n", .{});
        return error.MissingPackage;
    }

    for (parsed.rest) |name| {
        const rocks_root = try std.fmt.allocPrint(ctx.arena, "rocks-{s}", .{opts.lua_version});
    const rocks_dir = try std.fs.path.join(ctx.arena, &.{ opts.tree, "lib", "luarocks", rocks_root });
        const pkg_dir = try std.fs.path.join(ctx.arena, &.{ rocks_dir, name });
        std.Io.Dir.cwd().deleteTree(ctx.io, pkg_dir) catch {
            try ctx.out.eprint("zulu rock: 卸不掉 {s}\n", .{name});
            continue;
        };
        try ctx.out.print("zulu rock: 卸掉了 {s}\n", .{name});
    }
}
