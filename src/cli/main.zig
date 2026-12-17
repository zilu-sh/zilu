const std = @import("std");

// 预载进宿主状态的 zilu 模块
const zilu_io = @import("zilu_io");
const zilu_json = @import("zilu_json");
const zilu_os = @import("zilu_os");
const zilu_http = @import("zilu_http");
const zilu_compress = @import("zilu_compress");
const zilu_process = @import("zilu_process");
const zilu_path = @import("zilu_path");
const zilu_encoding = @import("zilu_encoding");
const zilu_crypto = @import("zilu_crypto");
const zilu_yaml = @import("zilu_yaml");
const zilu_tsv = @import("zilu_tsv");
const zilu_csv = @import("zilu_csv");

pub const paths_mod = @import("paths.zig");
const cmd_run = @import("cmd_run.zig");
const cmd_zig = @import("cmd_zig.zig");
const cmd_pm = @import("cmd_pm.zig");
const cmd_rock = @import("cmd_rock.zig");

pub const version = "0.2.1";

/// 宿主侧的桥（src/cli/luau_shim.cpp）。
pub const ModuleEntry = extern struct {
    name: [*:0]const u8,
    init: ?*const fn (*anyopaque) callconv(.c) c_int,
};

/// 要预载的模块。聚成 require("zilu") 那张表。
pub const module_entries = [_]ModuleEntry{
    .{ .name = "io", .init = zilu_io.luaopen_zilu_io },
    .{ .name = "json", .init = zilu_json.luaopen_zilu_json },
    .{ .name = "os", .init = zilu_os.luaopen_zilu_os },
    .{ .name = "encoding", .init = zilu_encoding.luaopen_zilu_encoding },
    .{ .name = "crypto", .init = zilu_crypto.luaopen_zilu_crypto },
    .{ .name = "yaml", .init = zilu_yaml.luaopen_zilu_yaml },
    .{ .name = "tsv", .init = zilu_tsv.luaopen_zilu_tsv },
    .{ .name = "csv", .init = zilu_csv.luaopen_zilu_csv },
    .{ .name = "http", .init = zilu_http.luaopen_zilu_http },
    .{ .name = "compress", .init = zilu_compress.luaopen_zilu_compress },
    .{ .name = "process", .init = zilu_process.luaopen_zilu_process },
    .{ .name = "path", .init = zilu_path.luaopen_zilu_path },
};

pub extern fn zilu_state_open(
    sandboxed: c_int,
    modules: ?[*]const ModuleEntry,
    module_count: usize,
) ?*anyopaque;
pub extern fn zilu_state_close(state: *anyopaque) void;
pub extern fn zilu_state_eval_rockspec(
    state: *anyopaque,
    source: [*c]const u8,
    len: usize,
    out: [*c]u8,
    outcap: usize,
    err: [*c]u8,
    errcap: usize,
) c_int;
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

        // **流式**而不是定位写：定位模式会从偏移 0 开始写，
        // 把文件里已有的内容（shell 的输出、别的进程的输出）覆盖掉。
        const writer = try arena.create(std.Io.File.Writer);
        writer.* = std.Io.File.stdout().writerStreaming(io, out_buf);

        const err_writer = try arena.create(std.Io.File.Writer);
        err_writer.* = std.Io.File.stderr().writerStreaming(io, err_buf);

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
    environ: *const std.process.Environ.Map,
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

    const paths = paths_mod.Paths.init(arena, init.environ_map) catch |err| {
        try out.eprint("zilu: cannot locate home directory: {t}\n", .{err});
        out.flush() catch {};
        std.process.exit(1);
    };

    var ctx = Ctx{
        .io = init.io,
        .gpa = init.gpa,
        .arena = arena,
        .environ = init.environ_map,
        .paths = paths,
        .out = out,
    };

    dispatch(&ctx, args[1..]) catch |err| {
        try ctx.out.eprint("zilu: {t}\n", .{err});
        // exit() 不会跑 defer，缓冲里的东西得先吐出去
        ctx.out.flush() catch {};
        std.process.exit(1);
    };
}

fn dispatch(ctx: *Ctx, full: []const [:0]const u8) !void {
    const cmd = full[0];
    const args = full[1..];

    if (std.mem.eql(u8, cmd, "run")) {
        return cmd_run.run(ctx, args);
    }
    if (std.mem.eql(u8, cmd, "zig")) {
        return cmd_zig.run(ctx, args);
    }
    if (std.mem.eql(u8, cmd, "rock")) {
        // luarocks 的替身 —— 对齐 luarocks 的命令与目录
        return cmd_rock.run(ctx, args);
    }
    if (std.mem.eql(u8, cmd, "pm")) {
        // pm 的子命令在 pm 自己的命名空间里：zilu pm ls / add / rm / search
        return cmd_pm.run(ctx, args);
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
        \\  zilu pm ls                             List installed packages
        \\  zilu pm add <pkg>...                   Install a package (prebuilt binary)
        \\  zilu pm rm <pkg>...                    Remove a package
        \\  zilu pm search <term>                  Search the registry
        \\  zilu rock install <rockspec>           Install a rock (luarocks-compatible)
        \\  zilu version                           Print the version
        \\
        \\The library is the product: require("zilu.csv") works in any Lua
        \\5.1 / 5.3 / 5.4 / 5.5 and in Luau. This command line is a convenience
        \\host that embeds Luau and preloads the library.
        \\
        \\The default sandbox has no system capabilities: no os, no debug, no
        \\zilu module. --non-sandbox unlocks them.
        \\
    , .{version});
}
