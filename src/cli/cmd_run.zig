const std = @import("std");
const builtin = @import("builtin");
const main_mod = @import("main.zig");
const luaflag = @import("luaflag.zig");

pub fn run(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    var sandboxed = true;
    var flavor: ?[]const u8 = null;
    var script: ?[]const u8 = null;
    var script_args: std.ArrayList([]const u8) = .empty;

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];

        if (luaflag.parse(arg)) |value| {
            if (!luaflag.known(value)) {
                try ctx.out.eprint("zilu run: 不认的 Lua 版本 '{s}'\n", .{value});
                return error.UnknownLuaVersion;
            }
            flavor = value;
            continue;
        }

        if (std.mem.eql(u8, arg, "--non-sandbox")) {
            sandboxed = false;
            continue;
        }
        if (std.mem.eql(u8, arg, "--sandbox")) {
            sandboxed = true;
            continue;
        }
        if (std.mem.startsWith(u8, arg, "--")) {
            try ctx.out.eprint("zilu run: 不认的旗标 {s}\n", .{arg});
            return error.UnknownFlag;
        }

        if (script == null) {
            script = arg;
        } else {
            try script_args.append(ctx.arena, arg);
        }
    }

    const path = script orelse {
        try ctx.out.eprint("zilu run: 缺脚本路径\n", .{});
        return error.MissingScript;
    };

    // 没指定版本时看扩展名：.luau 走 Luau，.lua 走最新版的普通 Lua
    const chosen = flavor orelse defaultFlavor(path);

    // Luau 是内嵌的（命令行自己带），别的版本走系统解释器
    if (!std.mem.eql(u8, chosen, "luau")) {
        return launch(ctx, chosen, path, script_args.items, sandboxed);
    }

    const source = std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.gpa, .limited(64 * 1024 * 1024)) catch |err| {
        try ctx.out.eprint("zilu: 读不了 {s}: {t}\n", .{ path, err });
        return err;
    };
    defer ctx.gpa.free(source);

    // 模块直接链进宿主：不用 dlopen，也不用导出 Luau 符号
    const state = main_mod.zilu_state_open(
        if (sandboxed) 1 else 0,
        &main_mod.module_entries,
        main_mod.module_entries.len,
    ) orelse return error.OutOfMemory;
    defer main_mod.zilu_state_close(state);

    const chunkname = try std.fmt.allocPrintSentinel(ctx.arena, "@{s}", .{path}, 0);

    var err_buf: [4096]u8 = undefined;
    if (main_mod.zilu_state_run(state, source.ptr, source.len, chunkname.ptr, &err_buf, err_buf.len) != 0) {
        try ctx.out.eprint("{s}\n", .{err_buf});
        return error.ScriptFailed;
    }
}

/// 没给版本时的默认：**看扩展名**。
///
/// `.luau` → Luau（内嵌的宿主）；`.lua` → 最新版的普通 Lua。
fn defaultFlavor(path: []const u8) []const u8 {
    if (std.mem.endsWith(u8, path, ".luau")) return "luau";
    if (std.mem.endsWith(u8, path, ".lua")) return "latest";
    return "luau";
}

/// 用系统里的某个 Lua 跑脚本。
///
/// 不在二进制里塞解释器 —— 用机器上装好的那个。
/// 代价是"那个 Lua 得装着"；好处是 zilu 不用背好几个解释器。
///
/// 沙箱照旧：把危险的全局抹掉，并且不给出 C 模块的搜索路径。
fn launch(
    ctx: *main_mod.Ctx,
    flavor: []const u8,
    path: []const u8,
    script_args: []const []const u8,
    sandboxed: bool,
) !void {
    const found = try findInterpreter(ctx, flavor);

    // 沙箱：io / os / dofile / loadfile / load / require / package / debug 都拿掉。
    // 非沙箱时什么都不抹 —— require 要留着才能加载 zilu 的库。
    const preamble = if (sandboxed)
        "io=nil os=nil dofile=nil loadfile=nil load=nil require=nil " ++
            "package=nil debug=nil collectgarbage=nil"
    else
        "";

    var environ = std.process.Environ.Map.init(ctx.gpa);
    defer environ.deinit();

    var it = ctx.environ.iterator();
    while (it.next()) |entry| {
        const kv = entry.key_ptr.*;
        const value = entry.value_ptr.*;
        environ.put(kv, value) catch {};
    }

    // 搜索路径：**先 zilu pm 的，再 luarocks 的，最后是用户自己原来的。**
    //
    // pm 的包在 pm 自己的目录（~/.zilu/...）—— 一套独立的，
    // 不跟 luarocks 的树混。
    // luarocks 的包在它自己的树（~/.luarocks/...）——
    // zilu-rock 完全按 luarocks 的目录装，所以两边天然不打架，
    // 谁先谁后只影响重名时谁赢。
    const search = try searchPaths(ctx, found.lib_flavor);

    const cpath = if (sandboxed)
        "" // 沙箱里连系统的 C 模块都找不到
    else
        search.cpath;

    environ.put("LUA_CPATH", cpath) catch {};
    environ.put("LUA_PATH", search.path) catch {};

    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(ctx.arena, found.path);
    try argv.append(ctx.arena, "-e");
    try argv.append(ctx.arena, preamble);
    try argv.append(ctx.arena, path);
    for (script_args) |arg| try argv.append(ctx.arena, arg);

    var child = try std.process.spawn(ctx.io, .{
        .argv = argv.items,
        .environ_map = &environ,
        .stdin = .inherit,
        .stdout = .inherit,
        .stderr = .inherit,
    });
    const term = try child.wait(ctx.io);

    if (term.exited == 0) return;
    std.process.exit(term.exited);
}

const Interpreter = struct {
    path: []const u8,
    /// 用哪一份 zilu 库 —— 跟解释器的 C API 对得上
    lib_flavor: []const u8,
};

/// Lua 的搜索路径。
const SearchPaths = struct {
    /// package.path —— Lua 模块
    path: []const u8,
    /// package.cpath —— C 模块
    cpath: []const u8,
};

/// 拼出这一档 Lua 的搜索路径。
///
/// 顺序：**pm 的（项目 → 全局）→ luarocks 的（项目 → 全局）→ 用户自己原来的**。
///
/// - pm 的项目树：当前目录的 `.zilu/modules/`
/// - pm 的全局树：`~/.zilu/`
/// - luarocks 的项目树：当前目录的 `.lua_modules/`
/// - luarocks 的全局树：`~/.luarocks/`
/// - 用户原有的：留在最后 —— 里面通常已经有 luarocks 配好的路径
///
/// 树里面按 lib/lua/<版本>（C 模块）与 share/lua/<版本>（Lua 模块）分开 ——
/// 跟 luarocks 的树一个形状，两边对称。
///
/// 不用 eval `$(zilu path)`：宿主启动时就注好了。
fn searchPaths(ctx: *main_mod.Ctx, flavor: []const u8) !SearchPaths {
    const ext = if (builtin.os.tag == .windows) ".dll" else ".so";

    var cpath: std.ArrayList(u8) = .empty;
    var path: std.ArrayList(u8) = .empty;

    const Tree = struct { root: []const u8 };

    // ---- pm 的项目树（当前目录）----
    const project_root = try main_mod.paths_mod.Paths.projectRoot(ctx.arena, ctx.environ);
    const pm_project = Tree{ .root = try std.fs.path.join(ctx.arena, &.{ project_root, "modules" }) };
    // ---- pm 的全局树 ----
    const pm_global = Tree{ .root = ctx.paths.root };
    // ---- luarocks 的项目树（当前目录）----
    const lr_project = Tree{ .root = ".lua_modules" };
    // ---- luarocks 的全局树 ----
    const lr_global = Tree{ .root = ctx.environ.get("ZILU_LUAROCKS_TREE") orelse blk: {
        const home = ctx.environ.get("HOME") orelse ctx.environ.get("USERPROFILE") orelse break :blk "";
        break :blk try std.fs.path.join(ctx.arena, &.{ home, ".luarocks" });
    } };

    const trees = [_]Tree{ pm_project, pm_global, lr_project, lr_global };

    for (trees) |tree| {
        if (tree.root.len == 0) continue;

        const lib = try std.fs.path.join(ctx.arena, &.{ tree.root, "lib", "lua", flavor });
        const share = try std.fs.path.join(ctx.arena, &.{ tree.root, "share", "lua", flavor });

        // 树不存在就别写进去 —— 免得路径里挂着空目录
        if (dirExists(ctx, lib)) {
            try cpath.appendSlice(ctx.arena, try std.fmt.allocPrint(ctx.arena, "{s}/?{s};{s}/?/init{s};", .{ lib, ext, lib, ext }));
        }
        if (dirExists(ctx, share)) {
            try path.appendSlice(ctx.arena, try std.fmt.allocPrint(ctx.arena, "{s}/?.lua;{s}/?/init.lua;", .{ share, share }));
        }
    }

    // ---- 用户自己原来的：留在最后 ----
    // 里面有 luarocks 配好的路径，也可能是用户自己的目录。
    if (ctx.environ.get("LUA_CPATH")) |old| {
        try cpath.appendSlice(ctx.arena, old);
        try cpath.append(ctx.arena, ';');
    }
    if (ctx.environ.get("LUA_PATH")) |old| {
        try path.appendSlice(ctx.arena, old);
        try path.append(ctx.arena, ';');
    }
    // ";;" 结尾 = 把默认路径接在后面（系统装的那些）
    try cpath.appendSlice(ctx.arena, ";;");
    try path.appendSlice(ctx.arena, "./?.lua;./?/init.lua;;");

    return .{
        .path = path.items,
        .cpath = cpath.items,
    };
}

fn dirExists(ctx: *main_mod.Ctx, dir: []const u8) bool {
    std.Io.Dir.cwd().access(ctx.io, dir, .{}) catch return false;
    return true;
}

/// 我们有库的几个 Lua 版本。
const supported_flavors = [_][]const u8{ "5.1", "5.3", "5.4", "5.5" };

/// 候选解释器，按"新的优先"排。
///
/// 名字只是线索 —— 真正说了算的是解释器自己报的版本：
/// PATH 里的 `lua` 可能是任何一版，认名字会挑错库。
const candidate_bins = [_][]const u8{
    "lua5.5", "lua55",
    "lua5.4", "lua54",
    "lua5.3", "lua53",
    "lua5.1", "lua51",
    "luajit",
    "lua",
};

/// 找机器上的解释器。
///
/// `flavor` 是点名的那一版（"5.1" / "5.3" / "5.4" / "5.5" / "luajit"），
/// 或者 "latest" —— "最新版"是意图，不是硬要求某个版本号，
/// 机器上有什么就用什么，库跟着解释器走。
fn findInterpreter(ctx: *main_mod.Ctx, flavor: []const u8) !Interpreter {
    var best: ?Interpreter = null;
    var best_rank: i32 = -1;

    for (candidate_bins) |bin| {
        const path = (try findExecutable(ctx, bin)) orelse continue;

        if (std.mem.eql(u8, flavor, "luajit")) {
            if (!std.mem.eql(u8, bin, "luajit")) continue;
            return .{ .path = path, .lib_flavor = "5.1" };
        }

        const detected = (try probeFlavor(ctx, path)) orelse continue;

        if (!std.mem.eql(u8, flavor, "latest")) {
            if (!std.mem.eql(u8, detected, flavor)) continue;
            return .{ .path = path, .lib_flavor = detected };
        }

        const rank = flavorRank(detected);
        if (rank > best_rank) {
            best_rank = rank;
            best = .{ .path = path, .lib_flavor = detected };
        }
    }

    if (best) |found| return found;

    try ctx.out.eprint(
        "zilu: 机器上没有 Lua {s} 的解释器\n" ++
            "装了就行（或者只用 zilu run 跑 .luau 脚本 —— Luau 是内嵌的）\n",
        .{flavor},
    );
    return error.NoInterpreter;
}

/// 版本号排序用的权重：5.5 比 5.4 新。
fn flavorRank(flavor: []const u8) i32 {
    if (std.mem.eql(u8, flavor, "5.5")) return 55;
    if (std.mem.eql(u8, flavor, "5.4")) return 54;
    if (std.mem.eql(u8, flavor, "5.3")) return 53;
    if (std.mem.eql(u8, flavor, "5.1")) return 51;
    return -1;
}

/// 问解释器它自己是什么版本。
///
/// 跑 `lua -e "io.write(_VERSION)"` —— 比 `-v` 稳：`-v` 有的版本写 stderr，
/// 而且不同发行版还会在后面加一堆话。
fn probeFlavor(ctx: *main_mod.Ctx, path: []const u8) !?[]const u8 {
    const argv = [_][]const u8{ path, "-e", "io.write(_VERSION)" };

    var child = std.process.spawn(ctx.io, .{
        .argv = &argv,
        .stdout = .pipe,
        .stderr = .ignore,
    }) catch return null;

    const text = readAll(child.stdout);
    _ = child.wait(ctx.io) catch {};

    return parseFlavor(text);
}

/// 从 "Lua 5.4.6" 里认出 "5.4"。
///
/// 认不出来的（5.2 之类）就当 5.1 —— 那版的 C API 跟 5.1 兼容得最近。
fn parseFlavor(text: []const u8) ?[]const u8 {
    const idx = std.mem.indexOf(u8, text, "Lua ") orelse return null;
    const rest = text[idx + 4 ..];

    var digits: [8]u8 = undefined;
    var len: usize = 0;
    var seen_dot = false;
    for (rest) |c| {
        if (c == '.') {
            if (seen_dot) break;
            seen_dot = true;
            if (len == 0 or len >= digits.len) break;
            digits[len] = '.';
            len += 1;
            continue;
        }
        if (c < '0' or c > '9') break;
        if (len >= digits.len) break;
        digits[len] = c;
        len += 1;
    }

    const version = digits[0..len];
    if (version.len == 0) return null;

    for (supported_flavors) |flavor| {
        if (std.mem.eql(u8, version, flavor)) return flavor;
    }
    if (std.mem.eql(u8, version, "5.2")) return "5.1";
    return null;
}

/// 把一个管道读完。
fn readAll(file: ?std.Io.File) []const u8 {
    const handle = file orelse return "";

    var out: std.Io.Writer.Allocating = .init(std.heap.c_allocator);
    defer out.deinit();

    var buffer: [4096]u8 = undefined;
    var reader = handle.reader(ctxIo(), &buffer);
    _ = reader.interface.streamRemaining(&out.writer) catch {};

    return out.toOwnedSlice() catch "";
}

/// 起子进程要真正的线程池 —— 单线程的全局 Io 不能开子进程。
var g_threaded: ?std.Io.Threaded = null;

fn ctxIo() std.Io {
    if (g_threaded == null) {
        g_threaded = std.Io.Threaded.init(std.heap.c_allocator, .{});
    }
    return g_threaded.?.io();
}

/// 在 PATH 里找可执行文件。
fn findExecutable(ctx: *main_mod.Ctx, name: []const u8) !?[]const u8 {
    const path_env = ctx.environ.get("PATH") orelse return null;

    var it = std.mem.splitScalar(u8, path_env, ':');
    while (it.next()) |dir| {
        if (dir.len == 0) continue;
        const full = try std.fs.path.join(ctx.arena, &.{ dir, name });
        const stat = std.Io.Dir.cwd().statFile(ctx.io, full, .{}) catch continue;
        if (stat.kind != .file) continue;
        // 可执行？
        if (std.Io.Dir.cwd().access(ctx.io, full, .{})) |_| {} else |_| continue;
        return full;
    }
    return null;
}
