//! zilu.tsv —— 制表符分隔的值。
//!
//! 跟 CSV 的区别只有分隔符：单元里的制表符与换行不做转义，
//! 所以一行就是一个单元 —— 这正是 TSV 的约定。

const std = @import("std");
const lua = @import("lua_api");

const Io = std.Io;

fn io() Io {
    return std.Io.Threaded.global_single_threaded.io();
}

fn parse(text: []const u8, arena: std.mem.Allocator) !std.ArrayList([][]const u8) {
    var rows: std.ArrayList([][]const u8) = .empty;
    var row: std.ArrayList([]const u8) = .empty;
    var cell: std.ArrayList(u8) = .empty;

    var i: usize = 0;
    while (i <= text.len) : (i += 1) {
        if (i == text.len or text[i] == '\n') {
            if (i == text.len and cell.items.len == 0 and row.items.len == 0) break;
            try row.append(arena, try cell.toOwnedSlice(arena));
            cell = .empty;
            try rows.append(arena, try row.toOwnedSlice(arena));
            row = .empty;
            continue;
        }
        if (text[i] == '\r') continue;
        if (text[i] == '\t') {
            try row.append(arena, try cell.toOwnedSlice(arena));
            cell = .empty;
            continue;
        }
        try cell.append(arena, text[i]);
    }

    return rows;
}

fn writeRows(L: *lua.lua_State, idx: c_int, arena: std.mem.Allocator) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;

    var row_index: c_int = 1;
    var first_row = true;
    while (true) {
        _ = lua.zilu_lua_rawgeti(L, idx, row_index);
        if (lua.zilu_lua_type(L, -1) == lua.zilu_lua_type_nil()) {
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
            if (lua.zilu_lua_type(L, -1) == lua.zilu_lua_type_nil()) {
                lua.zilu_lua_settop(L, -2);
                break;
            }

            if (!first) try out.append(arena, '\t');
            first = false;

            const cell_type = lua.zilu_lua_type(L, -1);
            if (cell_type == lua.zilu_lua_type_string()) {
                var len: usize = 0;
                const p = lua.zilu_lua_tolstring(L, -1, &len);
                try out.appendSlice(arena, @as([*]const u8, @ptrCast(p))[0..len]);
            } else if (cell_type == lua.zilu_lua_type_number()) {
                try out.print(arena, "{d}", .{lua.zilu_lua_tonumber(L, -1)});
            } else if (cell_type == lua.zilu_lua_type_boolean()) {
                try out.appendSlice(arena, if (lua.zilu_lua_toboolean(L, -1) != 0) "true" else "false");
            }

            lua.zilu_lua_settop(L, -2);
            cell_index += 1;
        }

        lua.zilu_lua_settop(L, -2);
        if (!first_row) try out.append(arena, '\n');
        first_row = false;
        row_index += 1;
    }

    return out.toOwnedSlice(arena);
}

fn pushRows(state: *lua.lua_State, rows: []const [][]const u8) void {
    lua.zilu_lua_createtable(state, @intCast(rows.len), 0);
    for (rows, 0..) |row, i| {
        lua.zilu_lua_createtable(state, @intCast(row.len), 0);
        for (row, 0..) |cell, j| {
            lua.zilu_lua_pushlstring(state, cell.ptr, cell.len);
            lua.zilu_lua_rawseti(state, -2, @intCast(j + 1));
        }
        lua.zilu_lua_rawseti(state, -2, @intCast(i + 1));
    }
}

/// `tsv.decode(text)` → 行
fn decode(state: *lua.lua_State) callconv(.c) c_int {
    const text = lua.checkString(state, 1);

    var arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const rows = parse(text, arena) catch |err| {
        lua.raise(state, "zilu.tsv.decode: {t}", .{err});
    };

    pushRows(state, rows.items);
    return 1;
}

/// `tsv.encode(rows)` → 文本
fn encode(state: *lua.lua_State) callconv(.c) c_int {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const text = writeRows(state, 1, arena) catch |err| {
        lua.raise(state, "zilu.tsv.encode: {t}", .{err});
    };

    lua.zilu_lua_pushlstring(state, text.ptr, text.len);
    return 1;
}

/// `tsv.read(path)` → 行
fn readFile(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);
    const text = Io.Dir.cwd().readFileAlloc(io(), path, std.heap.c_allocator, .limited(256 * 1024 * 1024)) catch |err| {
        lua.raise(state, "zilu.tsv.read: {s}: {t}", .{ path, err });
    };
    defer std.heap.c_allocator.free(text);

    var arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const rows = parse(text, arena) catch |err| {
        lua.raise(state, "zilu.tsv.read: {t}", .{err});
    };

    pushRows(state, rows.items);
    return 1;
}

/// `tsv.write(path, rows)`
fn writeFile(state: *lua.lua_State) callconv(.c) c_int {
    const path = lua.checkString(state, 1);

    var arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const text = writeRows(state, 2, arena) catch |err| {
        lua.raise(state, "zilu.tsv.write: {t}", .{err});
    };

    Io.Dir.cwd().writeFile(io(), .{ .sub_path = path, .data = text }) catch |err| {
        lua.raise(state, "zilu.tsv.write: {s}: {t}", .{ path, err });
    };

    lua.zilu_lua_pushnil(state);
    return 1;
}

/// `require("zilu.tsv")`
pub export fn luaopen_zilu_tsv(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.newTable(state);
    lua.setFunction(state, "decode", decode);
    lua.setFunction(state, "encode", encode);
    lua.setFunction(state, "read", readFile);
    lua.setFunction(state, "write", writeFile);

    return 1;
}
