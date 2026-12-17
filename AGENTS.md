---
name: zilu
description: zilu —— 用 Zig 写的一族 Lua 模块（io/json/csv/tsv/yaml/crypto/encoding/os/http/compress/process/path），普通 Lua 5.1/5.3/5.4/5.5 与 Luau 都能 require；zilu 同时是 Lua 生态的包管理器。
metadata:
  related: "zilu-sh/mneme"
---

# AGENTS.md —— zilu 代码库约定

> 人类可读版本 → [README.md](./README.md)

这是 zilu 的**唯一仓库**：模块的实现、ABI 层、命令行宿主、包管理器、发版流水线，
全在这里。**产物**（预编译二进制）不在 GitHub —— 挂在 `zilu.ljh.sh`（Cloudflare R2）。

**沉淀与讨论在 [zilu-sh/mneme](https://github.com/zilu-sh/mneme)**。

---

## zilu 是什么

**一族用 Zig 写的 Lua 模块**（`require("zilu.csv")` 那种），外加一个
**Lua 生态的包管理器**（luarocks 那套，装预编译二进制）。

---

## 五条硬约束

**一、库不链接任何 Lua。**
`lua_*` 由宿主在加载时提供。动态库必须允许未定义符号
（`linker_allow_shlib_undefined = true`），宿主必须导出自己的 Lua 符号。

**二、Zig 侧只认 `zilu_lua_*`。**
各版 Lua 的链接方式与符号集都不同（见 `src/bridge/lua_bridge.inc` 开头），
差异全部由桥翻译。**Zig 代码里不许出现裸的 `lua_xxx` 声明。**

**三、类型常量不能硬编码。**
Luau 的类型枚举里多一个 `LUA_TVECTOR`，编号跟普通 Lua 对不上。
常量由桥给出（`zilu_lua_type_table()` 等），Zig 侧调用它们。

**四、一个库源码，多套动态库。**
`src/bridge/` 下每个 flavor 一个 TU（`lua51.cpp` / `lua53.cpp` / `lua54.cpp` /
`lua55.cpp` / `luau.cpp`），共用 `lua_bridge.inc`。
加 flavor = 加一个 TU + 一套头文件，**不是**改模块。

**五、CLI 的子命令按命名空间分。**
`zilu pm ls/add/rm/search` 是包管理，`zilu run` 是宿主，`zilu zig` 是工具链。
Lua 版本的旗标统一是 `--lua51` / `--lua54` / `--lua55` / `--luau` / `--luajit`
（只认这种紧凑写法，`--lua=5.4` 不支持）。

**六、桥必须共享。**
每个模块都自己带一份桥的话，命令行里会链进好几份 —— 同一个符号出现多次，
而且会把编译器搞崩（踩过）。

---

## 容易踩的坑

- **`lua_settable` 的栈序**：键在次顶、值在栈顶（三个版本一致）。
  键不是 NUL 结尾的，只能走 `settable`，不能走 `setfield`。
- **`lua_upvalueindex` 才是读上值的办法**：`lua_getupvalue` 要的是*函数*下标，
  传伪下标会静默失败（还可能多弹一个参数）。
- **分配器的 `resize`**：永远返回 false。Lua 的分配器只有 realloc 语义，
  搬了地址就没法告诉调用方新地址在哪。
- **输出要用流式写**：`File.Writer` 的定位模式从偏移 0 开始写，会把文件里
  已有内容覆盖掉（shell 的输出、别的进程的输出都会丢）。
- **子进程需要真正的线程池**：单线程的全局 Io 起不了子进程。
- **Zig 的 build 不跟踪 C 源码的 `#include`**：改了 `.inc` 要 `touch` 那个 `.cpp`。
- **`std.Io.File.Writer` 不能按值复制**：它的 `Io.Writer` 靠 `@fieldParentPtr` 找回自己。
- **`std.process.exit` 不跑 `defer`**：缓冲里的输出会丢，退出前要显式 flush。
- **luarocks 读不了 xz**：它只会解开 `.tar.gz` / `.tgz` / `.tar.bz2` / `.zip`。
  所以产物出两份：xz 给 `zilu pm`（Zig 自带 `std.compress.xz`），gz 给 luarocks。
- **luarocks 的 `install.lib` 不做变量替换**：`$(LUA_VERSION)` 会被原样交给 `cp`。
  所以每个 Lua 版本一份清单（清单文件名里带上版本）。
- **luarocks 要 tar 包里只有一个顶层目录**，否则报 "Could not determine source directory"；
  或者在清单里写死 `source.dir`。
- **模块名要跟文件名对上**：`zilu/csv.so` 找的是 `luaopen_zilu_csv`。
  我们的模块导出的是 `luaopen_zilu_csv`，所以必须装到 `zilu/` 底下 ——
  装错目录就是 "symbol not found"。
- **Windows 上没有 `environ` 这个符号**：CRT 里叫 `_environ`。
  `std.c.environ` 在 Windows 链接不过 —— 改用 C 的 `getenv`。
- **Windows 的 DLL 链接会刷一屏 "undefined symbol: lua_xxx"**：
  那是设计如此（Lua 符号由宿主在加载时提供），LLD 只是提醒一下。
  构建**不会**因此失败，别被吓到。

---

## 常用命令

```bash
zig build                              # 调试版
zig build -Doptimize=ReleaseFast      # 发布版
zig build test                        # 单元测试
LUA51=... LUA53=... LUA54=... LUA55=... bash tests/run.sh  # 功能测试（每种宿主）
./zig-out/bin/zilu pm ls              # 已装的包
./zig-out/bin/zilu pm search csv      # 搜包
./zig-out/bin/zilu pm add --lua54 x   # 只装 5.4 那份 flavor
./zig-out/bin/zilu run script.lua     # .lua 走系统里的普通 Lua
./zig-out/bin/zilu run script.luau    # .luau 走内嵌的 Luau
./zig-out/bin/zilu run --non-sandbox script.luau
STAGE_ONLY=1 bash tools/publish.sh    # 只在本地攒产物（不发）
ALL=1 bash tools/publish.sh           # 全平台发版：交叉编译 → xz → R2 → 索引与清单
```

## 提交

- 提交信息写**为什么**，不写改了什么（diff 自己会说）。
- 不提交 `zig-out/`、`.zig-cache/`、`.stage/`、`crate/target/`。
