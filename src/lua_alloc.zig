//! 把 Lua 的分配器包成 std.mem.Allocator。
//!
//! Lua 模块应该用**宿主给的**分配器，不要自己 malloc ——
//! 否则宿主无法限制内存用量，模块的内存也不受 Lua 的 GC 统计。
//!
//! `lua_getallocf` 在 5.1 / 5.4 / Luau 里都有。

const std = @import("std");
const lua = @import("lua_api.zig");

pub const Context = struct {
    alloc_fn: lua.lua_Alloc,
    ud: ?*anyopaque,
};

fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
    _ = alignment;
    _ = ret_addr;
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    const f = ctx.alloc_fn orelse return null;
    const p = f(ctx.ud, null, 0, len) orelse return null;
    return @ptrCast(p);
}

fn resize(
    ptr: *anyopaque,
    memory: []u8,
    alignment: std.mem.Alignment,
    new_len: usize,
    ret_addr: usize,
) bool {
    // 永远不"原地扩容成功"。
    //
    // Lua 的分配器只有 realloc 语义：它可能把内存搬到别处去 —— 一旦搬了，
    // 调用方手里那个旧指针就失效了，而我们没法告诉它新地址在哪。
    // 所以这里一律返回 false：调用方会自己去 alloc + copy + free，
    // 旧内存原封不动地留给它拷贝。
    _ = ptr;
    _ = memory;
    _ = alignment;
    _ = new_len;
    _ = ret_addr;
    return false;
}

fn remap(
    ptr: *anyopaque,
    memory: []u8,
    alignment: std.mem.Alignment,
    new_len: usize,
    ret_addr: usize,
) ?[*]u8 {
    _ = alignment;
    _ = ret_addr;
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    const f = ctx.alloc_fn orelse return null;
    const p = f(ctx.ud, @ptrCast(memory.ptr), memory.len, new_len) orelse return null;
    return @ptrCast(p);
}

fn free(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
    _ = alignment;
    _ = ret_addr;
    const ctx: *Context = @ptrCast(@alignCast(ptr));
    const f = ctx.alloc_fn orelse return;
    _ = f(ctx.ud, @ptrCast(memory.ptr), memory.len, 0);
}

/// 从 Lua 状态里取它的分配器。
pub fn of(L: *lua.lua_State) ?std.mem.Allocator {
    var ud: ?*anyopaque = null;
    const f = lua.zilu_lua_getallocf(L, &ud) orelse return null;
    const ctx = std.heap.c_allocator.create(Context) catch return null;
    ctx.* = .{ .alloc_fn = f, .ud = ud };
    return .{
        .ptr = ctx,
        .vtable = &.{
            .alloc = alloc,
            .resize = resize,
            .remap = remap,
            .free = free,
        },
    };
}
