# zilu

> **zilu = zig + lua** —— Zig 写宿主，内嵌 Luau 引擎，系统能力通过 `zilu.*` 插件暴露。

```
zilu run [--non-sandbox] <file.luau>   跑一个 Luau 脚本
zilu install <dir>                     编译并安装一个插件
zilu zig install <version>             下载一个 Zig 工具链
```

默认跑在**没有系统能力**的沙箱里：不开 `os`/`debug`，不加载插件，`require("zilu.*")`
直接报错并告诉你怎么解锁。ReleaseFast 下单文件 2.7 MB。

## 这个 crate 是什么

crates.io 上的**占位** —— zilu 本体是 Zig 工程，不是 Rust 库：

| 要什么 | 去哪 |
|---|---|
| 源码、可执行文件 | <https://github.com/zilu-sh/zilu> |
| 沉淀与设计 | <https://github.com/zilu-sh/mneme> |

crates.io 的包名要发出一个版本才算占住，空仓不占位 —— 这里发一个最小版本把
`zilu` 这个名字占住，内容指向真正的工程。

## License

MIT
