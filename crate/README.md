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
