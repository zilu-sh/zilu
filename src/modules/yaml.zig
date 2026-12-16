//! zilu.yaml —— YAML 的一个子集。
//!
//! 支持：块映射、块序列、嵌套（按缩进）、标量（字符串 / 整数 / 浮点 / 布尔 / null）、
//! 单双引号、行内流式 `[a, b]` 与 `{a: 1}`、`#` 注释。
//! **不支持**：锚点、别名、标签、多文档、`|` 与 `>` 块标量、复杂键。
//!
//! 这不是完整的 YAML —— 是一份够用的子集，够读配置文件、够写回配置。
//! 遇到不认的东西会报错，不猜。

const std = @import("std");
const lua = @import("lua_api");

const Allocator = std.mem.Allocator;

const Node = union(enum) {
    null_value,
    bool: bool,
    int: i64,
    float: f64,
    string: []const u8,
    seq: []Node,
    map: []Pair,
};

const Pair = struct { key: []const u8, value: Node };

/// 显式错误集：解析函数互相递归，交给编译器推断会绕成环。
const YamlError = error{ BadYamlMap, BadYamlPair, OutOfMemory };

// ---------- 解析 ----------

const Line = struct {
    indent: usize,
    text: []const u8,
};

const Parser = struct {
    lines: []Line,
    pos: usize = 0,
    arena: Allocator,

    fn peek(self: *Parser) ?Line {
        if (self.pos >= self.lines.len) return null;
        return self.lines[self.pos];
    }
};

/// 去掉注释与首尾空白。引号里的 # 不算注释。
fn stripComment(text: []const u8) []const u8 {
    var in_single = false;
    var in_double = false;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (c == '\'' and !in_double) in_single = !in_single;
        if (c == '"' and !in_single) in_double = !in_double;
        if (c == '#' and !in_single and !in_double) {
            // # 只有在行首或前面是空白时才算注释
            if (i == 0 or text[i - 1] == ' ' or text[i - 1] == '\t') return text[0..i];
        }
    }
    return text;
}

fn collectLines(text: []const u8, arena: Allocator) ![]Line {
    var lines: std.ArrayList(Line) = .empty;

    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, "\r");
        const trimmed = stripComment(line);
        const content = std.mem.trim(u8, trimmed, " \t");
        if (content.len == 0) continue;
        if (std.mem.eql(u8, content, "---")) continue; // 文档分隔，忽略
        const indent = std.mem.indexOf(u8, line, content).?;
        try lines.append(arena, .{ .indent = indent, .text = content });
    }

    return lines.toOwnedSlice(arena);
}

/// 一个标量或流式集合。
fn parseValue(text: []const u8, arena: Allocator) YamlError!Node {
    const value = std.mem.trim(u8, text, " \t");
    if (value.len == 0) return .null_value;

    if (value[0] == '"') return .{ .string = try parseDoubleQuoted(value, arena) };
    if (value[0] == '\'') return .{ .string = try parseSingleQuoted(value, arena) };
    if (value[0] == '[') return try parseFlowSeq(value, arena);
    if (value[0] == '{') return try parseFlowMap(value, arena);

    if (std.mem.eql(u8, value, "null") or std.mem.eql(u8, value, "~") or
        std.mem.eql(u8, value, "Null") or std.mem.eql(u8, value, "NULL"))
        return .null_value;

    if (std.mem.eql(u8, value, "true") or std.mem.eql(u8, value, "True") or std.mem.eql(u8, value, "TRUE"))
        return .{ .bool = true };
    if (std.mem.eql(u8, value, "false") or std.mem.eql(u8, value, "False") or std.mem.eql(u8, value, "FALSE"))
        return .{ .bool = false };

    if (std.fmt.parseInt(i64, value, 10)) |number| {
        return .{ .int = number };
    } else |_| {}

    if (std.fmt.parseFloat(f64, value)) |number| {
        return .{ .float = number };
    } else |_| {}

    return .{ .string = try arena.dupe(u8, value) };
}

fn parseDoubleQuoted(text: []const u8, arena: Allocator) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 1;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\\' and i + 1 < text.len) {
            i += 1;
            out.append(arena, switch (text[i]) {
                'n' => '\n',
                't' => '\t',
                'r' => '\r',
                '0' => 0,
                else => text[i],
            }) catch {};
            continue;
        }
        if (text[i] == '"') break;
        out.append(arena, text[i]) catch {};
    }
    return out.toOwnedSlice(arena);
}

fn parseSingleQuoted(text: []const u8, arena: Allocator) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 1;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\'' and i + 1 < text.len and text[i + 1] == '\'') {
            out.append(arena, '\'') catch {};
            i += 1;
            continue;
        }
        if (text[i] == '\'') break;
        out.append(arena, text[i]) catch {};
    }
    return out.toOwnedSlice(arena);
}

/// `[a, b, c]`
fn parseFlowSeq(text: []const u8, arena: Allocator) YamlError!Node {
    const inner = std.mem.trim(u8, text[1 .. text.len - 1], " \t");
    var items: std.ArrayList(Node) = .empty;

    var i: usize = 0;
    var depth: usize = 0;
    var start: usize = 0;
    while (i < inner.len) : (i += 1) {
        const c = inner[i];
        if (c == '[' or c == '{') depth += 1;
        if (c == ']' or c == '}') depth -= 1;
        if (c == ',' and depth == 0) {
            try items.append(arena, try parseValue(inner[start..i], arena));
            start = i + 1;
        }
    }
    if (std.mem.trim(u8, inner[start..], " \t").len > 0) {
        try items.append(arena, try parseValue(inner[start..], arena));
    }

    return .{ .seq = try items.toOwnedSlice(arena) };
}

/// `{a: 1, b: 2}`
fn parseFlowMap(text: []const u8, arena: Allocator) YamlError!Node {
    const inner = std.mem.trim(u8, text[1 .. text.len - 1], " \t");
    var pairs: std.ArrayList(Pair) = .empty;

    var i: usize = 0;
    var depth: usize = 0;
    var start: usize = 0;
    while (i < inner.len) : (i += 1) {
        const c = inner[i];
        if (c == '[' or c == '{') depth += 1;
        if (c == ']' or c == '}') depth -= 1;
        if (c == ',' and depth == 0) {
            try pairs.append(arena, try parsePair(inner[start..i], arena));
            start = i + 1;
        }
    }
    if (std.mem.trim(u8, inner[start..], " \t").len > 0) {
        try pairs.append(arena, try parsePair(inner[start..], arena));
    }

    return .{ .map = try pairs.toOwnedSlice(arena) };
}

/// `key: value` —— 键可能是带引号的。
fn parsePair(text: []const u8, arena: Allocator) YamlError!Pair {
    const colon = findKeyColon(text) orelse return error.BadYamlPair;
    const key_text = std.mem.trim(u8, text[0..colon], " \t");
    const key = if (key_text.len > 0 and (key_text[0] == '"' or key_text[0] == '\''))
        try parseDoubleQuoted(key_text, arena)
    else
        try arena.dupe(u8, key_text);
    const value = try parseValue(text[colon + 1 ..], arena);
    return .{ .key = key, .value = value };
}

/// 找键与值之间的冒号：后面必须跟着空白或行尾。
fn findKeyColon(text: []const u8) ?usize {
    var in_single = false;
    var in_double = false;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (c == '\'' and !in_double) in_single = !in_single;
        if (c == '"' and !in_single) in_double = !in_double;
        if (c == ':' and !in_single and !in_double) {
            if (i + 1 == text.len or text[i + 1] == ' ' or text[i + 1] == '\t') return i;
        }
    }
    return null;
}

fn parseBlock(p: *Parser) YamlError!Node {
    const line = p.peek() orelse return .null_value;

    if (line.text[0] == '-' and (line.text.len == 1 or line.text[1] == ' ')) {
        return parseSeq(p, line.indent);
    }
    return parseMap(p, line.indent);
}

fn parseMap(p: *Parser, indent: usize) YamlError!Node {
    var pairs: std.ArrayList(Pair) = .empty;

    while (p.peek()) |line| {
        if (line.indent != indent) break;
        if (line.text[0] == '-' and (line.text.len == 1 or line.text[1] == ' ')) break;

        const colon = findKeyColon(line.text) orelse return error.BadYamlMap;
        const key_text = std.mem.trim(u8, line.text[0..colon], " \t");
        const key = if (key_text.len > 0 and (key_text[0] == '"' or key_text[0] == '\''))
            try parseDoubleQuoted(key_text, p.arena)
        else
            try p.arena.dupe(u8, key_text);

        const rest = std.mem.trim(u8, line.text[colon + 1 ..], " \t");
        p.pos += 1;

        if (rest.len == 0) {
            // 值在下面缩进更深的地方
            const next = p.peek();
            if (next != null and next.?.indent > indent) {
                try pairs.append(p.arena, .{ .key = key, .value = try parseBlock(p) });
            } else {
                try pairs.append(p.arena, .{ .key = key, .value = .null_value });
            }
        } else {
            try pairs.append(p.arena, .{ .key = key, .value = try parseValue(rest, p.arena) });
        }
    }

    return .{ .map = try pairs.toOwnedSlice(p.arena) };
}

fn parseSeq(p: *Parser, indent: usize) YamlError!Node {
    var items: std.ArrayList(Node) = .empty;

    while (p.peek()) |line| {
        if (line.indent != indent) break;
        if (!(line.text[0] == '-' and (line.text.len == 1 or line.text[1] == ' '))) break;

        const rest = std.mem.trim(u8, line.text[1..], " \t");
        p.pos += 1;

        if (rest.len == 0) {
            const next = p.peek();
            if (next != null and next.?.indent > indent) {
                try items.append(p.arena, try parseBlock(p));
            } else {
                try items.append(p.arena, .null_value);
            }
        } else if (findKeyColon(rest) != null and rest[0] != '[' and rest[0] != '{') {
            // "- key: value" —— 序列里的一项是个映射
            const colon = findKeyColon(rest).?;
            const key_text = std.mem.trim(u8, rest[0..colon], " \t");
            const key = try p.arena.dupe(u8, key_text);
            const value = try parseValue(rest[colon + 1 ..], p.arena);

            var pairs: std.ArrayList(Pair) = .empty;
            try pairs.append(p.arena, .{ .key = key, .value = value });

            // 同一项的后续键，缩进更深
            while (p.peek()) |more| {
                if (more.indent <= indent) break;
                if (more.text[0] == '-' and (more.text.len == 1 or more.text[1] == ' ')) break;
                const inner_colon = findKeyColon(more.text) orelse break;
                const inner_key = try p.arena.dupe(u8, std.mem.trim(u8, more.text[0..inner_colon], " \t"));
                const inner_rest = std.mem.trim(u8, more.text[inner_colon + 1 ..], " \t");
                p.pos += 1;
                if (inner_rest.len == 0) {
                    const next = p.peek();
                    if (next != null and next.?.indent > more.indent) {
                        try pairs.append(p.arena, .{ .key = inner_key, .value = try parseBlock(p) });
                    } else {
                        try pairs.append(p.arena, .{ .key = inner_key, .value = .null_value });
                    }
                } else {
                    try pairs.append(p.arena, .{ .key = inner_key, .value = try parseValue(inner_rest, p.arena) });
                }
            }

            try items.append(p.arena, .{ .map = try pairs.toOwnedSlice(p.arena) });
        } else {
            try items.append(p.arena, try parseValue(rest, p.arena));
        }
    }

    return .{ .seq = try items.toOwnedSlice(p.arena) };
}

/// YAML 文本 → 一棵树。
fn parse(text: []const u8, arena: Allocator) !Node {
    const lines = try collectLines(text, arena);
    if (lines.len == 0) return .null_value;

    var parser = Parser{ .lines = lines, .arena = arena };
    return parseBlock(&parser);
}

// ---------- 树 → Lua ----------

fn pushNode(state: *lua.lua_State, node: Node) void {
    switch (node) {
        .null_value => lua.zilu_lua_pushnil(state),
        .bool => |b| lua.zilu_lua_pushboolean(state, if (b) 1 else 0),
        .int => |n| lua.zilu_lua_pushnumber(state, @floatFromInt(n)),
        .float => |f| lua.zilu_lua_pushnumber(state, f),
        .string => |s| lua.zilu_lua_pushlstring(state, s.ptr, s.len),
        .seq => |items| {
            lua.zilu_lua_createtable(state, @intCast(items.len), 0);
            for (items, 0..) |item, i| {
                pushNode(state, item);
                lua.zilu_lua_rawseti(state, -2, @intCast(i + 1));
            }
        },
        .map => |pairs| {
            lua.zilu_lua_createtable(state, 0, @intCast(pairs.len));
            for (pairs) |pair| {
                lua.zilu_lua_pushlstring(state, pair.key.ptr, pair.key.len);
                pushNode(state, pair.value);
                lua.zilu_lua_settable(state, -3);
            }
        },
    }
}

// ---------- 生成 ----------

fn needsQuote(text: []const u8) bool {
    if (text.len == 0) return true;
    if (std.mem.indexOfAny(u8, text, ":#\n\"'") != null) return true;
    if (std.mem.trim(u8, text, " \t").len != text.len) return true;
    if (std.ascii.isDigit(text[0])) return true;
    return false;
}

fn emitNode(out: *std.ArrayList(u8), arena: Allocator, node: Node, indent: usize) !void {
    switch (node) {
        .null_value => try out.appendSlice(arena, "null\n"),
        .bool => |b| try out.appendSlice(arena, if (b) "true\n" else "false\n"),
        .int => |n| try out.print(arena, "{d}\n", .{n}),
        .float => |f| try out.print(arena, "{d}\n", .{f}),
        .string => |s| {
            if (needsQuote(s)) {
                try out.append(arena, '"');
                for (s) |c| {
                    if (c == '"' or c == '\\') try out.append(arena, '\\');
                    if (c == '\n') {
                        try out.appendSlice(arena, "\\n");
                        continue;
                    }
                    try out.append(arena, c);
                }
                try out.appendSlice(arena, "\"\n");
            } else {
                try out.appendSlice(arena, s);
                try out.append(arena, '\n');
            }
        },
        .seq => |items| {
            for (items) |item| {
                try out.appendNTimes(arena, ' ', indent);
                try out.append(arena, '-');
                switch (item) {
                    .seq, .map => {
                        try out.append(arena, '\n');
                        try emitNode(out, arena, item, indent + 2);
                    },
                    else => {
                        try out.append(arena, ' ');
                        try emitNode(out, arena, item, 0);
                    },
                }
            }
        },
        .map => |pairs| {
            for (pairs) |pair| {
                try out.appendNTimes(arena, ' ', indent);
                try out.appendSlice(arena, pair.key);
                try out.appendSlice(arena, ": ");
                switch (pair.value) {
                    .seq, .map => {
                        try out.append(arena, '\n');
                        try emitNode(out, arena, pair.value, indent + 2);
                    },
                    else => {
                        try emitNode(out, arena, pair.value, 0);
                    },
                }
            }
        },
    }
}

// ---------- 对外的函数 ----------

/// `yaml.decode(text)` → 值
fn decode(state: *lua.lua_State) callconv(.c) c_int {
    const text = lua.checkString(state, 1);

    var arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const node = parse(text, arena) catch |err| {
        lua.raise(state, "zilu.yaml.decode: {t}", .{err});
    };

    pushNode(state, node);
    return 1;
}

/// `yaml.encode(value)` → 文本
fn encode(state: *lua.lua_State) callconv(.c) c_int {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Lua 值 → 树：表按"连续的整数键"当序列，其它当映射
    const node = luaToNode(state, 1, arena) catch |err| {
        lua.raise(state, "zilu.yaml.encode: {t}", .{err});
    };

    var out: std.ArrayList(u8) = .empty;
    emitNode(&out, arena, node, 0) catch |err| {
        lua.raise(state, "zilu.yaml.encode: {t}", .{err});
    };

    lua.zilu_lua_pushlstring(state, out.items.ptr, out.items.len);
    return 1;
}

/// Lua 值 → 树。
fn luaToNode(state: *lua.lua_State, idx: c_int, arena: Allocator) !Node {
    const kind = lua.zilu_lua_type(state, idx);

    if (kind == lua.zilu_lua_type_nil()) return .null_value;
    if (kind == lua.zilu_lua_type_boolean()) return .{ .bool = lua.zilu_lua_toboolean(state, idx) != 0 };
    if (kind == lua.zilu_lua_type_number()) {
        const n = lua.zilu_lua_tonumber(state, idx);
        if (n == @trunc(n)) return .{ .int = @intFromFloat(n) };
        return .{ .float = n };
    }
    if (kind == lua.zilu_lua_type_string()) {
        var len: usize = 0;
        const p = lua.zilu_lua_tolstring(state, idx, &len);
        return .{ .string = try arena.dupe(u8, @as([*]const u8, @ptrCast(p))[0..len]) };
    }
    if (kind != lua.zilu_lua_type_table()) return .null_value;

    // 序列还是映射：看有没有 [1]
    _ = lua.zilu_lua_rawgeti(state, idx, 1);
    const is_seq = lua.zilu_lua_type(state, -1) != lua.zilu_lua_type_nil();
    lua.zilu_lua_settop(state, -2);

    if (is_seq) {
        var items: std.ArrayList(Node) = .empty;
        var i: c_int = 1;
        while (true) {
            _ = lua.zilu_lua_rawgeti(state, idx, i);
            if (lua.zilu_lua_type(state, -1) == lua.zilu_lua_type_nil()) {
                lua.zilu_lua_settop(state, -2);
                break;
            }
            try items.append(arena, try luaToNode(state, -1, arena));
            lua.zilu_lua_settop(state, -2);
            i += 1;
        }
        return .{ .seq = try items.toOwnedSlice(arena) };
    }

    var pairs: std.ArrayList(Pair) = .empty;
    lua.zilu_lua_pushnil(state);
    while (lua.zilu_lua_next(state, idx) != 0) {
        // 栈顶是值，下面是键
        const key_idx = lua.zilu_lua_gettop(state) - 1;
        const value_idx = lua.zilu_lua_gettop(state);

        var len: usize = 0;
        const key_ptr = lua.zilu_lua_tolstring(state, key_idx, &len);
        const key = try arena.dupe(u8, @as([*]const u8, @ptrCast(key_ptr))[0..len]);
        const value = try luaToNode(state, value_idx, arena);

        try pairs.append(arena, .{ .key = key, .value = value });
        lua.zilu_lua_settop(state, key_idx);
    }

    return .{ .map = try pairs.toOwnedSlice(arena) };
}

/// `require("zilu.yaml")`
pub export fn luaopen_zilu_yaml(L: *anyopaque) callconv(.c) c_int {
    const state: *lua.lua_State = @ptrCast(L);

    lua.newTable(state);
    lua.setFunction(state, "decode", decode);
    lua.setFunction(state, "encode", encode);

    return 1;
}
