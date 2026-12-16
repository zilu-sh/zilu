//! zilu.json —— JSON 编码与解码。
//!
//! 底下是 Zig 的 std.json。Lua 这边只认三种形态：
//! nil / 布尔 / 数字 / 字符串 / 表。
//!
//! 表有两种解释：**连续的整数键**当数组，**其它**当对象 ——
//! 这是 Lua 生态里最常见的约定（cjson 等库都这么做）。

const std = @import("std");
const lua = @import("lua_api");
const lua_alloc = @import("lua_alloc");

const Json = std.json;
const Allocator = std.mem.Allocator;

fn gpa(L: *lua.lua_State) Allocator {
    return lua_alloc.of(L) orelse std.heap.c_allocator;
}

/// Lua 值 → std.json.Value。
fn toJson(L: *lua.lua_State, idx: c_int, arena: Allocator, depth: u32) Json.Value {
    if (depth > 64) {
        lua.raise(L, "zilu.json.encode: table nests too deep", .{});
    }

    // 类型常量是运行时的（每个 flavor 的枚举顺序不同），所以不能用 switch
    const t = lua.zilu_lua_type(L, idx);

    if (t == lua.zilu_lua_type_nil())
        return .null;

    if (t == lua.zilu_lua_type_boolean())
        return .{ .bool = lua.zilu_lua_toboolean(L, idx) != 0 };

    if (t == lua.zilu_lua_type_number())
    {
        const n = lua.zilu_lua_tonumber(L, idx);
        if (n == @trunc(n) and n >= -9007199254740992 and n <= 9007199254740992) {
            return .{ .integer = @intFromFloat(n) };
        }
        return .{ .float = n };
    }

    if (t == lua.zilu_lua_type_string())
    {
        var len: usize = 0;
        const p = lua.zilu_lua_tolstring(L, idx, &len);
        const slice = @as([*]const u8, @ptrCast(p))[0..len];
        return .{ .string = arena.dupe(u8, slice) catch "out of memory" };
    }

    if (t == lua.zilu_lua_type_table())
        return tableToJson(L, idx, arena, depth);

    return .null;
}

/// 表 → 数组或对象。
fn tableToJson(L: *lua.lua_State, idx: c_int, arena: Allocator, depth: u32) Json.Value {
    const Entry = struct { key: Json.Value, value: Json.Value };

    var entries: std.ArrayList(Entry) = .empty;
    var array_like = true;
    var max_int_key: i64 = 0;

    lua.zilu_lua_pushnil(L);
    while (lua.zilu_lua_next(L, idx) != 0) {
        // 栈顶是值，下面是键
        const key_idx = lua.zilu_lua_gettop(L) - 1;
        const value_idx = lua.zilu_lua_gettop(L);

        const key_type = lua.zilu_lua_type(L, key_idx);
        var key_value: Json.Value = undefined;
        var int_key: i64 = 0;

        if (key_type == lua.zilu_lua_type_number()) {
            int_key = @intFromFloat(lua.zilu_lua_tonumber(L, key_idx));
            key_value = .{ .integer = int_key };
            if (int_key < 1 or int_key > max_int_key) max_int_key = if (int_key > max_int_key) int_key else max_int_key;
        } else if (key_type == lua.zilu_lua_type_string()) {
            array_like = false;
            var len: usize = 0;
            const p = lua.zilu_lua_tolstring(L, key_idx, &len);
            key_value = .{ .string = arena.dupe(u8, @as([*]const u8, @ptrCast(p))[0..len]) catch "out of memory" };
        } else {
            array_like = false;
            key_value = .null;
        }

        const value = toJson(L, value_idx, arena, depth + 1);
        entries.append(arena, .{ .key = key_value, .value = value }) catch lua.raise(L, "zilu.json.encode: out of memory", .{});

        lua.zilu_lua_settop(L, key_idx); // 弹掉值，保留键给下一轮 lua_next
    }

    if (array_like and entries.items.len == @as(usize, @intCast(max_int_key))) {
        var array = Json.Array.init(arena);
        for (entries.items) |entry| {
            array.append(entry.value) catch lua.raise(L, "zilu.json.encode: out of memory", .{});
        }
        return .{ .array = array };
    }

    var object: Json.ObjectMap = .empty;
    for (entries.items) |entry| {
        const key = switch (entry.key) {
            .string => |s| s,
            .integer => |i| fmt.allocPrint(arena, "{d}", .{i}) catch lua.raise(L, "zilu.json.encode: out of memory", .{}),
            else => continue,
        };
        object.put(arena, key, entry.value) catch lua.raise(L, "zilu.json.encode: out of memory", .{});
    }
    return .{ .object = object };
}

/// std.json.Value → Lua 值。
fn pushJson(L: *lua.lua_State, value: Json.Value, depth: u32) void {
    if (depth > 64) {
        lua.raise(L, "zilu.json.decode: table nests too deep", .{});
    }

    switch (value) {
        .null => lua.zilu_lua_pushnil(L),
        .bool => |b| lua.zilu_lua_pushboolean(L, if (b) 1 else 0),
        .integer => |i| lua.zilu_lua_pushnumber(L, @floatFromInt(i)),
        .float => |f| lua.zilu_lua_pushnumber(L, f),
        .number_string => |s| lua.zilu_lua_pushlstring(L, s.ptr, s.len),
        .string => |s| lua.zilu_lua_pushlstring(L, s.ptr, s.len),
        .array => |array| {
            lua.zilu_lua_createtable(L, @intCast(array.items.len), 0);
            for (array.items, 0..) |item, i| {
                pushJson(L, item, depth + 1);
                lua.zilu_lua_rawseti(L, -2, @intCast(i + 1));
            }
        },
        .object => |object| {
            lua.zilu_lua_createtable(L, 0, @intCast(object.count()));
            var it = object.iterator();
            while (it.next()) |entry| {
                const key = entry.key_ptr.*;
                // lua_settable 要的顺序是"键在次顶、值在栈顶"（三个 Lua 版本一致）；
                // 键不是 NUL 结尾的，所以只能走 settable（setfield 要 C 字符串）
                lua.zilu_lua_pushlstring(L, key.ptr, key.len);
                pushJson(L, entry.value_ptr.*, depth + 1);
                lua.zilu_lua_settable(L, -3);
            }
        },
    }
}

/// `zilu.json.encode(value) -> string`
fn encode(L: *lua.lua_State) callconv(.c) c_int {
    const allocator = gpa(L);
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const value = toJson(L, 1, arena, 0);

    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    Json.Stringify.value(value, .{}, &out.writer) catch |err| {
        lua.raise(L, "zilu.json.encode: {t}", .{err});
    };

    const text = out.toOwnedSlice() catch lua.raise(L, "zilu.json.encode: out of memory", .{});
    defer allocator.free(text);

    lua.zilu_lua_pushlstring(L, text.ptr, text.len);
    return 1;
}

/// `zilu.json.decode(text) -> value`
fn decode(L: *lua.lua_State) callconv(.c) c_int {
    const text = lua.checkString(L, 1);
    const allocator = gpa(L);

    var parsed = Json.parseFromSlice(Json.Value, allocator, text, .{}) catch |err| {
        lua.raise(L, "zilu.json.decode: {t}", .{err});
    };
    defer parsed.deinit();

    pushJson(L, parsed.value, 0);
    return 1;
}

const fmt = std.fmt;

/// `require("zilu.json")`
pub export fn luaopen_zilu_json(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.newTable(state);
    lua.setFunction(state, "encode", encode);
    lua.setFunction(state, "decode", decode);

    return 1;
}
