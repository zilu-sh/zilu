//! Lua C API —— 手写的可移植子集。
//!
//! 为什么手写而不 translate-c：
//!
//! - zilu 要同时在 **Lua 5.1 / 5.4 / Luau** 里能用，这三家的 C API 有细微差别；
//!   挑一个子集手写，比翻译整份头文件更能保证"只用三边都有的符号"。
//! - 编译基线是 Lua 5.1（覆盖面最广，LuaJIT 也兼容）。
//!
//! 而且符号名统一走**桥**（`src/bridge/lua_bridge.cpp`）：普通 Lua 的 Lua API 是
//! C 链接，Luau 的是 C++ 名字修饰 —— 桥把两边都变成同一组 `zilu_lua_*`。
//!
//! 刻意**不用**的符号：
//!
//! | 符号 | 为什么 |
//! |---|---|
//! | `luaL_error` | 5.1 是真函数，5.4/Luau 是宏（展开成 `luaL_errorL`）—— 5.1 头文件编出来的库在 5.4 里找不到符号 |
//! | `luaL_errorL` | 5.1 没有 |
//! | `lua_objlen` | 5.4 删了 |
//! | `lua_rawlen` | 5.1 没有 |
//! | `lua_pushinteger` | 5.1 没有（5.1 的整数就是 double） |
//! | `luaL_checkinteger` | 5.1 没有 |
//!
//! 报错统一走 `lua_pushstring` + `lua_error`；整数一律按 double 传，
//! 2^53 以内精确。

const std = @import("std");

pub const lua_State = opaque {};

/// Lua 的 C 函数类型。Lua 5.1 的 `lua_CFunction` 是 `int (*)(lua_State*)`。
pub const lua_CFunction = ?*const fn (*lua_State) callconv(.c) c_int;

/// Lua 的分配器函数类型：`void* (*)(void *ud, void *ptr, size_t osize, size_t nsize)`。
pub const lua_Alloc = ?*const fn (?*anyopaque, ?*anyopaque, usize, usize) callconv(.c) ?*anyopaque;

// 类型常量由桥给出：Luau 的枚举顺序跟普通 Lua 不一样（多了 LUA_TVECTOR），
// 硬编码会在 Luau 里把表认成字符串。
pub extern fn zilu_lua_type_nil() c_int;
pub extern fn zilu_lua_isnoneornil(L: *lua_State, idx: c_int) c_int;
pub extern fn zilu_lua_type_boolean() c_int;
pub extern fn zilu_lua_type_number() c_int;
pub extern fn zilu_lua_type_string() c_int;
pub extern fn zilu_lua_type_table() c_int;

// ---------- 状态 ----------

pub extern fn zilu_luaL_newstate() ?*lua_State;
pub extern fn zilu_lua_close(L: *lua_State) void;
pub extern fn zilu_luaL_openlibs(L: *lua_State) void;

// ---------- 栈 ----------

pub extern fn zilu_lua_gettop(L: *lua_State) c_int;
pub extern fn zilu_lua_settop(L: *lua_State, idx: c_int) void;
pub extern fn zilu_lua_pushvalue(L: *lua_State, idx: c_int) void;

// ---------- 压值 ----------

pub extern fn zilu_lua_pushnil(L: *lua_State) void;
pub extern fn zilu_lua_pushnumber(L: *lua_State, n: f64) void;
pub extern fn zilu_lua_pushboolean(L: *lua_State, b: c_int) void;
pub extern fn zilu_lua_pushlstring(L: *lua_State, s: [*c]const u8, len: usize) void;
pub extern fn zilu_lua_pushstring(L: *lua_State, s: [*c]const u8) void;
pub extern fn zilu_lua_pushcclosure(L: *lua_State, func: lua_CFunction, n: c_int) void;

// ---------- 表 ----------

pub extern fn zilu_lua_createtable(L: *lua_State, narr: c_int, nrec: c_int) void;
pub extern fn zilu_lua_getfield(L: *lua_State, idx: c_int, k: [*c]const u8) c_int;
pub extern fn zilu_lua_setfield(L: *lua_State, idx: c_int, k: [*c]const u8) void;
pub extern fn zilu_lua_settable(L: *lua_State, idx: c_int) void;
pub extern fn zilu_lua_remove(L: *lua_State, idx: c_int) void;
pub extern fn zilu_lua_pushlightuserdata(L: *lua_State, p: ?*anyopaque) void;
pub extern fn zilu_lua_touserdata(L: *lua_State, idx: c_int) ?*anyopaque;
pub extern fn zilu_lua_getupvalue(L: *lua_State, funcindex: c_int, n: c_int) void;
pub extern fn zilu_lua_upvalueindex(n: c_int) c_int;
pub extern fn zilu_lua_rawseti(L: *lua_State, idx: c_int, n: c_int) void;
pub extern fn zilu_lua_rawgeti(L: *lua_State, idx: c_int, n: c_int) c_int;
pub extern fn zilu_lua_next(L: *lua_State, idx: c_int) c_int;
pub extern fn zilu_lua_absindex(L: *lua_State, idx: c_int) c_int;

// ---------- 取值 ----------

pub extern fn zilu_lua_tolstring(L: *lua_State, idx: c_int, len: ?*usize) [*c]const u8;
pub extern fn zilu_lua_tonumber(L: *lua_State, idx: c_int) f64;
pub extern fn zilu_lua_toboolean(L: *lua_State, idx: c_int) c_int;
pub extern fn zilu_lua_type(L: *lua_State, idx: c_int) c_int;

// ---------- 报错 ----------

pub extern fn zilu_lua_error(L: *lua_State) void;

// ---------- 分配器 ----------

pub extern fn zilu_lua_getallocf(L: *lua_State, ud: ?*?*anyopaque) lua_Alloc;

// ---------- 取参（辅助库） ----------

pub extern fn zilu_luaL_checklstring(L: *lua_State, idx: c_int, len: ?*usize) [*c]const u8;
pub extern fn zilu_luaL_checknumber(L: *lua_State, idx: c_int) f64;
pub extern fn zilu_luaL_optlstring(L: *lua_State, idx: c_int, def: ?[*:0]const u8, len: ?*usize) [*c]const u8;
pub extern fn zilu_luaL_optnumber(L: *lua_State, idx: c_int, def: f64) f64;

// ---------- 辅助 ----------

/// 抛一个 Lua 错误（不走 luaL_error —— 它在三个 Lua 版本里形态不同）。
pub fn raise(L: *lua_State, comptime fmt: []const u8, args: anytype) noreturn {
    const msg = std.fmt.allocPrintSentinel(std.heap.c_allocator, fmt, args, 0) catch "out of memory";
    zilu_lua_pushstring(L, msg.ptr);
    zilu_lua_error(L);
    unreachable;
}

/// 取一个字符串参数（1 起）。允许含 NUL。
pub fn checkString(L: *lua_State, idx: c_int) []const u8 {
    var len: usize = 0;
    const p = zilu_luaL_checklstring(L, idx, &len);
    return @as([*]const u8, @ptrCast(p))[0..len];
}

/// 取一个可选字符串参数。
pub fn optString(L: *lua_State, idx: c_int, def: ?[]const u8) ?[]const u8 {
    if (zilu_lua_isnoneornil(L, idx) != 0) return def;
    return checkString(L, idx);
}

/// 取一个数字参数。
pub fn checkNumber(L: *lua_State, idx: c_int) f64 {
    return zilu_luaL_checknumber(L, idx);
}

/// 取一个可选数字参数。
pub fn optNumber(L: *lua_State, idx: c_int, def: f64) f64 {
    if (zilu_lua_isnoneornil(L, idx) != 0) return def;
    return zilu_luaL_checknumber(L, idx);
}

/// 建一张新表并留在栈顶。
pub fn newTable(L: *lua_State) void {
    zilu_lua_createtable(L, 0, 0);
}

/// 把栈顶的值塞进表里的一个字段（弹出该值）。
pub fn setField(L: *lua_State, name: [:0]const u8) void {
    zilu_lua_setfield(L, -2, name.ptr);
}

/// 往栈顶的表里放一个函数。
pub fn setFunction(L: *lua_State, name: [:0]const u8, func: lua_CFunction) void {
    zilu_lua_pushcclosure(L, func, 0);
    setField(L, name);
}
