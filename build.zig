const std = @import("std");
const builtin = @import("builtin");

/// 编译进 zilu 可执行文件的 Luau 源码。显式列出，而不是 glob ——
/// 这样"我们到底编了哪些上游文件"是可审计的。
const luau_sources = [_][]const u8{
    "vendor/luau/Common/src/BytecodeWire.cpp",
    "vendor/luau/Common/src/StringUtils.cpp",
    "vendor/luau/Common/src/TimeTrace.cpp",
    "vendor/luau/Ast/src/Allocator.cpp",
    "vendor/luau/Ast/src/Ast.cpp",
    "vendor/luau/Ast/src/Confusables.cpp",
    "vendor/luau/Ast/src/Cst.cpp",
    "vendor/luau/Ast/src/Lexer.cpp",
    "vendor/luau/Ast/src/Location.cpp",
    "vendor/luau/Ast/src/Parser.cpp",
    "vendor/luau/Ast/src/PrettyPrinter.cpp",
    "vendor/luau/Bytecode/src/BytecodeBuilder.cpp",
    "vendor/luau/Compiler/src/BuiltinFolding.cpp",
    "vendor/luau/Compiler/src/Builtins.cpp",
    "vendor/luau/Compiler/src/Compiler.cpp",
    "vendor/luau/Compiler/src/ConstantFolding.cpp",
    "vendor/luau/Compiler/src/CostModel.cpp",
    "vendor/luau/Compiler/src/lcode.cpp",
    "vendor/luau/Compiler/src/TableShape.cpp",
    "vendor/luau/Compiler/src/Types.cpp",
    "vendor/luau/Compiler/src/ValueTracking.cpp",
    "vendor/luau/VM/src/lapi.cpp",
    "vendor/luau/VM/src/laux.cpp",
    "vendor/luau/VM/src/lbaselib.cpp",
    "vendor/luau/VM/src/lbitlib.cpp",
    "vendor/luau/VM/src/lbuffer.cpp",
    "vendor/luau/VM/src/lbuflib.cpp",
    "vendor/luau/VM/src/lbuiltins.cpp",
    "vendor/luau/VM/src/lclass.cpp",
    "vendor/luau/VM/src/lclasslib.cpp",
    "vendor/luau/VM/src/lcorolib.cpp",
    "vendor/luau/VM/src/ldblib.cpp",
    "vendor/luau/VM/src/ldebug.cpp",
    "vendor/luau/VM/src/ldo.cpp",
    "vendor/luau/VM/src/lfunc.cpp",
    "vendor/luau/VM/src/lgc.cpp",
    "vendor/luau/VM/src/lgcdebug.cpp",
    "vendor/luau/VM/src/linit.cpp",
    "vendor/luau/VM/src/lmathlib.cpp",
    "vendor/luau/VM/src/lmem.cpp",
    "vendor/luau/VM/src/lnumprint.cpp",
    "vendor/luau/VM/src/lobject.cpp",
    "vendor/luau/VM/src/loslib.cpp",
    "vendor/luau/VM/src/lperf.cpp",
    "vendor/luau/VM/src/lstate.cpp",
    "vendor/luau/VM/src/lstring.cpp",
    "vendor/luau/VM/src/lstrlib.cpp",
    "vendor/luau/VM/src/ltable.cpp",
    "vendor/luau/VM/src/ltablib.cpp",
    "vendor/luau/VM/src/ltm.cpp",
    "vendor/luau/VM/src/ludata.cpp",
    "vendor/luau/VM/src/lutf8lib.cpp",
    "vendor/luau/VM/src/lveclib.cpp",
    "vendor/luau/VM/src/lvmexecute.cpp",
    "vendor/luau/VM/src/lvmload.cpp",
    "vendor/luau/VM/src/lvmutils.cpp",
    "src/cli/luau_shim.cpp",
};

/// zilu 的模块表。每个模块一个动态库 —— 对应 luarocks 的一个包。
const ModuleSpec = struct {
    /// 模块名，也是 require 时的后半段：require("zilu.csv")
    name: []const u8,
    /// 源码
    source: []const u8,
};

const modules = [_]ModuleSpec{
    .{ .name = "io", .source = "src/modules/io.zig" },
    .{ .name = "json", .source = "src/modules/json.zig" },
    .{ .name = "csv", .source = "src/modules/csv.zig" },
    .{ .name = "tsv", .source = "src/modules/tsv.zig" },
    .{ .name = "yaml", .source = "src/modules/yaml.zig" },
    .{ .name = "crypto", .source = "src/modules/crypto.zig" },
    .{ .name = "encoding", .source = "src/modules/encoding.zig" },
    .{ .name = "os", .source = "src/modules/os.zig" },
    .{ .name = "http", .source = "src/modules/http.zig" },
    .{ .name = "compress", .source = "src/modules/compress.zig" },
    .{ .name = "process", .source = "src/modules/process.zig" },
    .{ .name = "path", .source = "src/modules/path.zig" },
};

/// 一份 Lua 库源码，按宿主编几遍。
///
/// Lua 的 C API 在 5.1 / 5.3 / 5.4 / 5.5 / Luau 之间**符号集不同**
/// （哪些是宏、哪些是函数），链接方式也不同（Luau 是 C++ 名字修饰）。
/// 所以每个宿主一套动态库。
const Flavor = struct {
    /// 名字：产物名、pm 的 --lua 旗标、清单里都用它
    name: []const u8,
    /// 装到哪儿（相对于安装目录）
    install_dir: []const u8,
    /// 桥的源文件
    bridge: []const u8,
    /// Lua 头文件在哪
    include: []const u8,
    /// 是不是 Luau 那一版（扩展名跟普通 Lua 不一样）
    is_luau: bool = false,
};

const flavors = [_]Flavor{
    .{ .name = "5.1", .install_dir = "lib/lua/5.1", .bridge = "src/bridge/lua51.cpp", .include = "vendor/lua" },
    .{ .name = "5.3", .install_dir = "lib/lua/5.3", .bridge = "src/bridge/lua53.cpp", .include = "vendor/lua53" },
    .{ .name = "5.4", .install_dir = "lib/lua/5.4", .bridge = "src/bridge/lua54.cpp", .include = "vendor/lua54" },
    .{ .name = "5.5", .install_dir = "lib/lua/5.5", .bridge = "src/bridge/lua55.cpp", .include = "vendor/lua55" },
    .{ .name = "luau", .install_dir = "lib/luau", .bridge = "src/bridge/luau.cpp", .include = "vendor/luau/VM/include", .is_luau = true },
};

/// Luau 那一版在 flavors 里的位置 —— 命令行内嵌的就是它。
const luau_index = blk: {
    for (flavors, 0..) |flavor, i| {
        if (flavor.is_luau) break :blk i;
    }
    @compileError("flavors 里必须有 Luau 那一版");
};

/// 动态库的扩展名。
///
/// 普通 Lua 一律 .so —— Lua 的 package.cpath 默认就是 "./?.so"，
/// macOS 上也一样（Lua 模块在 macOS 上就叫 .so）。
/// 只有 Luau 那一版按平台的惯例来（macOS 用 .dylib）。
fn moduleExt(is_luau: bool, os_tag: std.Target.Os.Tag) []const u8 {
    if (os_tag == .windows) return ".dll";
    if (is_luau and os_tag == .macos) return ".dylib";
    return ".so";
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // 发布版剥掉调试信息。
    //
    // 不剥的话 Linux 的 .so 会大十倍（带 DWARF 的 http.so 是 10 MB，
    // 剥完 1 MB 上下）—— 产物是给人下载的，不是给人反编译的。
    const strip = switch (optimize) {
        .Debug, .ReleaseSafe => false,
        .ReleaseFast, .ReleaseSmall => true,
    };

    // Lua API 与分配器是共用的，跟宿主无关
    const api_mod = b.createModule(.{
        .root_source_file = b.path("src/lua_api.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
    });
    const alloc_mod = b.createModule(.{
        .root_source_file = b.path("src/lua_alloc.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
    });
    alloc_mod.addImport("lua_api", api_mod);

    // ---- 桥：每个 flavor 一份，只编译一次 ----
    // 桥必须**共享**：每个模块都自己带一份的话，命令行里会链进好几份，
    // 同一个符号出现多次。
    var bridge_mods: [flavors.len]*std.Build.Module = undefined;
    for (flavors, 0..) |flavor, fi| {
        const m = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .strip = strip,
        });
        m.addIncludePath(b.path(flavor.include));
        m.addCSourceFiles(.{
            .files = &.{flavor.bridge},
            .flags = &.{"-std=c++17"},
            .language = .cpp,
        });
        bridge_mods[fi] = m;
    }

    // ---- 每个模块，每个宿主一套动态库 ----
    var module_objects: [modules.len][flavors.len]*std.Build.Module = undefined;

    for (modules, 0..) |spec, mi| {
        for (flavors, 0..) |flavor, fi| {
            const mod = b.createModule(.{
                .root_source_file = b.path(spec.source),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
                .strip = strip,
            });
            mod.addImport("lua_api", api_mod);
            mod.addImport("lua_alloc", alloc_mod);
            mod.addImport("bridge", bridge_mods[fi]);

            const lib = b.addLibrary(.{
                .name = b.fmt("zilu_{s}", .{spec.name}),
                .linkage = .dynamic,
                .root_module = mod,
            });
            // lua_* 由宿主在加载时提供：这个动态库不链接任何 Lua
            lib.linker_allow_shlib_undefined = true;

            const dest = b.fmt("{s}/zilu/{s}{s}", .{ flavor.install_dir, spec.name, moduleExt(flavor.is_luau, target.result.os.tag) });
            const install_lib = b.addInstallFileWithDir(lib.getEmittedBin(), .prefix, dest);
            b.getInstallStep().dependOn(&install_lib.step);

            module_objects[mi][fi] = mod;
        }
    }

    // ---- 命令行宿主 ----
    // 宿主内嵌 Luau，所以它用的是 Luau 那一版的模块。
    const cli_mod = b.createModule(.{
        .root_source_file = b.path("src/cli/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
        .strip = strip,
    });

    cli_mod.addIncludePath(b.path("src/cli"));
    cli_mod.addIncludePath(b.path("vendor/luau/Common/include"));
    cli_mod.addIncludePath(b.path("vendor/luau/Ast/include"));
    cli_mod.addIncludePath(b.path("vendor/luau/Bytecode/include"));
    cli_mod.addIncludePath(b.path("vendor/luau/Compiler/include"));
    cli_mod.addIncludePath(b.path("vendor/luau/VM/include"));

    cli_mod.addCSourceFiles(.{
        .files = &luau_sources,
        .flags = &.{ "-std=c++17", "-fexceptions" },
        .language = .cpp,
    });

    // 宿主直接链入库的代码：不用 dlopen，也不用导出 Luau 符号
    for (modules, 0..) |spec, mi| {
        cli_mod.addImport(b.fmt("zilu_{s}", .{spec.name}), module_objects[mi][luau_index]);
    }
    cli_mod.addImport("lua_api", api_mod);
    cli_mod.addImport("lua_alloc", alloc_mod);

    const exe = b.addExecutable(.{
        .name = "zilu",
        .root_module = cli_mod,
    });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());

    const run_step = b.step("run", "运行 zilu");
    run_step.dependOn(&run.step);

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_mod.addImport("cli_paths", b.createModule(.{
        .root_source_file = b.path("src/cli/paths.zig"),
        .target = target,
        .optimize = optimize,
    }));

    const tests = b.addTest(.{ .root_module = test_mod });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "跑单元测试");
    test_step.dependOn(&run_tests.step);
}

