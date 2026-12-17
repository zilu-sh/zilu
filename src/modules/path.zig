//! zilu.path —— 路径处理。
//!
//! Zig 的 std.fs.path 在这边：join、dirname、basename、extension 都是跨平台的。

const std = @import("std");
const lua = @import("lua_api");

/// `path.join("a", "b", "c.txt")` → "a/b/c.txt"
///
/// 也接受一张表：`path.join({"a", "b"})`。
fn join(state: *lua.lua_State) callconv(.c) c_int {
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(std.heap.c_allocator);

    if (lua.zilu_lua_type(state, 1) == lua.zilu_lua_type_table()) {
        // 一张表：逐个取
        const table = lua.zilu_lua_absindex(state, 1);
        var index: c_int = 1;
        while (true) {
            _ = lua.zilu_lua_rawgeti(state, table, index);
            if (lua.zilu_lua_type(state, -1) == lua.zilu_lua_type_nil()) {
                lua.zilu_lua_settop(state, -2);
                break;
            }
            const part = lua.checkString(state, -1);
            parts.append(std.heap.c_allocator, part) catch {
                lua.raise(state, "zilu.path.join: out of memory", .{});
            };
            lua.zilu_lua_settop(state, -2);
            index += 1;
        }
    } else {
        // 可变参数
        const count = lua.zilu_lua_gettop(state);
        var index: c_int = 1;
        while (index <= count) : (index += 1) {
            const part = lua.checkString(state, index);
            parts.append(std.heap.c_allocator, part) catch {
                lua.raise(state, "zilu.path.join: out of memory", .{});
            };
        }
    }

    const joined = std.fs.path.join(std.heap.c_allocator, parts.items) catch {
        lua.raise(state, "zilu.path.join: out of memory", .{});
    };
    defer std.heap.c_allocator.free(joined);

    lua.zilu_lua_pushlstring(state, joined.ptr, joined.len);
    return 1;
}

/// `path.dirname(p)` → "a/b" → "a"
fn dirname(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    const result = std.fs.path.dirname(path) orelse "";
    lua.zilu_lua_pushlstring(state, result.ptr, result.len);
    return 1;
}

/// `path.basename(p)` → "a/b.txt" → "b.txt"
fn basename(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    const result = std.fs.path.basename(path);
    lua.zilu_lua_pushlstring(state, result.ptr, result.len);
    return 1;
}

/// `path.extension(p)` → "a/b.txt" → ".txt"
fn extension(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    const result = std.fs.path.extension(path);
    lua.zilu_lua_pushlstring(state, result.ptr, result.len);
    return 1;
}

/// `path.stem(p)` → "a/b.txt" → "b"
fn stem(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    const result = std.fs.path.stem(path);
    lua.zilu_lua_pushlstring(state, result.ptr, result.len);
    return 1;
}

/// `path.is_absolute(p)` → 布尔
fn isAbsolute(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    lua.zilu_lua_pushboolean(state, if (std.fs.path.isAbsolute(path)) 1 else 0);
    return 1;
}

/// `require("zilu.path")`
pub export fn luaopen_zilu_path(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.newTable(state);
    lua.setFunction(state, "join", join);
    lua.setFunction(state, "dirname", dirname);
    lua.setFunction(state, "basename", basename);
    lua.setFunction(state, "extension", extension);
    lua.setFunction(state, "stem", stem);
    lua.setFunction(state, "is_absolute", isAbsolute);

    return 1;
}
