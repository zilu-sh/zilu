//! zilu —— 用 Zig 写的 Lua 库。
//!
//! 加载方式：
//!
//! - 普通 Lua（5.1 / 5.4）：`require("zilu")`，把 zilu.so / zilu.dll 放进
//!   package.cpath 指得到的地方就行。
//! - Luau：Luau 没有 package 库，宿主自己 dlopen 再调 `luaopen_zilu`。
//! - 子模块也可以单独 require：`require("zilu.fs")` / `require("zilu.json")`。
//!
//! 宿主必须把 Lua 的符号导出（Linux `-rdynamic`，macOS `-Wl,-export_dynamic`），
//! 否则这个动态库找不到宿主里的 lua_* 函数 —— 这是所有 Lua C 模块的通用要求。

const std = @import("std");
const lua = @import("lua_api.zig");
const mod_fs = @import("mod_fs.zig");
const mod_json = @import("mod_json.zig");

/// `require("zilu")` —— 返回一张表，下面挂着各模块。
///
/// 参数写成 `*anyopaque` 而不是 `*lua_State`：对外它就是 Lua 约定的
/// `int luaopen_zilu(lua_State*)`，指针的 ABI 完全一样，但这样命令行宿主
/// 也能直接把同一个函数当回调传进去，不用做函数指针转换。
pub const version = "0.2.0";

pub export fn luaopen_zilu(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.zilu_lua_createtable(state, 0, 0);

    lua.zilu_lua_pushlstring(state, version.ptr, version.len);
    lua.zilu_lua_setfield(state, -2, "version");

    mod_fs.register(state);
    lua.zilu_lua_setfield(state, -2, "fs");

    mod_json.register(state);
    lua.zilu_lua_setfield(state, -2, "json");

    return 1;
}

/// `require("zilu.fs")`
pub export fn luaopen_zilu_fs(L: *anyopaque) callconv(.c) c_int {
    mod_fs.register(@ptrCast(L));
    return 1;
}

/// `require("zilu.json")`
pub export fn luaopen_zilu_json(L: *anyopaque) callconv(.c) c_int {
    mod_json.register(@ptrCast(L));
    return 1;
}
