-- zilu 的功能测试。三种宿主跑同一份：Lua 5.1、Lua 5.4、Luau（zilu run）。
--
--   LUA51=... LUA54=... bash tests/run.sh
--
-- 注意：JSON 对象的键序**不保证**跨宿主一致（Lua 表本身无序，
-- 迭代序跟各自的哈希实现有关）。所以这里比结构，不比字符串。

local zilu = require("zilu")
local fs, json = zilu.fs, zilu.json

assert(type(zilu) == "table", "zilu 应该是表")
assert(type(fs) == "table" and type(json) == "table", "子模块缺失")

-- ---- fs ----
local path = "zilu_test_tmp.txt"
fs.write_file(path, "hello zilu\n")
assert(fs.read_file(path) == "hello zilu\n", "read_file 内容不对")
assert(fs.exists(path) == true, "exists 应该为真")
assert(fs.exists("zilu_test_not_here.txt") == false, "exists 应该为假")

local names = fs.list_dir(".")
assert(#names > 0, "list_dir 应该有东西")

fs.mkdir("zilu_test_dir")
assert(fs.exists("zilu_test_dir") == true, "mkdir 之后应该存在")
fs.remove(path)

-- ---- json ----
assert(json.encode({1, 2, 3}) == "[1,2,3]", "数组编码不对")
assert(json.encode("hi") == '"hi"', "字符串编码不对")
assert(json.encode(true) == "true", "布尔编码不对")
assert(json.encode(nil) == "null", "nil 编码不对")

local obj = json.encode({ name = "zilu", n = 3 })
local back = json.decode(obj)
assert(back.name == "zilu", "对象往返丢了 name")
assert(back.n == 3, "对象往返丢了 n")

local decoded = json.decode('{"a":[1,2],"b":"x"}')
assert(decoded.a[2] == 2, "嵌套数组不对")
assert(decoded.b == "x", "嵌套字段不对")
assert(json.decode("null") == nil, "null 应该解成 nil")

print("ALL OK (" .. (zilu.version or "lua") .. ")")
