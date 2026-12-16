//! zilu.encoding —— base64 / hex / URL 编码。
//!
//! 全部是 Zig 标准库自带的实现，不拖任何外部 C 库。

const std = @import("std");
const lua = @import("lua_api");

const Encoder = std.base64.standard.Encoder;
const Decoder = std.base64.standard.Decoder;

/// `encoding.base64_encode(text)`
fn base64Encode(state: *lua.lua_State) callconv(.c) c_int {
    const text = lua.checkString(state, 1);

    const out = std.heap.c_allocator.alloc(u8, ((text.len + 2) / 3) * 4) catch {
        lua.raise(state, "zilu.encoding.base64_encode: out of memory", .{});
    };
    defer std.heap.c_allocator.free(out);

    const encoded = Encoder.encode(out, text);

    lua.zilu_lua_pushlstring(state, encoded.ptr, encoded.len);
    return 1;
}

/// `encoding.base64_decode(text)` → 原始字节
fn base64Decode(state: *lua.lua_State) callconv(.c) c_int {
    const text = lua.checkString(state, 1);

    const size = Decoder.calcSizeForSlice(text) catch {
        lua.raise(state, "zilu.encoding.base64_decode: 长度不对", .{});
    };
    const out = std.heap.c_allocator.alloc(u8, size) catch {
        lua.raise(state, "zilu.encoding.base64_decode: out of memory", .{});
    };
    defer std.heap.c_allocator.free(out);

    Decoder.decode(out, text) catch {
        lua.raise(state, "zilu.encoding.base64_decode: 不是合法的 base64", .{});
    };

    lua.zilu_lua_pushlstring(state, out.ptr, out.len);
    return 1;
}

/// `encoding.hex_encode(bytes)` → 小写十六进制
fn hexEncode(state: *lua.lua_State) callconv(.c) c_int {
    const bytes = lua.checkString(state, 1);

    const out = std.heap.c_allocator.alloc(u8, bytes.len * 2) catch {
        lua.raise(state, "zilu.encoding.hex_encode: out of memory", .{});
    };
    defer std.heap.c_allocator.free(out);

    _ = std.fmt.bufPrint(out, "{x}", .{bytes}) catch {
        lua.raise(state, "zilu.encoding.hex_encode: out of memory", .{});
    };

    lua.zilu_lua_pushlstring(state, out.ptr, out.len);
    return 1;
}

/// `encoding.hex_decode(text)` → 原始字节
fn hexDecode(state: *lua.lua_State) callconv(.c) c_int {
    const text = lua.checkString(state, 1);
    if (text.len % 2 != 0) {
        lua.raise(state, "zilu.encoding.hex_decode: 长度必须是偶数", .{});
    }

    const out = std.heap.c_allocator.alloc(u8, text.len / 2) catch {
        lua.raise(state, "zilu.encoding.hex_decode: out of memory", .{});
    };
    defer std.heap.c_allocator.free(out);

    _ = std.fmt.hexToBytes(out, text) catch {
        lua.raise(state, "zilu.encoding.hex_decode: 不是合法的十六进制", .{});
    };

    lua.zilu_lua_pushlstring(state, out.ptr, out.len);
    return 1;
}

/// URL 里不该出现的字符。
fn isUnreserved(c: u8) bool {
    return (c >= 'A' and c <= 'Z') or
        (c >= 'a' and c <= 'z') or
        (c >= '0' and c <= '9') or
        c == '-' or c == '_' or c == '.' or c == '~';
}

/// `encoding.url_encode(text)`
fn urlEncode(state: *lua.lua_State) callconv(.c) c_int {
    const text = lua.checkString(state, 1);

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.heap.c_allocator);

    for (text) |c| {
        if (isUnreserved(c)) {
            out.append(std.heap.c_allocator, c) catch {};
        } else {
            out.print(std.heap.c_allocator, "%{X:0>2}", .{c}) catch {};
        }
    }

    lua.zilu_lua_pushlstring(state, out.items.ptr, out.items.len);
    return 1;
}

/// `encoding.url_decode(text)`
fn urlDecode(state: *lua.lua_State) callconv(.c) c_int {
    const text = lua.checkString(state, 1);

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.heap.c_allocator);

    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '%' and i + 2 < text.len) {
            const value = std.fmt.charToDigit(text[i + 1], 16) catch {
                out.append(std.heap.c_allocator, text[i]) catch {};
                i += 1;
                continue;
            };
            const low = std.fmt.charToDigit(text[i + 2], 16) catch {
                out.append(std.heap.c_allocator, text[i]) catch {};
                i += 1;
                continue;
            };
            out.append(std.heap.c_allocator, value * 16 + low) catch {};
            i += 3;
        } else if (text[i] == '+') {
            out.append(std.heap.c_allocator, ' ') catch {};
            i += 1;
        } else {
            out.append(std.heap.c_allocator, text[i]) catch {};
            i += 1;
        }
    }

    lua.zilu_lua_pushlstring(state, out.items.ptr, out.items.len);
    return 1;
}

/// `require("zilu.encoding")`
pub export fn luaopen_zilu_encoding(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.newTable(state);
    lua.setFunction(state, "base64_encode", base64Encode);
    lua.setFunction(state, "base64_decode", base64Decode);
    lua.setFunction(state, "hex_encode", hexEncode);
    lua.setFunction(state, "hex_decode", hexDecode);
    lua.setFunction(state, "url_encode", urlEncode);
    lua.setFunction(state, "url_decode", urlDecode);

    return 1;
}
