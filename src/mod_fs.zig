//! zilu.fs —— 文件与目录。
//!
//! 这一块对应 parquet-cli 里用 Rust 写的 `stdlib.rs` 的 io 部分：
//! 读文件、写文件、看目录。底下换成 Zig 的 std.fs。

const std = @import("std");
const lua = @import("lua_api.zig");
const lua_alloc = @import("lua_alloc.zig");

const Io = std.Io;

/// 单线程的全局 Io 实例 —— 库不该自己起线程，也不该要求宿主初始化什么。
fn io() Io {
    return std.Io.Threaded.global_single_threaded.io();
}

fn gpa(L: *lua.lua_State) std.mem.Allocator {
    return lua_alloc.of(L) orelse std.heap.c_allocator;
}

/// 读整个文件，返回字符串。
fn readFile(L: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(L, 1);
    const limit: Io.Limit = .limited(256 * 1024 * 1024);

    const data = Io.Dir.cwd().readFileAlloc(io(), path, gpa(L), limit) catch |err| {
        lua.raise(L, "zilu.fs.read_file: {s}: {t}", .{ path, err });
    };
    defer gpa(L).free(data);

    lua.zilu_lua_pushlstring(L, data.ptr, data.len);
    return 1;
}

/// 写文件。
fn writeFile(L: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(L, 1);
    const data = lua.checkString(L, 2);

    Io.Dir.cwd().writeFile(io(), .{ .sub_path = path, .data = data }) catch |err| {
        lua.raise(L, "zilu.fs.write_file: {s}: {t}", .{ path, err });
    };

    lua.zilu_lua_pushnil(L);
    return 1;
}

/// 路径存不存在。
fn exists(L: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(L, 1);
    const found = blk: {
        _ = Io.Dir.cwd().statFile(io(), path, .{}) catch break :blk false;
        break :blk true;
    };
    lua.zilu_lua_pushboolean(L, if (found) 1 else 0);
    return 1;
}

/// 列目录：返回一张表，元素是名字（字符串）。
fn listDir(L: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(L, 1);

    var dir = Io.Dir.cwd().openDir(io(), path, .{ .iterate = true }) catch |err| {
        lua.raise(L, "zilu.fs.list_dir: {s}: {t}", .{ path, err });
    };
    defer dir.close(io());

    lua.zilu_lua_createtable(L, 0, 0);

    var it = dir.iterate();
    var n: c_int = 0;
    while (it.next(io()) catch null) |entry| {
        if (std.mem.eql(u8, entry.name, ".") or std.mem.eql(u8, entry.name, "..")) continue;
        lua.zilu_lua_pushstring(L, entry.name.ptr);
        n += 1;
        lua.zilu_lua_rawseti(L, -2, n);
    }

    return 1;
}

/// 建目录（含父目录）。
fn mkdir(L: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(L, 1);
    Io.Dir.cwd().createDirPath(io(), path) catch |err| {
        lua.raise(L, "zilu.fs.mkdir: {s}: {t}", .{ path, err });
    };
    lua.zilu_lua_pushnil(L);
    return 1;
}

/// 删掉一个文件。
fn remove(L: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(L, 1);
    Io.Dir.cwd().deleteFile(io(), path) catch |err| {
        lua.raise(L, "zilu.fs.remove: {s}: {t}", .{ path, err });
    };
    lua.zilu_lua_pushnil(L);
    return 1;
}

/// 把模块装进栈顶的新表。
pub fn register(L: *lua.lua_State) void {
    lua.newTable(L);
    lua.setFunction(L, "read_file", readFile);
    lua.setFunction(L, "write_file", writeFile);
    lua.setFunction(L, "exists", exists);
    lua.setFunction(L, "list_dir", listDir);
    lua.setFunction(L, "mkdir", mkdir);
    lua.setFunction(L, "remove", remove);
}
