//! zilu.fs —— 把 Zig 的 std.fs 暴露给 Luau。
//!
//! 插件自己带一份 Io 与分配器：宿主不把自己的运行时状态漏给插件，
//! 插件也不需要理解宿主是怎么组织的。

const std = @import("std");

const api = @import("zilu_api");

const max_file_size = 64 * 1024 * 1024;

var g_api: ?*const api.Api = null;
var g_threaded: ?std.Io.Threaded = null;
var g_arena: ?std.heap.ArenaAllocator = null;

fn io() std.Io {
    return g_threaded.?.io();
}

fn arena() std.mem.Allocator {
    return g_arena.?.allocator();
}

/// 取字符串参数。内容可能有 NUL，所以按长度切，不能用 span。
fn argBytes(a: *const api.Api, state: *api.State, idx: c_int) ?[]const u8 {
    var len: usize = 0;
    const p = a.arg_string(state, idx, &len) orelse return null;
    return @as([*]const u8, @ptrCast(p))[0..len];
}

fn readFile(state: *api.State, ud: ?*anyopaque) callconv(.c) c_int {
    _ = ud;
    const a = g_api.?;

    if (a.arg_count(state) < 1) {
        a.ret_error(state, "zilu.fs.read_file(path): missing path");
        return 0;
    }

    const path = argBytes(a, state, 1) orelse {
        a.ret_error(state, "zilu.fs.read_file(path): path must be a string");
        return 0;
    };

    const data = std.Io.Dir.cwd().readFileAlloc(io(), path, arena(), .limited(max_file_size)) catch |err| {
        a.ret_error(state, @errorName(err));
        return 0;
    };

    a.ret_string(state, data.ptr, data.len);
    return 0;
}

fn writeFile(state: *api.State, ud: ?*anyopaque) callconv(.c) c_int {
    _ = ud;
    const a = g_api.?;

    if (a.arg_count(state) < 2) {
        a.ret_error(state, "zilu.fs.write_file(path, contents): missing arguments");
        return 0;
    }

    const path = argBytes(a, state, 1) orelse {
        a.ret_error(state, "zilu.fs.write_file(path, contents): path must be a string");
        return 0;
    };

    const data = argBytes(a, state, 2) orelse {
        a.ret_error(state, "zilu.fs.write_file(path, contents): contents must be a string");
        return 0;
    };

    std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = path, .data = data }) catch |err| {
        a.ret_error(state, @errorName(err));
        return 0;
    };

    a.ret_nil(state);
    return 0;
}

fn exists(state: *api.State, ud: ?*anyopaque) callconv(.c) c_int {
    _ = ud;
    const a = g_api.?;

    if (a.arg_count(state) < 1) {
        a.ret_error(state, "zilu.fs.exists(path): missing path");
        return 0;
    }

    const path = argBytes(a, state, 1) orelse {
        a.ret_error(state, "zilu.fs.exists(path): path must be a string");
        return 0;
    };

    _ = std.Io.Dir.cwd().statFile(io(), path, .{}) catch {
        a.ret_bool(state, 0);
        return 0;
    };

    a.ret_bool(state, 1);
    return 0;
}

const g_funcs = [_]api.Func{
    .{ .name = "read_file", .func = readFile },
    .{ .name = "write_file", .func = writeFile },
    .{ .name = "exists", .func = exists },
};

const g_module = api.Module{
    .name = "zilu.fs",
    .funcs = &g_funcs,
};

export fn zilu_plugin_init(a: *const api.Api, out: *?*const api.Module) callconv(.c) c_int {
    g_api = a;
    g_threaded = std.Io.Threaded.init(std.heap.c_allocator, .{});
    g_arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);

    out.* = &g_module;
    return 0;
}
