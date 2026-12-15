const std = @import("std");
const plugin_mod = @import("plugin.zig");
const abi = @import("zilu_api");

// C 侧导出的真实布局（src/abi_check.c）
extern const zilu_abi_api_size: usize;
extern const zilu_abi_api_offsets: [13]usize;
extern const zilu_abi_api_offset_count: usize;
extern const zilu_abi_func_size: usize;
extern const zilu_abi_func_name_offset: usize;
extern const zilu_abi_func_func_offset: usize;
extern const zilu_abi_module_size: usize;
extern const zilu_abi_module_name_offset: usize;
extern const zilu_abi_module_funcs_offset: usize;

test "manifest 解析" {
    const text =
        \\# zilu plugin manifest
        \\name = "zilu.fs"
        \\version = "0.1.0"
        \\lib = "zilu.fs.dylib"
        \\
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const manifest = try plugin_mod.parseManifest(text, arena.allocator());
    try std.testing.expectEqualStrings("zilu.fs", manifest.name);
    try std.testing.expectEqualStrings("0.1.0", manifest.version);
    try std.testing.expectEqualStrings("zilu.fs.dylib", manifest.lib);
}

test "manifest 缺字段时留空" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const manifest = try plugin_mod.parseManifest("name = \"zilu.io\"\n", arena.allocator());
    try std.testing.expectEqualStrings("zilu.io", manifest.name);
    try std.testing.expectEqualStrings("", manifest.lib);
    try std.testing.expectEqualStrings("", manifest.version);
}

// ABI 有两份写法（C 头文件与 Zig 文件）。插件是按 C 那份编译的，
// 宿主是按 Zig 那份用的 —— 布局对不上就是最隐蔽的一类 bug。
test "C 与 Zig 的 ABI 布局一致" {
    try std.testing.expectEqual(13, zilu_abi_api_offset_count);

    try std.testing.expectEqual(@sizeOf(abi.Api), zilu_abi_api_size);
    try std.testing.expectEqual(@sizeOf(abi.Func), zilu_abi_func_size);
    try std.testing.expectEqual(@sizeOf(abi.Module), zilu_abi_module_size);

    try std.testing.expectEqual(@offsetOf(abi.Func, "name"), zilu_abi_func_name_offset);
    try std.testing.expectEqual(@offsetOf(abi.Func, "func"), zilu_abi_func_func_offset);
    try std.testing.expectEqual(@offsetOf(abi.Module, "name"), zilu_abi_module_name_offset);
    try std.testing.expectEqual(@offsetOf(abi.Module, "funcs"), zilu_abi_module_funcs_offset);

    const expected = [_]usize{
        @offsetOf(abi.Api, "version"),
        @offsetOf(abi.Api, "alloc"),
        @offsetOf(abi.Api, "dealloc"),
        @offsetOf(abi.Api, "arg_count"),
        @offsetOf(abi.Api, "arg_is_string"),
        @offsetOf(abi.Api, "arg_string"),
        @offsetOf(abi.Api, "arg_number"),
        @offsetOf(abi.Api, "arg_bool"),
        @offsetOf(abi.Api, "ret_nil"),
        @offsetOf(abi.Api, "ret_bool"),
        @offsetOf(abi.Api, "ret_number"),
        @offsetOf(abi.Api, "ret_string"),
        @offsetOf(abi.Api, "ret_error"),
    };
    try std.testing.expectEqualSlices(usize, &expected, &zilu_abi_api_offsets);
}
