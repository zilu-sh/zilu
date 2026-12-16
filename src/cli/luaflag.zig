//! Lua 版本的旗标。
//!
//! 写法：`--lua53`、`--lua51`、`--luau` —— 只认这种紧凑写法，
//! 归一化成 `5.1` / `5.3` / `5.4` / `luau`。
//!
//! **版本是宿主的属性** —— 谁 require 谁就要那份 flavor。
//! 所以 `pm add` 默认装该平台的全部 flavor，`--lua53` 只是"我只想要 5.3 那份"。

const std = @import("std");

/// 解析一个 Lua 版本旗标。不是版本旗标就返回 null。
pub fn parse(arg: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, arg, "--luau")) return "luau";
    if (std.mem.eql(u8, arg, "--luajit")) return "luajit";

    if (!std.mem.startsWith(u8, arg, "--lua")) return null;

    const rest = arg["--lua".len..];
    if (rest.len == 0) return null;

    // "53" → "5.3"
    if (rest.len == 2 and std.ascii.isDigit(rest[0]) and std.ascii.isDigit(rest[1])) {
        return switch (rest[1]) {
            '1' => "5.1",
            '3' => "5.3",
            '4' => "5.4",
            '5' => "5.5",
            else => null,
        };
    }

    return null;
}

/// 这个版本我们有没有对应的 flavor。
pub fn known(flavor: []const u8) bool {
    const supported = [_][]const u8{ "5.1", "5.3", "5.4", "5.5", "luau", "luajit" };
    for (supported) |item| {
        if (std.mem.eql(u8, item, flavor)) return true;
    }
    return false;
}
