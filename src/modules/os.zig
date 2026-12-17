//! zilu.os —— 操作系统那部分：跑命令、读环境变量、看目录。
//!
//! 口径对着 parquet-cli 的 `stdlib.rs` 里的 os 模块。
//! 注意 Luau 与 Lua 5.4 自带 os 库（时间、日期、环境变量）；这个模块补的是
//! 它们没有的：跑命令、看目录、改文件。

const std = @import("std");
const lua = @import("lua_api");

const Io = std.Io;

/// 子进程需要真正的线程池 —— 单线程的全局 Io 起不了子进程。
/// 懒创建：不用 os.execute 就不付这个代价。
var g_threaded: ?std.Io.Threaded = null;

fn io() Io {
    if (g_threaded == null) {
        g_threaded = std.Io.Threaded.init(std.heap.c_allocator, .{});
    }
    return g_threaded.?.io();
}

/// 从进程环境里找一个变量。
fn getenv(name: []const u8) ?[]const u8 {
    // 走 C 的 getenv，不碰 `environ` 那个全局变量：
    // Windows 的 CRT 里它叫 `_environ`，引用 `environ` 链接就失败。
    const c_name = std.fmt.allocPrintSentinel(std.heap.c_allocator, "{s}", .{name}, 0) catch return null;
    defer std.heap.c_allocator.free(c_name);

    const value = crt.getenv(c_name.ptr) orelse return null;
    return std.mem.span(value);
}

/// C 的 getenv —— 标准库里的那个，各家 CRT 都有。
const crt = struct {
    extern fn getenv(name: [*:0]const u8) ?[*:0]const u8;
};

/// `os.getenv(name)` → 字符串或 nil
fn envGet(state: *lua.lua_State) callconv(.c) c_int {
    const name = lua.checkString(state, 1);
    if (getenv(name)) |value| {
        lua.zilu_lua_pushlstring(state, value.ptr, value.len);
    } else {
        lua.zilu_lua_pushnil(state);
    }
    return 1;
}

/// `os.execute(command)` → { ok, seconds, code, output, error }
fn execute(state: *lua.lua_State) callconv(.c) c_int {
    const command = lua.checkString(state, 1);

    const shell: []const []const u8 = if (@import("builtin").os.tag == .windows)
        &.{ "cmd", "/c", command }
    else
        &.{ "sh", "-c", command };

    const started = std.Io.Clock.awake.now(io()).nanoseconds;
    const result = std.process.run(std.heap.c_allocator, io(), .{ .argv = shell }) catch |err| {
        lua.raise(state, "zilu.os.execute: {t}", .{err});
    };
    const elapsed = std.Io.Clock.awake.now(io()).nanoseconds - started;
    const seconds = @as(f64, @floatFromInt(elapsed)) / std.time.ns_per_s;

    defer std.heap.c_allocator.free(result.stdout);
    defer std.heap.c_allocator.free(result.stderr);

    const code: i64 = switch (result.term) {
        .exited => |c| c,
        else => -1,
    };
    const ok = result.term.success();

    // { ok, seconds, code, output, error }
    lua.zilu_lua_createtable(state, 0, 5);

    lua.zilu_lua_pushboolean(state, if (ok) 1 else 0);
    lua.zilu_lua_setfield(state, -2, "ok");

    lua.zilu_lua_pushnumber(state, seconds);
    lua.zilu_lua_setfield(state, -2, "seconds");

    lua.zilu_lua_pushnumber(state, @floatFromInt(code));
    lua.zilu_lua_setfield(state, -2, "code");

    lua.zilu_lua_pushlstring(state, result.stdout.ptr, result.stdout.len);
    lua.zilu_lua_setfield(state, -2, "output");

    lua.zilu_lua_pushlstring(state, result.stderr.ptr, result.stderr.len);
    lua.zilu_lua_setfield(state, -2, "error");

    return 1;
}

/// `os.listdir(path)` → 名字数组（排序过）
fn listdir(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);

    var dir = Io.Dir.cwd().openDir(io(), path, .{ .iterate = true }) catch |err| {
        lua.raise(state, "zilu.os.listdir: {s}: {t}", .{ path, err });
    };
    defer dir.close(io());

    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(std.heap.c_allocator);

    var it = dir.iterate();
    while (it.next(io()) catch null) |entry| {
        if (std.mem.eql(u8, entry.name, ".") or std.mem.eql(u8, entry.name, "..")) continue;
        names.append(std.heap.c_allocator, entry.name) catch {
            lua.raise(state, "zilu.os.listdir: out of memory", .{});
        };
    }

    std.mem.sort([]const u8, names.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lessThan);

    lua.zilu_lua_createtable(state, @intCast(names.items.len), 0);
    for (names.items, 0..) |name, i| {
        lua.zilu_lua_pushlstring(state, name.ptr, name.len);
        lua.zilu_lua_rawseti(state, -2, @intCast(i + 1));
    }

    return 1;
}

/// `os.mkdir(path)` —— 连父目录一起建
fn mkdir(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    Io.Dir.cwd().createDirPath(io(), path) catch |err| {
        lua.raise(state, "zilu.os.mkdir: {s}: {t}", .{ path, err });
    };

    lua.zilu_lua_pushnil(state);
    return 1;
}

/// `os.remove(path)` —— 文件或目录（目录连内容一起删）
fn remove(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);

    const is_dir = blk: {
        const info = Io.Dir.cwd().statFile(io(), path, .{}) catch break :blk false;
        break :blk info.kind == .directory;
    };

    if (is_dir) {
        Io.Dir.cwd().deleteTree(io(), path) catch |err| {
            lua.raise(state, "zilu.os.remove: {s}: {t}", .{ path, err });
        };
    } else {
        Io.Dir.cwd().deleteFile(io(), path) catch |err| {
            lua.raise(state, "zilu.os.remove: {s}: {t}", .{ path, err });
        };
    }

    lua.zilu_lua_pushnil(state);
    return 1;
}

/// `os.rename(from, to)`
fn rename(state: *lua.lua_State) callconv(.c) c_int {
    const from = lua.checkString(state, 1);
    const to = lua.checkString(state, 2);

    Io.Dir.cwd().rename(from, Io.Dir.cwd(), to, io()) catch |err| {
        lua.raise(state, "zilu.os.rename: {s} -> {s}: {t}", .{ from, to, err });
    };

    lua.zilu_lua_pushnil(state);
    return 1;
}

/// `os.stat(path)` → { size, is_dir }
fn stat(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    const info = Io.Dir.cwd().statFile(io(), path, .{}) catch |err| {
        lua.raise(state, "zilu.os.stat: {s}: {t}", .{ path, err });
    };

    lua.zilu_lua_createtable(state, 0, 2);

    lua.zilu_lua_pushnumber(state, @floatFromInt(info.size));
    lua.zilu_lua_setfield(state, -2, "size");

    lua.zilu_lua_pushboolean(state, if (info.kind == .directory) 1 else 0);
    lua.zilu_lua_setfield(state, -2, "is_dir");

    return 1;
}

/// `require("zilu.os")`
pub export fn luaopen_zilu_os(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.newTable(state);
    lua.setFunction(state, "execute", execute);
    lua.setFunction(state, "getenv", envGet);
    lua.setFunction(state, "listdir", listdir);
    lua.setFunction(state, "mkdir", mkdir);
    lua.setFunction(state, "remove", remove);
    lua.setFunction(state, "rename", rename);
    lua.setFunction(state, "stat", stat);

    return 1;
}
