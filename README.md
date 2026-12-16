# zilu

> 用 Zig 写的 Lua 库 —— 能力来自 Zig 标准库。

zilu 是一个 **Lua 模块**：用 Zig 实现，暴露成普通 Lua 与 Luau 能直接 `require` 的库。
底层能力来自 Zig 标准库（fs、json、net、http、crypto……），不拖任何外部 C 库。

```lua
local zilu = require("zilu")

zilu.fs.write_file("out.txt", "hi\n")
local text = zilu.fs.read_file("out.txt")
local obj = zilu.json.decode('{"a":[1,2]}')
```

---

## 为什么

Zig 的标准库已经把文件、JSON、HTTP/TLS、压缩、进程、加密这些系统级能力做完了，
而且不拖 OpenSSL、不拖 zlib。把它们包成 Lua 模块，
中间**没有胶水层** —— 也不需要 FFI、不需要 binding generator。

- 一个 `.so`，不拖运行时
- Lua 5.1 / 5.4 / Luau 都能用
- 每个宿主一套动态库（原因见下）

---

## 三个 flavor

同一份 Zig 源码，按宿主编三遍，装在不同目录：

```
lib/lua/5.1/zilu.so      给 Lua 5.1
lib/lua/5.4/zilu.so      给 Lua 5.4
lib/luau/zilu.dylib      给 Luau（宿主自己 dlopen）
```

**为什么不是一个库通用？** 两个原因，都是 Lua 自己的历史包袱：

1. **链接方式不同。** 普通 Lua 的头文件不带 `extern "C"` —— C++ 消费者要自己包一层，
   否则引用的符号是 C++ 名字修饰的，跟 C 编译出来的 liblua 对不上。
   Luau 的 VM 本来就是 C++ 编的，修饰名才是对的。
2. **符号集不同。** Lua 5.1 有 `lua_tonumber`，5.4 把它变成了宏（底层是 `lua_tonumberx`）；
   `lua_getallocf` 是 5.2 才有的；Luau 的类型枚举里还多一个 `LUA_TVECTOR`。

所以有一层薄桥（`src/bridge/lua_bridge.inc`）把差异全吃掉：
Zig 侧只认 `zilu_lua_*` 这一组名字，桥按 flavor 翻译。

---

## 宿主的要求

宿主必须**导出自己的 Lua 符号**，否则动态库里的 `lua_*` 找不到主人：

- Linux：`-rdynamic`（`zig build-exe -rdynamic`）
- macOS：`-Wl,-export_dynamic`，或把 Lua 做成共享库

这是所有 Lua C 模块的通用要求，不是 zilu 特有的。

---

## 命令行

`zilu` 命令行是个**便利宿主**：内嵌 Luau，预载 zilu 库。

```
zilu run [--non-sandbox] <file.luau>
zilu zig install <version>       下载一个 Zig 工具链
```

默认沙箱：不开 `os`/`debug`，不加载 zilu 库 —— 纯计算。
`--non-sandbox` 才解锁。

---

## 目录

```
include/          公共 ABI
src/
  lib.zig         库入口：luaopen_zilu / luaopen_zilu_fs / luaopen_zilu_json
  lua_api.zig     手写的 Lua C API 可移植子集
  lua_alloc.zig   Lua 的分配器 → std.mem.Allocator
  mod_fs.zig      文件与目录
  mod_json.zig    JSON 编码解码
  bridge/         薄桥：把三种 Lua 的差异吃掉
  cli/            命令行宿主（内嵌 Luau）
vendor/lua/       Lua 5.1 头文件（编译基线）
vendor/lua54/     Lua 5.4 头文件
vendor/luau/      内嵌的 Luau 源码
tests/            功能测试（三种宿主各跑一遍）
```

---

## 构建与测试

```bash
zig build -Doptimize=ReleaseFast
zig build test

# 功能测试要真的装上解释器：
LUA51=/path/to/lua5.1 LUA54=/path/to/lua5.4 bash tests/run.sh
```

需要 Zig 0.17+（用的是 0.17 的 `std.Io` 接口）。

---

## 加一个模块

```zig
// src/mod_xxx.zig
const std = @import("std");
const lua = @import("lua_api.zig");

fn hello(state: *lua.lua_State, ud: ?*anyopaque) callconv(.c) c_int {
    _ = ud;
    lua.zilu_lua_pushlstring(state, "hi", 2);
    return 1;
}

pub fn register(L: *lua.lua_State) void {
    lua.newTable(L);
    lua.setFunction(L, "hello", hello);
}
```

在 `src/lib.zig` 里挂上去，再在 `include/` 里补一份说明。

---

## crates.io

`zilu` 这个名字在 crates.io 上被本工程占着 —— crate 只发一个最小版本，
内容指向这里。crates.io 的包名要发出一个版本才算占住，空仓不占位。

## License

MIT
