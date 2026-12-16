---
name: zilu
description: zilu —— 用 Zig 写的 Lua 库。普通 Lua 5.1/5.4 与 Luau 都能 require；能力来自 Zig 标准库；薄桥吃掉三种 Lua 的 C API 差异。
metadata:
  related: "zilu-sh/mneme"
---

# AGENTS.md —— zilu 代码库约定

> 人类可读版本 → [README.md](./README.md)

这是 zilu 的代码仓库。**沉淀与讨论在 [zilu-sh/mneme](https://github.com/zilu-sh/mneme)**，
本仓库只放代码。

---

## zilu 是什么

**一个 Lua 库**，用 Zig 实现。宿主是普通 Lua（5.1 / 5.4）或 Luau，
`require("zilu")` 拿到一张表（`zilu.fs`、`zilu.json`……）。

**不是**插件系统，**不是**框架，**不是**自带运行时的工具。
命令行 `zilu` 只是个便利宿主（内嵌 Luau、预载库）。

---

## 四条硬约束

**一、库不链接任何 Lua。**
`lua_*` 由宿主在加载时提供。所以动态库必须允许未定义符号
（`linker_allow_shlib_undefined = true`），宿主必须导出自己的 Lua 符号。

**二、Zig 侧只认 `zilu_lua_*`。**
三种 Lua 的链接方式与符号集都不同（见 `src/bridge/lua_bridge.inc` 开头），
差异全部由桥翻译。**Zig 代码里不许出现裸的 `lua_xxx` 声明。**

**三、类型常量不能硬编码。**
Luau 的类型枚举里多一个 `LUA_TVECTOR`，跟普通 Lua 的编号对不上。
常量由桥给出（`zilu_lua_type_table()` 等），Zig 侧调用它们。

**四、一个库源码，三套动态库。**
`src/bridge/` 下每个 flavor 一个 TU（`lua51.cpp` / `lua54.cpp` / `luau.cpp`），
共用 `lua_bridge.inc`。加 flavor 就是加一个 TU + 一套头文件。

---

## 版本

- Zig **0.17+**（用的是 0.17 的 `std.Io` 接口）
- Lua **5.1**（编译基线，vendor/lua）、**5.4**（vendor/lua54）
- Luau **0.750**，源码内嵌在 `vendor/luau/`（只用 Common / Ast / Bytecode / Compiler / VM）

---

## 目录

```
src/
  lib.zig         库入口：luaopen_zilu / luaopen_zilu_fs / luaopen_zilu_json
  lua_api.zig     手写的 Lua C API 可移植子集（刻意不用哪些符号，文件头有表）
  lua_alloc.zig   Lua 的分配器 → std.mem.Allocator
  mod_fs.zig      文件与目录
  mod_json.zig    JSON 编码解码
  bridge/         薄桥：lua_bridge.inc + 每个 flavor 一个 TU
  cli/            命令行宿主（内嵌 Luau）
```

---

## 容易踩的坑

- **`lua_settable` 的栈序**：键在次顶、值在栈顶（三个版本一致）。
  键不是 NUL 结尾的，只能走 `settable`，不能走 `setfield`。
- **分配器的 `resize`**：永远返回 false。Lua 的分配器只有 realloc 语义，
  它可能把内存搬走 —— 搬走了就没法告诉调用方新地址在哪。
  返回 false 让调用方自己 alloc + copy + free。
- **`lua_getfield` / `lua_rawgeti`**：5.1 返回 void，5.4 与 Luau 返回值的类型。桥里处理。
- **Zig 的 build 不跟踪 C 源码的 `#include`**：改了 `.inc` 要 `touch` 那个 `.cpp` 才会重编。
- **`std.Io.File.Writer` 不能按值复制**：它的 `Io.Writer` 靠 `@fieldParentPtr` 找回自己。
- **`std.process.exit` 不跑 `defer`**：缓冲里的输出会丢。

---

## 常用命令

```bash
zig build                              # 调试版
zig build -Doptimize=ReleaseFast      # 发布版
zig build test                        # 单元测试
LUA51=... LUA54=... bash tests/run.sh # 功能测试（三种宿主）
./zig-out/bin/zilu run script.luau    # 沙箱里跑
./zig-out/bin/zilu run --non-sandbox script.luau
```

## 提交

- 提交信息写**为什么**，不写改了什么（diff 自己会说）。
- 不提交 `zig-out/`、`.zig-cache/`、`crate/target/`。
