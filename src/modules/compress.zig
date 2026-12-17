//! zilu.compress —— 压缩与解压。
//!
//! gzip / zlib（Zlib 格式）走 std.compress.flate。
//! zstd 只解不压 —— std 那边只有 Decompress。

const std = @import("std");
const lua = @import("lua_api");

const Io = std.Io;

/// 压缩：gzip 或 zlib。
fn compressWith(
    text: []const u8,
    container: std.compress.flate.Container,
) ![]const u8 {
    const allocator = std.heap.c_allocator;

    // flate 要求输出缓冲至少 8 字节 —— 给个初始容量
    var out: std.Io.Writer.Allocating = try .initCapacity(allocator, 4096);
    defer out.deinit();

    // flate 的窗口缓冲至少要 max_window_len
    var buffer: [std.compress.flate.max_window_len]u8 = undefined;
    var compressor = try std.compress.flate.Compress.init(&out.writer, &buffer, container, .level_6);
    try compressor.writer.writeAll(text);
    try compressor.finish();

    return out.toOwnedSlice();
}

/// 解压：gzip 或 zlib。
fn decompressWith(
    bytes: []const u8,
    container: std.compress.flate.Container,
) ![]const u8 {
    const allocator = std.heap.c_allocator;

    var input: std.Io.Reader = .fixed(bytes);
    var buffer: [64 * 1024]u8 = undefined;
    var decompressor = std.compress.flate.Decompress.init(&input, container, &buffer);

    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();

    _ = decompressor.reader.streamRemaining(&out.writer) catch |err| switch (err) {
        error.WriteFailed => return error.WriteFailed,
        else => return error.ReadFailed,
    };

    return out.toOwnedSlice();
}

/// `compress.gzip(text)` → 压缩后的字节
fn gzipCompress(state: *lua.lua_State) callconv(.c) c_int {
    const text = lua.checkString(state, 1);
    const bytes = compressWith(text, .gzip) catch |err| {
        lua.raise(state, "zilu.compress.gzip: {t}", .{err});
    };
    defer std.heap.c_allocator.free(bytes);

    lua.zilu_lua_pushlstring(state, bytes.ptr, bytes.len);
    return 1;
}

/// `compress.gunzip(bytes)` → 原文
fn gzipDecompress(state: *lua.lua_State) callconv(.c) c_int {
    const bytes = lua.checkString(state, 1);
    const text = decompressWith(bytes, .gzip) catch |err| {
        lua.raise(state, "zilu.compress.gunzip: {t}", .{err});
    };
    defer std.heap.c_allocator.free(text);

    lua.zilu_lua_pushlstring(state, text.ptr, text.len);
    return 1;
}

/// `compress.zlib(text)` → 压缩后的字节
fn zlibCompress(state: *lua.lua_State) callconv(.c) c_int {
    const text = lua.checkString(state, 1);
    const bytes = compressWith(text, .zlib) catch |err| {
        lua.raise(state, "zilu.compress.zlib: {t}", .{err});
    };
    defer std.heap.c_allocator.free(bytes);

    lua.zilu_lua_pushlstring(state, bytes.ptr, bytes.len);
    return 1;
}

/// `compress.unzlib(bytes)` → 原文
fn zlibDecompress(state: *lua.lua_State) callconv(.c) c_int {
    const bytes = lua.checkString(state, 1);
    const text = decompressWith(bytes, .zlib) catch |err| {
        lua.raise(state, "zilu.compress.unzlib: {t}", .{err});
    };
    defer std.heap.c_allocator.free(text);

    lua.zilu_lua_pushlstring(state, text.ptr, text.len);
    return 1;
}

/// `require("zilu.compress")`
pub export fn luaopen_zilu_compress(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.newTable(state);
    lua.setFunction(state, "gzip", gzipCompress);
    lua.setFunction(state, "gunzip", gzipDecompress);
    lua.setFunction(state, "zlib", zlibCompress);
    lua.setFunction(state, "unzlib", zlibDecompress);

    return 1;
}
