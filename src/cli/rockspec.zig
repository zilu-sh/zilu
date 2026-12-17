//! rockspec —— luarocks 的包描述文件。
//!
//! rockspec 就是一段 Lua 代码，所以读它得**跑一遍 Lua**。
//! 我们内嵌了 Luau（`zilu_state_eval_rockspec`），不多要任何依赖 ——
//! 这跟 luarocks 自己用 Lua 读 rockspec 是一样的道理，只是解释器是自带的。

const std = @import("std");

/// build.modules / build.install.lib 里的一条：模块名 → 文件路径。
pub const Entry = struct {
    /// require 的名字（"foo.bar"）
    name: []const u8,
    /// 文件路径（相对源码树）
    path: []const u8,
};

pub const Rockspec = struct {
    package: []const u8,
    version: []const u8,
    /// 源码地址（tar.gz / zip / git …）
    source_url: ?[]const u8,
    /// build.type："builtin" / "none" / "make" / "command" …
    build_type: ?[]const u8,
    /// build.modules —— 要编的模块
    modules: []Entry,
    /// build.install.lib —— 已经编好的，装哪儿
    install_lib: []Entry,
    dependencies: [][]const u8,

    pub fn deinit(self: Rockspec, gpa: std.mem.Allocator) void {
        gpa.free(self.package);
        gpa.free(self.version);
        if (self.source_url) |u| gpa.free(u);
        if (self.build_type) |t| gpa.free(t);
        for (self.modules) |e| {
            gpa.free(e.name);
            gpa.free(e.path);
        }
        gpa.free(self.modules);
        for (self.install_lib) |e| {
            gpa.free(e.name);
            gpa.free(e.path);
        }
        gpa.free(self.install_lib);
        for (self.dependencies) |d| gpa.free(d);
        gpa.free(self.dependencies);
    }
};
