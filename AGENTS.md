---
name: zilu
description: zilu —— Zig + Luau 运行时。用 Zig 写宿主，Luau 做脚本语言，系统能力通过 zilu.* 插件暴露；默认沙箱。
metadata:
  related: "zilu-sh/mneme"
---

# AGENTS.md —— zilu 代码库约定

> 人类可读版本 → [README.md](./README.md)

这是 zilu 运行时的代码仓库。**沉淀与讨论在 [zilu-sh/mneme](https://github.com/zilu-sh/mneme)**，
本仓库只放代码。

## 三条硬约束

**一、宿主是 Zig，插件是动态库。**
宿主与插件之间只有一张 C 函数指针表（`include/zilu_api_v1.h`）。
插件拿不到 `lua_State`，只能通过 `zilu_api_v1` 里的函数读写世界。
新增宿主能力 = 新增一个插件，不是往宿主里塞 API。

**二、ABI 只有一份事实来源，但有两份写法。**
`include/zilu_api_v1.h`（C）与 `include/zilu_api_types.zig`（Zig）描述同一个 ABI。
改一处必须改另一处 —— `src/tests.zig` 里的布局比对会抓住漏改的那次。

**三、沙箱靠"不给能力"，不是靠拦截。**
默认不开 `os`/`debug`，不加载插件，`require("zilu.*")` 直接报错并提示 `--non-sandbox`。
新增能力时，先想清楚它属于沙箱内还是沙箱外。

## 版本

- Zig **0.17+**。0.17 引入了 `std.Io`，`std.fs` 只剩废弃的壳。
  本机工具链：0.17.1（`zilu zig install 0.17.1` 会装到 `~/.zilu/toolchains/`）。
- Luau **0.750**，源码内嵌在 `vendor/luau/`，只用 Common / Ast / Bytecode / Compiler / VM 五块。

## 目录

```
include/          ABI 定义（C 与 Zig 两份）
src/              宿主
  main.zig          CLI 分发、输出缓冲
  abi.zig          宿主侧调 C++ 实现的 extern 声明
  luau_shim.cpp    Luau C++ API → C 接口；插件 trampoline；require
  plugin.zig        插件发现与加载（std.DynLib）
  cmd_*.zig         run / install / zig 子命令
  abi_check.c       导出 C 侧 ABI 布局，供 Zig 侧比对
plugins/zilu.fs/  插件示例
vendor/luau/      内嵌 Luau 源码
```

## 约定

- **Luau 源码清单显式列在 `build.zig` 里**，不用 glob：编了哪些上游文件要可审计。
- **C++ 例外要开**：Luau VM 用 C++ 异常抛错，编译参数带 `-fexceptions`，且 `link_libcpp = true`。
- **插件报错不用异常**：`ret_error` 只记消息，等插件栈帧退出后宿主才向 Luau 抛错 ——
  异常不能穿过 Zig 写的插件帧（Zig 不支持 unwind）。
- **`std.Io.File.Writer` 不能按值复制**：它的 `Io.Writer` 靠 `@fieldParentPtr` 找回自己，
  复制后写入会落到失效的栈上。要复制就复制指针。
- **退出前要 flush**：`std.process.exit` 不跑 `defer`，缓冲里的输出会丢。

## 常用命令

```bash
zig build                              # 调试版
zig build -Doptimize=ReleaseFast      # 发布版
zig build test                        # 单元测试
./zig-out/bin/zilu run script.luau    # 沙箱里跑
./zig-out/bin/zilu run --non-sandbox script.luau
./zig-out/bin/zilu install plugins/zilu.fs
```

## 提交

- 提交信息写**为什么**，不写改了什么（diff 自己会说）。
- 不提交 `zig-out/`、`.zig-cache/`。
