//! zilu.crypto —— 哈希、HMAC、签名、随机数。
//!
//! 全部来自 Zig 标准库（std.crypto），不拖 OpenSSL 之类的东西。

const std = @import("std");
const builtin = @import("builtin");
const lua = @import("lua_api");

const sha2 = std.crypto.hash.sha2;
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const Ed25519 = std.crypto.sign.Ed25519;

/// 把字节变成小写十六进制字符串，压到 Lua 栈上。
fn pushHex(state: *lua.lua_State, bytes: []const u8) void {
    const out = std.heap.c_allocator.alloc(u8, bytes.len * 2) catch {
        lua.zilu_lua_pushnil(state);
        return;
    };
    defer std.heap.c_allocator.free(out);

    _ = std.fmt.bufPrint(out, "{x}", .{bytes}) catch {
        lua.zilu_lua_pushnil(state);
        return;
    };
    lua.zilu_lua_pushlstring(state, out.ptr, out.len);
}

/// `crypto.sha256(data)` → 十六进制
fn sha256(state: *lua.lua_State) callconv(.c) c_int {
    const data = lua.checkString(state, 1);
    var digest: [sha2.Sha256.digest_length]u8 = undefined;
    sha2.Sha256.hash(data, &digest, .{});

    pushHex(state, &digest);
    return 1;
}

/// `crypto.sha512(data)` → 十六进制
fn sha512(state: *lua.lua_State) callconv(.c) c_int {
    const data = lua.checkString(state, 1);
    var digest: [sha2.Sha512.digest_length]u8 = undefined;
    sha2.Sha512.hash(data, &digest, .{});

    pushHex(state, &digest);
    return 1;
}

/// `crypto.md5(data)` → 十六进制
fn md5(state: *lua.lua_State) callconv(.c) c_int {
    const data = lua.checkString(state, 1);
    var digest: [std.crypto.hash.Md5.digest_length]u8 = undefined;
    std.crypto.hash.Md5.hash(data, &digest, .{});

    pushHex(state, &digest);
    return 1;
}

/// `crypto.blake3(data)` → 十六进制
fn blake3(state: *lua.lua_State) callconv(.c) c_int {
    const data = lua.checkString(state, 1);
    var digest: [std.crypto.hash.Blake3.digest_length]u8 = undefined;
    std.crypto.hash.Blake3.hash(data, &digest, .{});

    pushHex(state, &digest);
    return 1;
}

/// `crypto.hmac_sha256(key, data)` → 十六进制
fn hmacSha256(state: *lua.lua_State) callconv(.c) c_int {
    const key = lua.checkString(state, 1);
    const data = lua.checkString(state, 2);

    var out: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&out, data, key);

    pushHex(state, &out);
    return 1;
}

/// 从系统取随机字节。
fn systemRandom(out: []u8) !void {
    if (builtin.os.tag == .windows) return error.Unsupported;

    // POSIX：从 /dev/urandom 取。Zig 的 std.c.getrandom 只有 Linux/FreeBSD 有。
    var file = try std.Io.Dir.cwd().openFile(std.Io.Threaded.global_single_threaded.io(), "/dev/urandom", .{});
    defer file.close(std.Io.Threaded.global_single_threaded.io());

    var buffer: [4096]u8 = undefined;
    var reader = file.reader(std.Io.Threaded.global_single_threaded.io(), &buffer);

    var done: usize = 0;
    while (done < out.len) {
        const chunk = try reader.interface.readSliceShort(out[done..]);
        if (chunk == 0) return error.NoEntropy;
        done += chunk;
    }
}

/// `crypto.random_bytes(n)` → 随机字节
fn randomBytes(state: *lua.lua_State) callconv(.c) c_int {
    const count: usize = @intFromFloat(lua.zilu_lua_tonumber(state, 1));
    if (count == 0 or count > 1024 * 1024) {
        lua.raise(state, "zilu.crypto.random_bytes: 长度要在 1..1048576 之间", .{});
    }

    const out = std.heap.c_allocator.alloc(u8, count) catch {
        lua.raise(state, "zilu.crypto.random_bytes: out of memory", .{});
    };
    defer std.heap.c_allocator.free(out);

    systemRandom(out) catch {
        lua.raise(state, "zilu.crypto.random_bytes: 取不到系统随机数", .{});
    };

    lua.zilu_lua_pushlstring(state, out.ptr, out.len);
    return 1;
}

/// 十六进制 → 字节。
fn hexToBytes(state: *lua.lua_State, idx: c_int, out: []u8) bool {
    const text = lua.checkString(state, idx);
    if (text.len != out.len) return false;
    _ = std.fmt.hexToBytes(out, text) catch return false;
    return true;
}

/// `crypto.ed25519_sign(seed_hex, message)` → 签名十六进制
fn ed25519Sign(state: *lua.lua_State) callconv(.c) c_int {
    var seed: [Ed25519.KeyPair.seed_length]u8 = undefined;
    if (!hexToBytes(state, 1, &seed)) {
        lua.raise(state, "zilu.crypto.ed25519_sign: 私钥要是 32 字节的十六进制", .{});
    }
    const message = lua.checkString(state, 2);

    const pair = Ed25519.KeyPair.generateDeterministic(seed) catch {
        lua.raise(state, "zilu.crypto.ed25519_sign: 私钥不合法", .{});
    };
    const signature = pair.sign(message, null) catch {
        lua.raise(state, "zilu.crypto.ed25519_sign: 签名失败", .{});
    };

    pushHex(state, &signature.toBytes());
    return 1;
}

/// `crypto.ed25519_verify(public_hex, message, signature_hex)` → 布尔
fn ed25519Verify(state: *lua.lua_State) callconv(.c) c_int {
    var public: [Ed25519.PublicKey.encoded_length]u8 = undefined;
    if (!hexToBytes(state, 1, &public)) {
        lua.raise(state, "zilu.crypto.ed25519_verify: 公钥要是 32 字节的十六进制", .{});
    }
    const message = lua.checkString(state, 2);

    var raw_signature: [Ed25519.Signature.encoded_length]u8 = undefined;
    if (!hexToBytes(state, 3, &raw_signature)) {
        lua.raise(state, "zilu.crypto.ed25519_verify: 签名长度不对", .{});
    }

    const key = Ed25519.PublicKey.fromBytes(public) catch {
        lua.raise(state, "zilu.crypto.ed25519_verify: 公钥不合法", .{});
    };
    const signature = Ed25519.Signature.fromBytes(raw_signature);

    var ok = true;
    signature.verify(message, key) catch {
        ok = false;
    };
    lua.zilu_lua_pushboolean(state, if (ok) 1 else 0);
    return 1;
}

/// `require("zilu.crypto")`
pub export fn luaopen_zilu_crypto(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.newTable(state);
    lua.setFunction(state, "sha256", sha256);
    lua.setFunction(state, "sha512", sha512);
    lua.setFunction(state, "md5", md5);
    lua.setFunction(state, "blake3", blake3);
    lua.setFunction(state, "hmac_sha256", hmacSha256);
    lua.setFunction(state, "random_bytes", randomBytes);
    lua.setFunction(state, "ed25519_sign", ed25519Sign);
    lua.setFunction(state, "ed25519_verify", ed25519Verify);

    return 1;
}
