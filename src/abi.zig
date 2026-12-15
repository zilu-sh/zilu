const std = @import("std");

/// 宿主与插件共享的 ABI 定义（include/zilu_api_v1.zig，作为 zilu_api 模块引入）。
pub const abi = @import("zilu_api");

/// 宿主侧调 C++ 实现（src/luau_shim.cpp）的入口。
/// 声明与 include/zilu_api_v1.h 里的声明一一对应。
pub extern fn zilu_state_open(sandboxed: c_int) ?*abi.State;
pub extern fn zilu_state_close(state: *abi.State) void;
pub extern fn zilu_state_run(
    state: *abi.State,
    source: [*c]const u8,
    len: usize,
    chunkname: [*c]const u8,
    err: [*c]u8,
    errcap: usize,
) c_int;
pub extern fn zilu_plugin_register(
    state: *abi.State,
    init_fn: ?abi.PluginInitFn,
    err: [*c]u8,
    errcap: usize,
) c_int;
