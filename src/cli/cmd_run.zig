const std = @import("std");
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
    if (std.mem.endsWith(u8, path, ".lua")) return "5.5";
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

    // 沙箱：io / os / dofile / loadfile / load / require / package / debug 都拿掉
    const preamble =
        \\io=nil os=nil dofile=nil loadfile=nil load=nil require=nil
        \\package=nil debug=nil collectgarbage=nil
    ;

    var environ = std.process.Environ.Map.init(ctx.gpa);
    defer environ.deinit();

    var it = ctx.environ.iterator();
    while (it.next()) |entry| {
        const kv = entry.key_ptr.*;
        const value = entry.value_ptr.*;
        environ.put(kv, value) catch {};
    }

    // zilu 的库按 Lua 版本分目录放 —— 用哪个解释器，就指哪个目录
    const lib_dir = try std.fs.path.join(ctx.arena, &.{ ctx.paths.root, "lib", "lua", found.lib_flavor });

    const cpath = if (sandboxed)
        "" // 沙箱里连系统的 C 模块都找不到
    else
        try std.fmt.allocPrint(ctx.arena, "{s}/?.so;{s}/?/init.so", .{ lib_dir, lib_dir });

    environ.put("LUA_CPATH", cpath) catch {};
    environ.put("LUA_PATH", "./?.lua;./?/init.lua;;") catch {};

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

/// 找机器上的解释器。
///
/// 候选按"新的优先"排；`--lua55` 找不到 5.5 就退到能跑的最高版本 ——
/// "最新版"是意图，不是硬要求某个版本号。
fn findInterpreter(ctx: *main_mod.Ctx, flavor: []const u8) !Interpreter {
    const Candidate = struct { bin: []const u8, lib: []const u8 };

    var candidates: [8]Candidate = undefined;
    var count: usize = 0;

    if (std.mem.eql(u8, flavor, "luajit")) {
        candidates[count] = .{ .bin = "luajit", .lib = "5.1" };
        count += 1;
    } else if (std.mem.eql(u8, flavor, "5.1")) {
        candidates[count] = .{ .bin = "lua5.1", .lib = "5.1" };
        candidates[count + 1] = .{ .bin = "lua51", .lib = "5.1" };
        candidates[count + 2] = .{ .bin = "lua", .lib = "5.1" };
        count += 3;
    } else if (std.mem.eql(u8, flavor, "5.3")) {
        candidates[count] = .{ .bin = "lua5.3", .lib = "5.3" };
        candidates[count + 1] = .{ .bin = "lua53", .lib = "5.3" };
        count += 2;
    } else if (std.mem.eql(u8, flavor, "5.4")) {
        candidates[count] = .{ .bin = "lua5.4", .lib = "5.4" };
        candidates[count + 1] = .{ .bin = "lua54", .lib = "5.4" };
        candidates[count + 2] = .{ .bin = "lua", .lib = "5.4" };
        count += 3;
    } else if (std.mem.eql(u8, flavor, "5.5")) {
        // 5.5 还没普及 —— 退到能跑的最高版本
        candidates[count] = .{ .bin = "lua5.5", .lib = "5.5" };
        candidates[count + 1] = .{ .bin = "lua55", .lib = "5.5" };
        candidates[count + 2] = .{ .bin = "lua5.4", .lib = "5.4" };
        candidates[count + 3] = .{ .bin = "lua54", .lib = "5.4" };
        candidates[count + 4] = .{ .bin = "lua", .lib = "5.4" };
        count += 5;
    }

    for (candidates[0..count]) |candidate| {
        if (try findExecutable(ctx, candidate.bin)) |path| {
            return .{ .path = path, .lib_flavor = candidate.lib };
        }
    }

    try ctx.out.eprint(
        "zilu: 机器上没有 Lua {s} 的解释器\n" ++
            "装了就行（或者只用 zilu run 跑 .luau 脚本 —— Luau 是内嵌的）\n",
        .{flavor},
    );
    return error.NoInterpreter;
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
