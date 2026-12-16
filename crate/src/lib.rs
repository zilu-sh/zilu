//! # zilu
//!
//! **zilu = zig + lua** —— 用 Zig 写的 Lua 库。
//!
//! 一个 Lua 模块：宿主是普通 Lua（5.1 / 5.4）或 Luau，
//! `require("zilu")` 拿到一张表，底下是 `zilu.fs`、`zilu.json` 这些能力。
//! 底层是 Zig 标准库，不拖任何外部 C 库。
//!
//! ```lua
//! local zilu = require("zilu")
//! zilu.fs.write_file("out.txt", "hi\n")
//! local text = zilu.fs.read_file("out.txt")
//! local obj = zilu.json.decode('{"a":[1,2]}')
//! ```
//!
//! ## 这个 crate 是什么
//!
//! crates.io 上的**占位** —— zilu 本体是 Zig 工程，不是 Rust 库：
//!
//! - 源码：<https://github.com/zilu-sh/zilu>
//! - 沉淀与设计：<https://github.com/zilu-sh/mneme>
//!
//! crates.io 的包名**要发出一个版本才算占住**，空仓不占位。
//! 所以这里发一个最小版本，把 `zilu` 这个名字占住，内容指向真正的工程。

/// zilu 的版本号，与 Zig 工程保持一致。
pub const VERSION: &str = "0.2.0";
