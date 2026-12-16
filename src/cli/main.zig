const std = @import("std");
const zilu_lib = @import("zilu_lib");

const paths_mod = @import("paths.zig");
const cmd_run = @import("cmd_run.zig");
const cmd_zig = @import("cmd_zig.zig");

pub const version = "0.2.0";

/// 宿主侧的桥（src/cli/luau_shim.cpp）。
pub const luaopen_fn = ?*const fn (*anyopaque) callconv(.c) c_int;

pub extern fn zilu_state_open(sandboxed: c_int, open_module: luaopen_fn) ?*anyopaque;
pub extern fn zilu_state_close(state: *anyopaque) void;
pub extern fn zilu_state_run(
    state: *anyopaque,
    source: [*c]const u8,
    len: usize,
    chunkname: [*c]const u8,
    err: [*c]u8,
    errcap: usize,
) c_int;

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
        \\zilu {s} — 用 Zig 写的 Lua 库
        \\
        \\Usage:
        \\  zilu run [--non-sandbox] <file.luau>   Run a Luau script
        \\  zilu zig install <version>             Download a Zig toolchain
        \\  zilu zig use <version>                 Select the active toolchain
        \\  zilu zig list                          List installed toolchains
        \\  zilu version                           Print the version
        \\
        \\The library is the product: require("zilu") works in any Lua 5.1 / 5.4
        \\and in Luau. This command line is a convenience host that embeds Luau
        \\and preloads the library.
        \\
        \\The default sandbox has no system capabilities: no os, no debug, no
        \\zilu module. --non-sandbox unlocks them.
        \\
    , .{version});
}
