const std = @import("std");
pub const paths_mod = @import("paths.zig");
pub const plugin_mod = @import("plugin.zig");
pub const cmd_run = @import("cmd_run.zig");
pub const cmd_zig = @import("cmd_zig.zig");
pub const cmd_install = @import("cmd_install.zig");

pub const version = "0.1.0";

/// 带缓冲的 stdout / stderr。
///
/// File.Writer 必须待在固定地址上：它的 Io.Writer 靠 @fieldParentPtr 找回自己，
/// 一旦这个结构体被按值复制，写入就落到已经失效的栈上了。
pub const Out = struct {
    writer: *std.Io.File.Writer,
    err_writer: *std.Io.File.Writer,

    pub fn init(io: std.Io, arena: std.mem.Allocator) !Out {
        const out_buf = try arena.alloc(u8, 4096);
        const err_buf = try arena.alloc(u8, 4096);

        const writer = try arena.create(std.Io.File.Writer);
        writer.* = std.Io.File.stdout().writer(io, out_buf);

        const err_writer = try arena.create(std.Io.File.Writer);
        err_writer.* = std.Io.File.stderr().writer(io, err_buf);

        return .{ .writer = writer, .err_writer = err_writer };
    }

    pub fn print(self: Out, comptime fmt: []const u8, args: anytype) !void {
        try self.writer.interface.print(fmt, args);
    }

    pub fn eprint(self: Out, comptime fmt: []const u8, args: anytype) !void {
        try self.err_writer.interface.print(fmt, args);
    }

    pub fn flush(self: Out) !void {
        try self.writer.interface.flush();
        try self.err_writer.interface.flush();
    }
};

pub const Ctx = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    paths: paths_mod.Paths,
    out: Out,
    /// 已加载的插件动态库。进程结束前不关闭：插件的函数指针还在 Luau 栈上。
    /// 挂在 arena 上，退出时统一回收，不会被分配器报成泄漏。
    libs: std.ArrayListUnmanaged(std.DynLib) = .empty,
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    var out = try Out.init(init.io, arena);
    defer out.flush() catch {};

    if (args.len < 2) {
        try usage(&out);
        return;
    }

    const cmd = args[1];
    const cmd_args = args[2..];

    const paths = paths_mod.Paths.init(arena, init.environ_map) catch |err| {
        try out.eprint("zilu: cannot locate home directory: {t}\n", .{err});
        out.flush() catch {};
        std.process.exit(1);
    };

    var ctx = Ctx{
        .io = init.io,
        .gpa = init.gpa,
        .arena = arena,
        .paths = paths,
        .out = out,
    };

    dispatch(&ctx, cmd, cmd_args) catch |err| {
        try ctx.out.eprint("zilu: {t}\n", .{err});
        // exit() 不会跑 defer，缓冲里的东西得先吐出去
        ctx.out.flush() catch {};
        std.process.exit(1);
    };
}

fn dispatch(ctx: *Ctx, cmd: []const u8, args: []const [:0]const u8) !void {
    if (std.mem.eql(u8, cmd, "run")) {
        return cmd_run.run(ctx, args);
    }
    if (std.mem.eql(u8, cmd, "install")) {
        return cmd_install.run(ctx, args);
    }
    if (std.mem.eql(u8, cmd, "zig")) {
        return cmd_zig.run(ctx, args);
    }
    if (std.mem.eql(u8, cmd, "version") or std.mem.eql(u8, cmd, "--version")) {
        try ctx.out.print("zilu {s}\n", .{version});
        return;
    }
    if (std.mem.eql(u8, cmd, "help") or std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h")) {
        return usage(&ctx.out);
    }

    try ctx.out.eprint("zilu: unknown command '{s}'\n\n", .{cmd});
    try usage(&ctx.out);
    return error.UnknownCommand;
}

fn usage(out: *Out) !void {
    try out.print(
        \\zilu {s} — Zig + Luau runtime
        \\
        \\Usage:
        \\  zilu run [--non-sandbox] <file.luau>   Run a Luau script
        \\  zilu install <pkg>                     Install a zilu.* plugin
        \\  zilu zig install <version>             Download a Zig toolchain
        \\  zilu zig use <version>                 Select the active toolchain
        \\  zilu zig list                          List installed toolchains
        \\  zilu version                           Print the version
        \\
        \\The default sandbox has no system capabilities: no filesystem, no network,
        \\no plugins. --non-sandbox unlocks the installed zilu.* modules.
        \\
    , .{version});
}
