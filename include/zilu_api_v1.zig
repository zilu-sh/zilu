//! zilu ABI 模块的入口。
//!
//! 宿主与插件都 `import("zilu_api")`，拿到的类型来自 zilu_api_types.zig；
//! 这里额外把两份 ABI 原文嵌进二进制，`zilu install` 用它们铺到
//! ~/.zilu/include/，插件编译时就能引用。

const std = @import("std");

const types = @import("zilu_api_types.zig");

pub const abi_version = types.abi_version;
pub const State = types.State;
pub const LuaFn = types.LuaFn;
pub const Api = types.Api;
pub const Func = types.Func;
pub const Module = types.Module;
pub const PluginInitFn = types.PluginInitFn;
pub const plugin_init_symbol = types.plugin_init_symbol;

/// C 头文件原文：给 C / C++ 插件作者。
pub const c_header_source = @embedFile("zilu_api_v1.h");

/// Zig 版 ABI 原文：装插件时写到 ~/.zilu/include/zilu_api_v1.zig。
pub const zig_source = @embedFile("zilu_api_types.zig");
