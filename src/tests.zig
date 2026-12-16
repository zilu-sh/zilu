const std = @import("std");
const paths_mod = @import("cli_paths");

test "路径布局：根目录下的四个子目录" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var map = std.process.Environ.Map.init(arena.allocator());
    defer map.deinit();
    try map.put("ZILU_HOME", "/tmp/zilu-test");

    const paths = try paths_mod.Paths.init(arena.allocator(), &map);
    try std.testing.expectEqualStrings("/tmp/zilu-test", paths.root);
    try std.testing.expectEqualStrings("/tmp/zilu-test/bin", paths.bin);
    try std.testing.expectEqualStrings("/tmp/zilu-test/toolchains", paths.toolchains);
    try std.testing.expectEqualStrings("/tmp/zilu-test/packages", paths.packages);
    try std.testing.expectEqualStrings("/tmp/zilu-test/cache", paths.cache);
    try std.testing.expectEqualStrings("/tmp/zilu-test/include", paths.include);
}

test "路径布局：没有 ZILU_HOME 时挂在 HOME 下" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var map = std.process.Environ.Map.init(arena.allocator());
    defer map.deinit();
    try map.put("HOME", "/home/someone");

    const paths = try paths_mod.Paths.init(arena.allocator(), &map);
    try std.testing.expectEqualStrings("/home/someone/.zilu", paths.root);
}
