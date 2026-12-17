const std = @import("std");

/// ~/.zilu 的目录布局。ZILU_HOME 可以改根目录，方便测试与多版本共存。
pub const Paths = struct {
    root: []const u8,
    bin: []const u8,
    toolchains: []const u8,
    packages: []const u8,
    cache: []const u8,
    include: []const u8,

    pub fn init(arena: std.mem.Allocator, environ: *const std.process.Environ.Map) !Paths {
        const home = environ.get("ZILU_HOME") orelse blk: {
            const h = environ.get("HOME") orelse environ.get("USERPROFILE") orelse
                return error.NoHomeDirectory;
            break :blk try std.fs.path.join(arena, &.{ h, ".zilu" });
        };

        return .{
            .root = home,
            .bin = try std.fs.path.join(arena, &.{ home, "bin" }),
            .toolchains = try std.fs.path.join(arena, &.{ home, "toolchains" }),
            .packages = try std.fs.path.join(arena, &.{ home, "packages" }),
            .cache = try std.fs.path.join(arena, &.{ home, "cache" }),
            .include = try std.fs.path.join(arena, &.{ home, "include" }),
        };
    }

    /// 当前选中的 Zig 工具链版本；没选过就是 null。
    pub fn activeZigVersion(self: Paths, arena: std.mem.Allocator, io: std.Io) !?[]const u8 {
        const path = try std.fs.path.join(arena, &.{ self.root, "zig-version" });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64)) catch return null;
        return std.mem.trim(u8, bytes, " \t\r\n");
    }

    /// 项目级的东西放在哪儿。
    ///
    /// 默认 `.x-cmd/zulu/` —— 跟这个生态放项目态的地方一致。
    /// ZILU_PROJECT_DIR 可以改（monorepo、测试都用得上）。
    pub fn projectRoot(arena: std.mem.Allocator, environ: *const std.process.Environ.Map) ![]const u8 {
        if (environ.get("ZILU_PROJECT_DIR")) |dir| return dir;
        return std.fs.path.join(arena, &.{ ".x-cmd", "zulu" });
    }

    pub fn setActiveZigVersion(self: Paths, arena: std.mem.Allocator, io: std.Io, version: []const u8) !void {
        const path = try std.fs.path.join(arena, &.{ self.root, "zig-version" });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = version });
    }
};
