# zilu

> Zig + Luau —— 沙箱里的 Luau，能力来自 Zig 标准库。

zilu 是一个单文件可执行程序：内嵌 Luau 虚拟机，默认跑在**没有系统能力**的沙箱里；
需要文件、网络、进程这些能力时，通过 `--non-sandbox` 解锁已安装的 `zilu.*` 插件。

```
zilu run [--non-sandbox] <file.luau>   跑一个 Luau 脚本
zilu install <dir>                     编译并安装一个插件
zilu zig install <version>             下载一个 Zig 工具链
zilu zig use <version>                 切换当前工具链
zilu zig list                          列出已装的工具链
```

## 为什么要这么设计

Zig 的标准库已经把 HTTP/TLS、JSON、压缩、进程、加密这些系统级能力做完了，
而且不拖任何外部 C 库。zilu 的做法是：**宿主用 Zig 写，能力用插件暴露**。

- 宿主只有一个文件：Luau 引擎 + CLI，ReleaseFast 下 2.7 MB
- 插件是动态库，用 Zig 编译，导出 `zilu_plugin_init` 一个符号
- 宿主与插件之间是一张 C 函数指针表（`include/zilu_api_v1.h`），插件看不到 `lua_State`

沙箱不是靠进程隔离，而是靠**不给能力**：默认不开 `os`/`debug`，不加载任何插件，
`require("zilu.*")` 直接报错并告诉你怎么解锁。

## 目录

```
include/          对外的 ABI：zilu_api_v1.h（C 插件）与 zilu_api_types.zig（Zig 插件）
src/              宿主：CLI、插件加载、zilu 子命令
plugins/zilu.fs/  第一个插件示例：把 std.fs 暴露给 Luau
vendor/luau/      内嵌的 Luau 源码（Common / Ast / Bytecode / Compiler / VM）
```

## 构建

```bash
zig build -Doptimize=ReleaseFast
./zig-out/bin/zilu run script.luau
```

需要 Zig 0.17+（用的是 0.17 的 `std.Io` 接口）。

## crates.io 上的名字

`zilu` 这个名字在 crates.io 上被本工程占着 —— crate 只发一个最小版本，
内容指向这里。crates.io 的包名要发出一个版本才算占住，空仓不占位。

```bash
cd crate && cargo publish
```

## 写一个插件

插件目录长这样：

```
my_ext/
├── zilu.toml          name = "zilu.hello"
└── src/main.zig
```

```zig
const api = @import("zilu_api");

fn hello(state: *api.State, ud: ?*anyopaque) callconv(.c) c_int {
    api.ret_string(state, "hi", 2);
    return 0;
}

const funcs = [_]api.Func{.{ .name = "hello", .func = hello }};
const module = api.Module{ .name = "zilu.hello", .funcs = &funcs };

export fn zilu_plugin_init(a: *const api.Api, out: *?*const api.Module) callconv(.c) c_int {
    out.* = &module;
    return 0;
}
```

```bash
zilu install ./my_ext
zilu run --non-sandbox script.luau   # 里 require("zilu.hello")
```
