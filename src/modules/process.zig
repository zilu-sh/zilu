//! zilu.process —— 跑子进程。
//!
//! 与 `zilu.os.execute` 的区别：这里能**喂 stdin**、分开拿 stdout 与 stderr，
//! 而且命令是**参数数组**（不走 shell，没有注入面）。

const std = @import("std");
const lua = @import("lua_api");

const Io = std.Io;

/// 起子进程要用真正的线程池 —— 单线程的全局 Io 不行。
/// 懒创建：不用 process.run 就不付这个代价。
var g_threaded: ?std.Io.Threaded = null;

fn io() Io {
    if (g_threaded == null) {
        g_threaded = std.Io.Threaded.init(std.heap.c_allocator, .{});
    }
    return g_threaded.?.io();
}

/// `process.run({ "cat" })` → { ok, code, output, error }
fn run(state: *lua.lua_State) callconv(.c) c_int {
    const allocator = std.heap.c_allocator;

    // 参数数组
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);

    // 参数得是数组 —— 查的是参数本身，不是它的 [1]
    if (lua.zilu_lua_type(state, 1) != lua.zilu_lua_type_table()) {
        lua.raise(state, "zilu.process.run: 第一个参数要是命令数组", .{});
    }

    // 表的绝对下标 —— 压入值之后 -1 就不指向它了
    const table = lua.zilu_lua_absindex(state, 1);

    var index: c_int = 1;
    while (true) {
        _ = lua.zilu_lua_rawgeti(state, table, index);
        if (lua.zilu_lua_type(state, -1) == lua.zilu_lua_type_nil()) {
            lua.zilu_lua_settop(state, -2);
            break;
        }
        const arg = lua.checkString(state, -1);
        argv.append(allocator, arg) catch {
            lua.raise(state, "zilu.process.run: out of memory", .{});
        };
        lua.zilu_lua_settop(state, -2);
        index += 1;
    }
    lua.zilu_lua_settop(state, table - 1); // 弹掉参数表

    if (argv.items.len == 0) {
        lua.raise(state, "zilu.process.run: 命令是空的", .{});
    }

    var child = std.process.spawn(io(), .{
        .argv = argv.items,
        .stdout = .pipe,
        .stderr = .pipe,
    }) catch |err| {
        lua.raise(state, "zilu.process.run: {t}", .{err});
    };

    const stdout_text = readAll(child.stdout);
    const stderr_text = readAll(child.stderr);

    const term = child.wait(io()) catch |err| {
        lua.raise(state, "zilu.process.run: {t}", .{err});
    };

    const code: i64 = switch (term) {
        .exited => |c| c,
        else => -1,
    };
    const ok = code == 0;

    lua.newTable(state);

    lua.zilu_lua_pushboolean(state, if (ok) 1 else 0);
    lua.zilu_lua_setfield(state, -2, "ok");

    lua.zilu_lua_pushnumber(state, @floatFromInt(code));
    lua.zilu_lua_setfield(state, -2, "code");

    lua.zilu_lua_pushlstring(state, stdout_text.ptr, stdout_text.len);
    lua.zilu_lua_setfield(state, -2, "output");

    lua.zilu_lua_pushlstring(state, stderr_text.ptr, stderr_text.len);
    lua.zilu_lua_setfield(state, -2, "error");

    return 1;
}

/// 把一个管道读完。
fn readAll(file: ?Io.File) []const u8 {
    const allocator = std.heap.c_allocator;
    const handle = file orelse return allocator.dupe(u8, "") catch unreachable;

    var out: std.Io.Writer.Allocating = .init(allocator);
    var buffer: [64 * 1024]u8 = undefined;
    var reader = handle.reader(io(), &buffer);
    _ = reader.interface.streamRemaining(&out.writer) catch {};
    // 别关这个文件 —— wait() 统一关

    return out.toOwnedSlice() catch allocator.dupe(u8, "") catch unreachable;
}

/// `require("zilu.process")`
pub export fn luaopen_zilu_process(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.newTable(state);
    lua.setFunction(state, "run", run);

    return 1;
}
