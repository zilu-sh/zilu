//! zilu.io —— 文件。
//!
//! 口径对着 parquet-cli 的 `stdlib.rs` 里的 io 模块：
//! `open` 返回一个句柄（read / write / close），另有 read / write / exists。
//!
//! 句柄的实现：模块里有一张打开文件的表，句柄的三个方法各自把**表里的下标**
//! 作为上值捕获住（闭包）。这样 `f.read("l")` 这种点调用也能找到自己的文件。

const std = @import("std");
const lua = @import("lua_api");

const Io = std.Io;

const Slot = struct {
    file: Io.File,
    closed: bool = false,
};

/// 打开的文件。句柄的闭包把 Slot 的**地址**作为上值捕获住，
/// 所以 Slot 必须单独分配 —— 放进会扩容的数组里，地址会变。
var g_slots: std.ArrayList(*Slot) = .empty;

fn io() Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// 取当前闭包捕获的那个 Slot。
/// 上值是 light userdata —— `lua_getupvalue` 要的是函数下标，
/// 而 `lua_upvalueindex` 直接指向上值槽，三种 Lua 都认这个写法。
fn ownSlot(state: *lua.lua_State) *Slot {
    const ptr = lua.zilu_lua_touserdata(state, lua.zilu_lua_upvalueindex(1)) orelse {
        lua.raise(state, "zilu.io: 句柄坏了", .{});
    };
    return @ptrCast(@alignCast(ptr));
}

/// 按模式打开文件。模式跟 C 的 fopen 差不多：r / w / a，可以组合。
fn openFor(path: []const u8, mode: []const u8) !Io.File {
    const read = std.mem.indexOf(u8, mode, "r") != null;
    const write = std.mem.indexOf(u8, mode, "w") != null;
    const append = std.mem.indexOf(u8, mode, "a") != null;

    var flags: Io.Dir.OpenFileOptions = .{};
    if (read) flags.mode = .read_only;
    if (write) flags.mode = .write_only;
    if (append) flags.mode = .write_only;

    return Io.Dir.cwd().openFile(io(), path, flags);
}

/// `io.open(path, mode)` → 句柄 { read, write, close }
fn openHandle(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    const mode = lua.optString(state, 2, "r") orelse "r";

    const file = openFor(path, mode) catch |err| {
        lua.raise(state, "zilu.io.open: {s}: {t}", .{ path, err });
    };

    const slot = std.heap.c_allocator.create(Slot) catch {
        file.close(io());
        lua.raise(state, "zilu.io.open: out of memory", .{});
    };
    slot.* = .{ .file = file };
    g_slots.append(std.heap.c_allocator, slot) catch {
        file.close(io());
        lua.raise(state, "zilu.io.open: out of memory", .{});
    };

    lua.newTable(state);

    lua.zilu_lua_pushlightuserdata(state, slot);
    lua.zilu_lua_pushcclosure(state, handleRead, 1);
    lua.setField(state, "read");

    lua.zilu_lua_pushlightuserdata(state, slot);
    lua.zilu_lua_pushcclosure(state, handleWrite, 1);
    lua.setField(state, "write");

    lua.zilu_lua_pushlightuserdata(state, slot);
    lua.zilu_lua_pushcclosure(state, handleClose, 1);
    lua.setField(state, "close");

    return 1;
}

/// `handle.read(what)` —— what 是 "a"（全部）、"l"（一行）、"n"（n 个字节）
fn handleRead(state: *lua.lua_State) callconv(.c) c_int {
    const slot = ownSlot(state);
    if (slot.closed) {
        lua.raise(state, "zilu.io: 文件已经关闭", .{});
    }

    // f.read("l") 与 f:read("l") 都认：带冒号时第一个参数是句柄自己
    var what_index: c_int = 1;
    if (lua.zilu_lua_type(state, 1) == lua.zilu_lua_type_table()) what_index = 2;
    const what = lua.optString(state, what_index, "a") orelse "a";

    var buffer: [64 * 1024]u8 = undefined;
    var reader = slot.file.reader(io(), &buffer);

    if (std.mem.eql(u8, what, "l")) {
        const line = reader.interface.takeDelimiterExclusive('\n') catch |err| {
            lua.raise(state, "zilu.io.read: {t}", .{err});
        };
        lua.zilu_lua_pushlstring(state, line.ptr, line.len);
        return 1;
    }

    if (std.mem.eql(u8, what, "n")) {
        const count: usize = if (lua.zilu_lua_type(state, what_index + 1) == lua.zilu_lua_type_number())
            @intFromFloat(lua.zilu_lua_tonumber(state, what_index + 1))
        else
            1;
        const bytes = reader.interface.take(count) catch |err| {
            lua.raise(state, "zilu.io.read: {t}", .{err});
        };
        lua.zilu_lua_pushlstring(state, bytes.ptr, bytes.len);
        return 1;
    }

    if (!std.mem.eql(u8, what, "a")) {
        lua.raise(state, "zilu.io.read 只认 a、l、n，不认 {s}", .{what});
    }

    const text = reader.interface.allocRemaining(std.heap.c_allocator, .limited(256 * 1024 * 1024)) catch |err| {
        lua.raise(state, "zilu.io.read: {t}", .{err});
    };
    defer std.heap.c_allocator.free(text);

    lua.zilu_lua_pushlstring(state, text.ptr, text.len);
    return 1;
}

/// `handle.write(text)`
fn handleWrite(state: *lua.lua_State) callconv(.c) c_int {
    const slot = ownSlot(state);
    if (slot.closed) {
        lua.raise(state, "zilu.io: 文件已经关闭", .{});
    }

    const text = lua.checkString(state, if (lua.zilu_lua_type(state, 1) == lua.zilu_lua_type_table()) 2 else 1);
    slot.file.writeStreamingAll(io(), text) catch |err| {
        lua.raise(state, "zilu.io.write: {t}", .{err});
    };

    lua.zilu_lua_pushnil(state);
    return 1;
}

/// `handle.close()`
fn handleClose(state: *lua.lua_State) callconv(.c) c_int {
    const slot = ownSlot(state);
    if (!slot.closed) {
        slot.file.close(io());
        slot.closed = true;
    }

    lua.zilu_lua_pushnil(state);
    return 1;
}

/// `io.read(path)` → 整个文件
fn readFile(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    const text = Io.Dir.cwd().readFileAlloc(io(), path, std.heap.c_allocator, .limited(256 * 1024 * 1024)) catch |err| {
        lua.raise(state, "zilu.io.read: {s}: {t}", .{ path, err });
    };
    defer std.heap.c_allocator.free(text);

    lua.zilu_lua_pushlstring(state, text.ptr, text.len);
    return 1;
}

/// `io.write(path, text)`
fn writeFile(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    const text = lua.checkString(state, 2);

    Io.Dir.cwd().writeFile(io(), .{ .sub_path = path, .data = text }) catch |err| {
        lua.raise(state, "zilu.io.write: {s}: {t}", .{ path, err });
    };

    lua.zilu_lua_pushnil(state);
    return 1;
}

/// `io.exists(path)` → 布尔
fn exists(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    const found = blk: {
        _ = Io.Dir.cwd().statFile(io(), path, .{}) catch break :blk false;
        break :blk true;
    };

    lua.zilu_lua_pushboolean(state, if (found) 1 else 0);
    return 1;
}

/// `require("zilu.io")`
pub export fn luaopen_zilu_io(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.newTable(state);
    lua.setFunction(state, "open", openHandle);
    lua.setFunction(state, "read", readFile);
    lua.setFunction(state, "write", writeFile);
    lua.setFunction(state, "exists", exists);

    return 1;
}
