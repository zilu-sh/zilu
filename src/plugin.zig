const std = @import("std");
const abi_mod = @import("abi.zig");
const main_mod = @import("main.zig");

const shim = abi_mod;

/// 插件清单。只支持 zilu.toml 里最简单的那几行 key = "value"。
pub const Manifest = struct {
    name: []const u8 = "",
    version: []const u8 = "",
    lib: []const u8 = "",
};

pub fn parseManifest(text: []const u8, arena: std.mem.Allocator) !Manifest {
    var manifest = Manifest{};

    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') continue; // section header, ignored

        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t\"");
        var value = std.mem.trim(u8, line[eq + 1 ..], " \t");

        if (value.len >= 2 and value[0] == '"' and value[value.len - 1] == '"') {
            value = value[1 .. value.len - 1];
        }

        if (std.mem.eql(u8, key, "name")) {
            manifest.name = try arena.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "version")) {
            manifest.version = try arena.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "lib")) {
            manifest.lib = try arena.dupe(u8, value);
        }
    }

    return manifest;
}

/// 加载 ~/.zilu/packages/ 下的所有插件。
pub fn loadAll(ctx: *main_mod.Ctx, state: *abi_mod.abi.State) !void {
    var dir = std.Io.Dir.cwd().openDir(ctx.io, ctx.paths.packages, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return, // 还没装过插件
        else => return err,
    };
    defer dir.close(ctx.io);

    var it = dir.iterate();
    while (try it.next(ctx.io)) |entry| {
        if (entry.kind != .directory) continue;

        const pkg_dir = try std.fs.path.join(ctx.arena, &.{ ctx.paths.packages, entry.name });
        const manifest_path = try std.fs.path.join(ctx.arena, &.{ pkg_dir, "zilu.toml" });
        const text = std.Io.Dir.cwd().readFileAlloc(ctx.io, manifest_path, ctx.arena, .limited(64 * 1024)) catch continue;

        const manifest = try parseManifest(text, ctx.arena);
        if (manifest.lib.len == 0) continue;

        const lib_path = try std.fs.path.join(ctx.arena, &.{ pkg_dir, manifest.lib });
        try loadPlugin(ctx, state, lib_path);
    }
}

pub fn loadPlugin(ctx: *main_mod.Ctx, state: *abi_mod.abi.State, lib_path: []const u8) !void {
    var lib = std.DynLib.open(lib_path) catch |err| {
        try ctx.out.eprint("zilu: cannot load plugin {s}: {t}\n", .{ lib_path, err });
        return err;
    };

    const init_fn = lib.lookup(abi_mod.abi.PluginInitFn, "zilu_plugin_init") orelse {
        try ctx.out.eprint("zilu: {s} has no zilu_plugin_init symbol\n", .{lib_path});
        return error.MissingPluginEntry;
    };

    var err_buf: [1024]u8 = undefined;
    if (shim.zilu_plugin_register(state, init_fn, &err_buf, err_buf.len) != 0) {
        try ctx.out.eprint("zilu: {s}\n", .{err_buf});
        return error.PluginInitFailed;
    }

    // 动态库必须一直留在内存里：插件的函数指针还挂在 Luau 的栈上。
    try ctx.libs.append(ctx.arena, lib);
}
