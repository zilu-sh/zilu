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

/// 一份 Lua 库源码，按宿主编几遍。
///
/// Lua 的 C API 在 5.1 / 5.4 / Luau 之间**符号集不同**（哪些是宏、哪些是函数），
/// 链接方式也不同（Luau 是 C++ 名字修饰）。所以每个宿主一套动态库。
const Flavor = struct {
    /// 装到哪儿（相对于安装目录）
    install_path: []const u8,
    /// 桥的源文件
    bridge: []const u8,
    /// Lua 头文件在哪
    include: []const u8,
};

const flavors = [_]Flavor{
    .{ .install_path = "lib/lua/5.1/zilu.so", .bridge = "src/bridge/lua51.cpp", .include = "vendor/lua" },
    .{ .install_path = "lib/lua/5.4/zilu.so", .bridge = "src/bridge/lua54.cpp", .include = "vendor/lua54" },
    .{ .install_path = "lib/luau/zilu.dylib", .bridge = "src/bridge/luau.cpp", .include = "vendor/luau/VM/include" },
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // ---- 库：产品本体 ----
    var flavor_modules: [flavors.len]*std.Build.Module = undefined;
    for (flavors, 0..) |flavor, i| {
        const mod = b.createModule(.{
            .root_source_file = b.path("src/lib.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        mod.addIncludePath(b.path(flavor.include));

        mod.addCSourceFiles(.{
            .files = &.{flavor.bridge},
            .flags = &.{"-std=c++17"},
            .language = .cpp,
        });

        const lib = b.addLibrary(.{
            .name = "zilu",
            .linkage = .dynamic,
            .root_module = mod,
        });
        // lua_* 由宿主在加载时提供：这个动态库不链接任何 Lua
        lib.linker_allow_shlib_undefined = true;

        const install_lib = b.addInstallFileWithDir(lib.getEmittedBin(), .prefix, flavor.install_path);
        b.getInstallStep().dependOn(&install_lib.step);

        flavor_modules[i] = mod;
    }

    // ---- 命令行宿主 ----
    // 宿主内嵌 Luau，所以它用的是 Luau 那一版的库。
    const luau_module = flavor_modules[2];

    const cli_mod = b.createModule(.{
        .root_source_file = b.path("src/cli/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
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
    cli_mod.addImport("zilu_lib", luau_module);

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
