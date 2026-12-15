//! # zilu
//!
//! **zilu = zig + lua** —— Zig 写宿主，内嵌 Luau 引擎，系统能力通过 `zilu.*` 插件暴露。
//! 默认跑在没有系统能力的沙箱里：不开 `os`/`debug`，不加载任何插件，
//! `require("zilu.*")` 直接报错并提示用 `--non-sandbox` 解锁。
//!
//! ## 这个 crate 是什么
//!
//! crates.io 上的**占位** —— zilu 本体是 Zig 工程，不是 Rust 库：
//!
//! - 源码与发行版：<https://github.com/zilu-sh/zilu>
//! - 沉淀与设计：<https://github.com/zilu-sh/mneme>
//!
//! crates.io 的包名**要发出一个版本才算占住**，空仓不占位。
//! 所以这里发一个最小版本，把 `zilu` 这个名字占住，内容指向真正的工程。
//!
//! 要可执行文件，去 <https://github.com/zilu-sh/zilu/releases>。

/// zilu 的版本号，与 Zig 工程保持一致。
pub const VERSION: &str = "0.1.0";
