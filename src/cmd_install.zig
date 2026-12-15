const std = @import("std");
const builtin = @import("builtin");
const main_mod = @import("main.zig");
const plugin_mod = @import("plugin.zig");
const abi_mod = @import("abi.zig");

pub fn run(ctx: *main_mod.Ctx, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try usage(ctx);
        return;
    }

    try ensureApiFiles(ctx);

    const source = args[0];
    try installLocal(ctx, source);
}

fn usage(ctx: *main_mod.Ctx) !void {
    try ctx.out.print(
        \\Usage:
        \\  zilu install <dir>   Build a plugin from a local directory and install it
        \\
        \\A plugin directory holds zilu.toml and src/main.zig:
        \\
        \\  zilu.toml
        \\    name = "zilu.fs"
        \\    version = "0.1.0"
        \\
        \\  src/main.zig
        \\    export fn zilu_plugin_init(...) ...
        \\
    , .{});
}

/// 插件要引用 ABI，头文件得在宿主能指到的地方。
/// Zig 插件拿 ~/.zilu/include/zilu_api_v1.zig，C 插件拿同名的 .h。
fn ensureApiFiles(ctx: *main_mod.Ctx) !void {
    try std.Io.Dir.cwd().createDirPath(ctx.io, ctx.paths.include);

    const header_path = try std.fs.path.join(ctx.arena, &.{ ctx.paths.include, "zilu_api_v1.h" });
    const zig_path = try std.fs.path.join(ctx.arena, &.{ ctx.paths.include, "zilu_api_v1.zig" });

    try writeIfChanged(ctx, header_path, abi_mod.abi.c_header_source);
    try writeIfChanged(ctx, zig_path, abi_mod.abi.zig_source);
}

fn writeIfChanged(ctx: *main_mod.Ctx, path: []const u8, content: []const u8) !void {
    if (std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.arena, .limited(1 << 20)) catch null) |existing| {
        if (std.mem.eql(u8, existing, content)) return;
    }
    try std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = path, .data = content });
}

fn installLocal(ctx: *main_mod.Ctx, source: []const u8) !void {
    const manifest_path = try std.fs.path.join(ctx.arena, &.{ source, "zilu.toml" });
    const text = std.Io.Dir.cwd().readFileAlloc(ctx.io, manifest_path, ctx.arena, .limited(64 * 1024)) catch |err| {
        try ctx.out.eprint("zilu: cannot read {s}: {t}\n", .{ manifest_path, err });
        return err;
    };

    const manifest = try plugin_mod.parseManifest(text, ctx.arena);
    if (manifest.name.len == 0) {
        try ctx.out.eprint("zilu: {s} does not declare a name\n", .{manifest_path});
        return error.MissingManifestName;
    }

    const zig = try resolveZig(ctx);
    const lib_file = try std.fmt.allocPrint(ctx.arena, "{s}{s}", .{ manifest.name, libExtension() });

    const pkg_dir = try std.fs.path.join(ctx.arena, &.{ ctx.paths.packages, manifest.name });
    try std.Io.Dir.cwd().createDirPath(ctx.io, pkg_dir);

    const out_path = try std.fs.path.join(ctx.arena, &.{ pkg_dir, lib_file });

    const include_dir = ctx.paths.include;
    const abi_module = try std.fs.path.join(ctx.arena, &.{ include_dir, "zilu_api_v1.zig" });
    try ctx.out.print("zilu: building {s} with {s}\n", .{ manifest.name, zig });

    // 插件以模块方式引入 ABI：--dep zilu_api -Mroot=... -Mzilu_api=...
    const argv = [_][]const u8{
        zig,
        "build-lib",
        "-dynamic",
        "-O",
        "ReleaseFast",
        "-lc",
        "--dep",
        "zilu_api",
        "-Mroot=src/main.zig",
        try std.fmt.allocPrint(ctx.arena, "-Mzilu_api={s}", .{abi_module}),
        try std.fmt.allocPrint(ctx.arena, "-femit-bin={s}", .{out_path}),
    };

    const result = try std.process.run(ctx.gpa, ctx.io, .{
        .argv = &argv,
        .cwd = .{ .path = source },
    });
    defer ctx.gpa.free(result.stdout);
    defer ctx.gpa.free(result.stderr);

    if (!result.term.success()) {
        try ctx.out.eprint("{s}", .{result.stderr});
        return error.BuildFailed;
    }

    const installed_manifest = try std.fmt.allocPrint(ctx.arena, "name = \"{s}\"\nversion = \"{s}\"\nlib = \"{s}\"\n", .{
        manifest.name,
        if (manifest.version.len > 0) manifest.version else "0.0.0",
        lib_file,
    });
    try std.Io.Dir.cwd().writeFile(ctx.io, .{
        .sub_path = try std.fs.path.join(ctx.arena, &.{ pkg_dir, "zilu.toml" }),
        .data = installed_manifest,
    });

    try ctx.out.print("zilu: installed {s} into {s}\n", .{ manifest.name, pkg_dir });
}

/// 优先用 ~/.zilu 里装好的工具链；没有就退回 PATH 上的 zig。
fn resolveZig(ctx: *main_mod.Ctx) ![]const u8 {
    if (try ctx.paths.activeZigVersion(ctx.arena, ctx.io)) |version| {
        const candidate = try std.fs.path.join(ctx.arena, &.{ ctx.paths.toolchains, try std.fmt.allocPrint(ctx.arena, "zig-{s}", .{version}), "zig" });
        _ = std.Io.Dir.cwd().statFile(ctx.io, candidate, .{}) catch return "zig";
        return candidate;
    }
    return "zig";
}

fn libExtension() []const u8 {
    return switch (builtin.target.os.tag) {
        .windows => ".dll",
        .macos => ".dylib",
        else => ".so",
    };
}
