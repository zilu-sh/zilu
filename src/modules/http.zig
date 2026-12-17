//! zilu.http —— HTTP 客户端。
//!
//! 底下是 Zig 的 std.http + std.crypto.tls：**零 OpenSSL**，
//! CA 证书从系统信任库读（macOS Keychain / Linux /etc/ssl/certs）。

const std = @import("std");
const lua = @import("lua_api");

const Io = std.Io;

fn io() Io {
    return std.Io.Threaded.global_single_threaded.io();
}

fn gpa() std.mem.Allocator {
    return std.heap.c_allocator;
}

/// 发一个请求，返回 { status = 200, body = "..." }。
fn request(
    state: *lua.lua_State,
    method: std.http.Method,
    url: []const u8,
    body: ?[]const u8,
    content_type: ?[]const u8,
) !void {
    const allocator = gpa();

    var client: std.http.Client = .{ .allocator = allocator, .io = io() };
    defer client.deinit();

    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();

    // payload 就是一段字节
    const payload: ?[]const u8 = body;

    var headers: std.http.Client.Request.Headers = .{};
    if (content_type) |value| {
        headers.content_type = .{ .override = value };
    }

    const res = try client.fetch(.{
        .location = .{ .url = url },
        .method = method,
        .payload = payload,
        .response_writer = &out.writer,
        .headers = headers,
    });

    const text = try out.toOwnedSlice();
    defer allocator.free(text);

    lua.newTable(state);
    lua.zilu_lua_pushnumber(state, @floatFromInt(@intFromEnum(res.status)));
    lua.zilu_lua_setfield(state, -2, "status");
    lua.zilu_lua_pushlstring(state, text.ptr, text.len);
    lua.zilu_lua_setfield(state, -2, "body");
}

/// `http.get(url)` → { status, body }
fn get(state: *lua.lua_State) callconv(.c) c_int {
    const url = lua.checkString(state, 1);
    request(state, .GET, url, null, null) catch |err| {
        lua.raise(state, "zilu.http.get: {s}: {t}", .{ url, err });
    };
    return 1;
}

/// `http.post(url, body, content_type)` → { status, body }
fn post(state: *lua.lua_State) callconv(.c) c_int {
    const url = lua.checkString(state, 1);
    const body = lua.checkString(state, 2);
    const content_type = lua.optString(state, 3, "application/octet-stream");

    request(state, .POST, url, body, content_type) catch |err| {
        lua.raise(state, "zilu.http.post: {s}: {t}", .{ url, err });
    };
    return 1;
}

/// `require("zilu.http")`
pub export fn luaopen_zilu_http(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.newTable(state);
    lua.setFunction(state, "get", get);
    lua.setFunction(state, "post", post);

    return 1;
}
