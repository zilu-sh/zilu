//! zilu 宿主与插件之间的 ABI —— 类型定义。
//!
//! 与 include/zilu_api_v1.h 一一对应（C 插件作者看那份）。
//! 两份必须同时改：src/abi_check.c 会在编译期与测试期比对两边的
//! 字段偏移与结构体大小，对不上就直接失败。
//!
//! 这个文件会被原样写到 ~/.zilu/include/zilu_api_v1.zig，
//! 插件通过 `zig build-lib --dep zilu_api -Mzilu_api=...` 引入它。

const std = @import("std");

pub const abi_version: u32 = 1;

/// 宿主 Lua 状态的不透明句柄。插件永远拿不到 lua_State。
pub const State = opaque {};

/// 插件实现的 Lua 函数。返回值通过 Api 的 ret_* 给出。
pub const LuaFn = *const fn (state: *State, userdata: ?*anyopaque) callconv(.c) c_int;

/// 宿主提供给插件的函数指针表。
pub const Api = extern struct {
    version: u32,

    alloc: *const fn (size: usize) callconv(.c) ?*anyopaque,
    dealloc: *const fn (ptr: ?*anyopaque, size: usize) callconv(.c) void,

    arg_count: *const fn (state: *State) callconv(.c) c_int,
    arg_is_string: *const fn (state: *State, idx: c_int) callconv(.c) c_int,
    arg_string: *const fn (state: *State, idx: c_int, len: *usize) callconv(.c) ?[*:0]const u8,
    arg_number: *const fn (state: *State, idx: c_int) callconv(.c) f64,
    arg_bool: *const fn (state: *State, idx: c_int) callconv(.c) c_int,

    ret_nil: *const fn (state: *State) callconv(.c) void,
    ret_bool: *const fn (state: *State, value: c_int) callconv(.c) void,
    ret_number: *const fn (state: *State, value: f64) callconv(.c) void,
    ret_string: *const fn (state: *State, bytes: [*c]const u8, len: usize) callconv(.c) void,
    ret_error: *const fn (state: *State, message: [*c]const u8) callconv(.c) void,
};

/// 插件导出的一张函数表。
pub const Func = extern struct {
    name: ?[*:0]const u8,
    func: ?LuaFn,
};

pub const Module = extern struct {
    name: ?[*:0]const u8,
    funcs: ?[*]const Func,
};

/// 插件入口：返回 0 表示成功，并通过 out 交出模块描述符。
pub const PluginInitFn = *const fn (api: *const Api, out: *?*const Module) callconv(.c) c_int;

pub const plugin_init_symbol = "zilu_plugin_init";
