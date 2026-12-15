const std = @import("std");
const abi_mod = @import("abi.zig");
const main_mod = @import("main.zig");
const plugin_mod = @import("plugin.zig");

const shim = abi_mod;

pub fn run(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    var sandboxed = true;
    var script: ?[]const u8 = null;

    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--non-sandbox")) {
            sandboxed = false;
        } else if (std.mem.eql(u8, arg, "--sandbox")) {
            sandboxed = true;
        } else if (std.mem.startsWith(u8, arg, "--")) {
            try ctx.out.eprint("zilu run: unknown flag {s}\n", .{arg});
            return error.UnknownFlag;
        } else {
            script = arg;
        }
    }

    const path = script orelse {
        try ctx.out.eprint("zilu run: missing script path\n", .{});
        return error.MissingScript;
    };

    const source = std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.gpa, .limited(64 * 1024 * 1024)) catch |err| {
        try ctx.out.eprint("zilu: cannot read {s}: {t}\n", .{ path, err });
        return err;
    };
    defer ctx.gpa.free(source);

    const state = shim.zilu_state_open(if (sandboxed) 1 else 0) orelse return error.OutOfMemory;
    defer shim.zilu_state_close(state);

    if (!sandboxed) try plugin_mod.loadAll(ctx, state);

    const chunkname = try std.fmt.allocPrintSentinel(ctx.arena, "@{s}", .{path}, 0);

    var err_buf: [4096]u8 = undefined;
    if (shim.zilu_state_run(state, source.ptr, source.len, chunkname.ptr, &err_buf, err_buf.len) != 0) {
        try ctx.out.eprint("{s}\n", .{err_buf});
        return error.ScriptFailed;
    }
}
