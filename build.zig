const std = @import("std");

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
    "src/luau_shim.cpp",
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
    });

    mod.addIncludePath(b.path("include"));
    mod.addIncludePath(b.path("src"));
    mod.addIncludePath(b.path("vendor/luau/Common/include"));
    mod.addIncludePath(b.path("vendor/luau/Ast/include"));
    mod.addIncludePath(b.path("vendor/luau/Bytecode/include"));
    mod.addIncludePath(b.path("vendor/luau/Compiler/include"));
    mod.addIncludePath(b.path("vendor/luau/VM/include"));

    mod.addCSourceFiles(.{
        .files = &luau_sources,
        .flags = &.{ "-std=c++17", "-fexceptions" },
        .language = .cpp,
    });

    // C 侧的 ABI 布局导出，供 Zig 侧比对
    mod.addCSourceFiles(.{
        .files = &.{"src/abi_check.c"},
        .flags = &.{},
        .language = .c,
    });

    // 宿主与插件共享的 ABI 定义
    const abi_mod = b.createModule(.{
        .root_source_file = b.path("include/zilu_api_v1.zig"),
        .target = target,
        .optimize = optimize,
    });
    mod.addImport("zilu_api", abi_mod);

    const exe = b.addExecutable(.{
        .name = "zilu",
        .root_module = mod,
    });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());

    const run_step = b.step("run", "运行 zilu");
    run_step.dependOn(&run.step);

    // 插件示例：zilu.fs —— 编译成动态库，和官方插件同一条流水线
    const plugin_mod = b.createModule(.{
        .root_source_file = b.path("plugins/zilu.fs/src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    plugin_mod.addImport("zilu_api", abi_mod);

    const plugin = b.addLibrary(.{
        .name = "zilu_fs",
        .linkage = .dynamic,
        .root_module = plugin_mod,
    });
    b.installArtifact(plugin);

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_mod.addImport("zilu_api", abi_mod);
    test_mod.addIncludePath(b.path("include"));
    test_mod.addCSourceFiles(.{
        .files = &.{"src/abi_check.c"},
        .flags = &.{},
        .language = .c,
    });

    const tests = b.addTest(.{ .root_module = test_mod });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "跑单元测试");
    test_step.dependOn(&run_tests.step);
}
