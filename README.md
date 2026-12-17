# zilu

> 用 Zig 写的 Lua 库 —— 能力来自 Zig 标准库。

zilu 是一族 **Lua 模块**，用 Zig 实现：宿主是普通 Lua（5.1 / 5.3 / 5.4 / 5.5）或 Luau，
`require("zilu.csv")` 就能用。底层是 Zig 标准库，不拖任何外部 C 库。

```lua
local csv = require("zilu.csv")
local rows = csv.read("data.csv")

local crypto = require("zilu.crypto")
print(crypto.sha256("abc"))
```

`zilu` 同时是 **Lua 生态的包管理器**（luarocks 那套）：装预编译的二进制，
用户不需要编译器。

```
zilu pm ls                 列已装的包
zilu pm add zilu-csv       装包（预编译二进制）
zilu pm rm zilu-csv        卸包
zilu pm search csv         搜包
zilu run script.luau       跑脚本
zilu zig install 0.17.1    下载 Zig 工具链
```

---

## Lua 版本怎么定

**版本是宿主的属性** —— 谁 require 谁就要那份 flavor。所以：

| 场景 | 用哪份 |
|---|---|
| `zilu run script.luau` | 内嵌的 Luau |
| `zilu run script.lua` | 系统里最新版的普通 Lua（装了几版就用几版，库跟着解释器走） |
| `zilu run --lua54 script.lua` | 明确指定 5.4 |
| `zilu run --luajit script.lua` | LuaJIT（它是 5.1 的 API，库用 5.1 那份） |

**Luau 是哪一档？** —— 都不是。查它的头文件：**Lua 5.1 的形状**（`LUA_GLOBALSINDEX`、
`lua_objlen`、`lua_setfenv`）+ **5.3+ 的整数接口**（`lua_pushinteger`、`luaL_checkinteger`）
+ **自己的扩展**（`LUA_TVECTOR`、`luaL_sandbox`、`lua_pushcclosure` 的 debugname）。
所以 Luau 那份产物不能喂 5.1（符号是 C++ 修饰名，5.1 是 C 链接），也不能喂 5.4/5.5（符号集不同）。

`zilu pm add` **默认只装 Luau 那份** —— zilu 自己的宿主就是 Luau。
要别的版本就点名要，要全装就 `--all`：

```bash
zilu pm add zilu-csv              # 默认：只装 luau 那份
zilu pm add --lua54 zilu-csv      # 只装 5.4 那份
zilu pm add --all zilu-csv        # 该平台的全部（5.1 / 5.3 / 5.4 / 5.5 / luau）
zilu pm ls                        # 看每个包装了哪些 flavor
```

重装会先清掉上一轮装的东西 —— 换了 flavor 不留孤儿文件。

跑普通 Lua 脚本时用的是**系统里装好的解释器**（zilu 不在二进制里背好几个解释器）。
沙箱照旧：`io` / `os` / `require` 这些都被抹掉，C 模块的搜索路径也是空的。

---

## 模块

| 模块 | 内容 |
|---|---|
| `zilu.io` | 读文件、写文件、句柄（read/write/close）、判存在 |
| `zilu.json` | 编码、解码 |
| `zilu.csv` | 读、写（引号与逗号按 RFC 4180） |
| `zilu.tsv` | 读、写（制表符分隔） |
| `zilu.yaml` | 一个 YAML 子集：块映射、块序列、标量、流式集合 |
| `zilu.crypto` | SHA256/512、MD5、Blake3、HMAC-SHA256、Ed25519 签名、系统随机数 |
| `zilu.encoding` | base64、十六进制、URL 编码 |
| `zilu.os` | 跑命令、读环境变量、看目录、建目录、改名、stat |
| `zilu.http` | HTTP 客户端：GET/POST、重定向、超时 |
| `zilu.compress` | gzip、zlib、deflate —— 压与解 |
| `zilu.process` | 起子进程：分开收 stdout 与 stderr，拿退出码 |
| `zilu.path` | 路径：join、dirname、basename、extension |

---

## 产物怎么发

预编译的二进制挂在 **`zilu.ljh.sh`**（Cloudflare R2 + Worker）：

```
GET /index.json                                  索引：有哪些模块、哪些平台的产物
GET /zilu/<模块>/<版本>-<系统>-<架构>.tar.xz      产物
GET /zilu/cli/<版本>-<系统>-<架构>.xz             命令行
GET /rockspec/<包名>-<版本>-<平台>-<lua版本>.rockspec  luarocks 的清单
```

一个包里装着这个模块的**所有** Lua 版本（`zilu/lua/5.4/csv.so` 这样），
装的人只取自己那份。压缩用 xz —— 解压是 Zig 自带的 `std.compress.xz`，
用户机器上不必装 xz。

**luarocks 也能装。** 每个库都有 luarocks 的清单，`build.type = "none"` +
`install.lib` 让 luarocks 把预编译的模块直接放进 C 库目录，不重新编译：

```bash
luarocks install https://zilu.ljh.sh/rockspec/zilu-csv-0.2.0-1.macosx-aarch64.lua54.rockspec
```

清单指向的是 `.tar.gz` —— **luarocks 读不了 xz**（它只会 gz / bz2 / zip），
所以同一份内容另存一份 gzip 的。

---

## 为什么一个库顶不了三个宿主

两个硬差异，都是 Lua 自己的历史包袱：

1. **链接方式。** 普通 Lua 的头文件不带 `extern "C"` —— C++ 消费者要自己包一层，
   否则引用到的符号是 C++ 名字修饰的，跟 C 编译出来的 liblua 对不上。
   Luau 的 VM 本来就是 C++ 编的，修饰名才对。
2. **符号集。** 5.1 有 `lua_tonumber`、5.4 把它变成了宏（底层是 `lua_tonumberx`）；
   `lua_getallocf` 是 5.2 才有的；Luau 的类型枚举里还多一个 `LUA_TVECTOR`。

所以有一层薄桥（`src/bridge/lua_bridge.inc`）：同一份桥源码按不同 `lua.h` 编几遍，
Zig 侧只认 `zilu_lua_*` 这一组名字。

产物按宿主分档：

```
lib/lua/5.1/zilu/csv.so
lib/lua/5.3/zilu/csv.so
lib/lua/5.4/zilu/csv.so
lib/lua/5.5/zilu/csv.so
lib/luau/zilu/csv.dylib
```

普通 Lua 的默认 `package.cpath` 含 `./?.so`，所以 `require("zilu.csv")` 直接能找到
`zilu/csv.so` —— **命名约定自带兼容**，不需要额外的加载器。

---

## 宿主的要求

宿主必须**导出自己的 Lua 符号**，否则动态库里的 `lua_*` 找不到主人：

- Linux：`-rdynamic`
- macOS：`-Wl,-export_dynamic`，或把 Lua 做成共享库

这是所有 Lua C 模块的通用要求，不是 zilu 特有的。

---

## 目录

```
registry.json         包注册表（pm 的索引）
src/
  lua_api.zig         手写的 Lua C API 可移植子集
  lua_alloc.zig       Lua 的分配器 → std.mem.Allocator
  bridge/             薄桥：lua_bridge.inc + 每个 flavor 一个 TU
  modules/            每个模块一个文件，导出 luaopen_zilu_<名字>
  cli/                命令行：pm（install/list/search/remove）+ 宿主（内嵌 Luau）
tools/publish.sh      交叉编译 → 打包 → 传 R2 → 生成索引与 luarocks 清单
worker/               分发 Worker（R2 → zilu.ljh.sh）
vendor/lua/           Lua 5.1 头文件（编译基线）
vendor/lua53/         Lua 5.3 头文件
vendor/lua54/         Lua 5.4 头文件
vendor/lua55/         Lua 5.5 头文件
vendor/luau/          内嵌的 Luau 源码
tests/                功能测试（每种宿主跑同一份）
```

---

## 构建与测试

```bash
zig build -Doptimize=ReleaseFast
zig build test

LUA51=... LUA53=... LUA54=... LUA55=... bash tests/run.sh
```

需要 Zig 0.17+（用的是 0.17 的 `std.Io` 接口）。

发版（交叉编译 6 个平台 → xz → R2 → 索引与清单）：

```bash
ALL=1 bash tools/publish.sh          # 全平台
STAGE_ONLY=1 bash tools/publish.sh   # 只在本地攒产物，不上传
```

---

## 体系设计

库怎么拆仓、产物怎么发、pm 怎么跟 luarocks 共存 —— 见
[zilu-sh/mneme 的《zilu 体系设计》](https://github.com/zilu-sh/mneme/wiki/02-架构设计/zilu-体系设计.md)。

## License

MIT
