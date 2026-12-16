//! zilu.csv —— CSV 的读与写。
//!
//! 口径对着 parquet-cli 的 `stdlib.rs` 里的 csv 模块：
//! 双引号包起来的单元里可以有逗号与换行，里面的两个引号算一个引号；
//! `\r` 一律丢掉；所有单元读出来都是字符串。

const std = @import("std");
const lua = @import("lua_api");

const Io = std.Io;

fn io() Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// 解析 CSV 文本 → 行（每行是单元的数组）。
fn parse(text: []const u8, arena: std.mem.Allocator) !std.ArrayList([][]const u8) {
    var rows: std.ArrayList([][]const u8) = .empty;
    var row: std.ArrayList([]const u8) = .empty;
    var cell: std.ArrayList(u8) = .empty;
    var quoted = false;

    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        switch (c) {
            '"' => {
                if (quoted and i + 1 < text.len and text[i + 1] == '"') {
                    try cell.append(arena, '"');
                    i += 1;
                } else {
                    quoted = !quoted;
                }
            },
            ',' => {
                if (!quoted) {
                    try row.append(arena, try cell.toOwnedSlice(arena));
                    cell = .empty;
                } else {
                    try cell.append(arena, c);
                }
            },
            '\n' => {
                if (!quoted) {
                    try row.append(arena, try cell.toOwnedSlice(arena));
                    cell = .empty;
                    try rows.append(arena, try row.toOwnedSlice(arena));
                    row = .empty;
                } else {
                    try cell.append(arena, c);
                }
            },
            '\r' => {},
            else => try cell.append(arena, c),
        }
    }

    if (cell.items.len > 0 or row.items.len > 0) {
        try row.append(arena, try cell.toOwnedSlice(arena));
        try rows.append(arena, try row.toOwnedSlice(arena));
    }

    return rows;
}

/// 一个单元要不要加引号。
fn needsQuote(text: []const u8) bool {
    return std.mem.indexOfAny(u8, text, ",\"\n") != null;
}

fn quote(text: []const u8, out: *std.ArrayList(u8), arena: std.mem.Allocator) !void {
    if (!needsQuote(text)) {
        try out.appendSlice(arena, text);
        return;
    }
    try out.append(arena, '"');
    for (text) |c| {
        if (c == '"') try out.append(arena, '"');
        try out.append(arena, c);
    }
    try out.append(arena, '"');
}

/// 把一张表（行 × 单元）写成 CSV 文本。
fn writeRows(L: *lua.lua_State, idx: c_int, arena: std.mem.Allocator) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;

    const rows = lua.zilu_lua_rawgeti(L, idx, 1);
    _ = rows;
    lua.zilu_lua_settop(L, -2);

    // 逐行遍历：栈上 [table, index]
    const count = lua.zilu_lua_rawgeti(L, idx, 1); // 取 #rows 不准，改用逐个 rawgeti
    _ = count;
    lua.zilu_lua_settop(L, -2);

    var row_index: c_int = 1;
    var first_row = true;
    while (true) {
        _ = lua.zilu_lua_rawgeti(L, idx, row_index);
        const row_type = lua.zilu_lua_type(L, -1);
        if (row_type == lua.zilu_lua_type_nil()) {
            lua.zilu_lua_settop(L, -2);
            break;
        }

        // 行之间用换行分隔，末尾不留换行
        if (!first_row) try out.append(arena, '\n');
        first_row = false;

        var cell_index: c_int = 1;
        var first = true;
        while (true) {
            _ = lua.zilu_lua_rawgeti(L, -1, cell_index);
            const cell_type = lua.zilu_lua_type(L, -1);
            if (cell_type == lua.zilu_lua_type_nil()) {
                lua.zilu_lua_settop(L, -2);
                break;
            }

            if (!first) try out.append(arena, ',');
            first = false;

            // 类型常量是运行时的（Luau 的枚举编号跟普通 Lua 对不上），switch 不行
            if (cell_type == lua.zilu_lua_type_string()) {
                var len: usize = 0;
                const p = lua.zilu_lua_tolstring(L, -1, &len);
                try quote(@as([*]const u8, @ptrCast(p))[0..len], &out, arena);
            } else if (cell_type == lua.zilu_lua_type_number()) {
                try out.print(arena, "{d}", .{lua.zilu_lua_tonumber(L, -1)});
            } else if (cell_type == lua.zilu_lua_type_boolean()) {
                try out.appendSlice(arena, if (lua.zilu_lua_toboolean(L, -1) != 0) "true" else "false");
            }

            lua.zilu_lua_settop(L, -2); // 弹掉单元
            cell_index += 1;
        }

        lua.zilu_lua_settop(L, -2); // 弹掉行
        row_index += 1;
    }

    return out.toOwnedSlice(arena);
}

/// `csv.decode(text)` → 行
fn decode(state: *lua.lua_State) callconv(.c) c_int {
    const text = lua.checkString(state, 1);

    var arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const rows = parse(text, arena) catch |err| {
        lua.raise(state, "zilu.csv.decode: {t}", .{err});
    };

    lua.zilu_lua_createtable(state, @intCast(rows.items.len), 0);
    for (rows.items, 0..) |row, i| {
        lua.zilu_lua_createtable(state, @intCast(row.len), 0);
        for (row, 0..) |cell, j| {
            lua.zilu_lua_pushlstring(state, cell.ptr, cell.len);
            lua.zilu_lua_rawseti(state, -2, @intCast(j + 1));
        }
        lua.zilu_lua_rawseti(state, -2, @intCast(i + 1));
    }

    return 1;
}

/// `csv.encode(rows)` → 文本
fn encode(state: *lua.lua_State) callconv(.c) c_int {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const text = writeRows(state, 1, arena) catch |err| {
        lua.raise(state, "zilu.csv.encode: {t}", .{err});
    };

    lua.zilu_lua_pushlstring(state, text.ptr, text.len);
    return 1;
}

/// `csv.read(path)` → 行
fn readFile(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    const text = Io.Dir.cwd().readFileAlloc(io(), path, std.heap.c_allocator, .limited(256 * 1024 * 1024)) catch |err| {
        lua.raise(state, "zilu.csv.read: {s}: {t}", .{ path, err });
    };
    defer std.heap.c_allocator.free(text);

    var arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const rows = parse(text, arena) catch |err| {
        lua.raise(state, "zilu.csv.read: {t}", .{err});
    };

    lua.zilu_lua_createtable(state, @intCast(rows.items.len), 0);
    for (rows.items, 0..) |row, i| {
        lua.zilu_lua_createtable(state, @intCast(row.len), 0);
        for (row, 0..) |cell, j| {
            lua.zilu_lua_pushlstring(state, cell.ptr, cell.len);
            lua.zilu_lua_rawseti(state, -2, @intCast(j + 1));
        }
        lua.zilu_lua_rawseti(state, -2, @intCast(i + 1));
    }

    return 1;
}

/// `csv.write(path, rows)`
fn writeFile(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);

    var arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const text = writeRows(state, 2, arena) catch |err| {
        lua.raise(state, "zilu.csv.write: {t}", .{err});
    };

    Io.Dir.cwd().writeFile(io(), .{ .sub_path = path, .data = text }) catch |err| {
        lua.raise(state, "zilu.csv.write: {s}: {t}", .{ path, err });
    };

    lua.zilu_lua_pushnil(state);
    return 1;
}

/// `require("zilu.csv")`
pub export fn luaopen_zilu_csv(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.newTable(state);
    lua.setFunction(state, "decode", decode);
    lua.setFunction(state, "encode", encode);
    lua.setFunction(state, "read", readFile);
    lua.setFunction(state, "write", writeFile);

    return 1;
}
