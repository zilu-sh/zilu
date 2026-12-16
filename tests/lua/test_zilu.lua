-- zilu 的功能测试。三种宿主跑同一份：Lua 5.1、Lua 5.4、Luau（zilu run）。
--
--   LUA51=... LUA54=... bash tests/run.sh
--
-- 模块用 require("zilu.<名字>")：普通 Lua 走 package.loadlib（找 zilu/<名字>.so），
-- Luau 走命令行内建的 require（从聚合表里取）。
--
-- 注意：JSON/YAML 对象的**键序不保证**跨宿主一致（表本身无序，
-- 迭代序跟各自的哈希实现有关）。所以这里比结构，不比字符串。

local io = require("zilu.io")
local json = require("zilu.json")
local csv = require("zilu.csv")
local tsv = require("zilu.tsv")
local yaml = require("zilu.yaml")
local crypto = require("zilu.crypto")
local encoding = require("zilu.encoding")
local os_ = require("zilu.os")

-- ---- io ----
local path = "zilu_test_tmp.txt"
io.write(path, "hello zilu\n")
assert(io.read(path) == "hello zilu\n", "io.read 内容不对")
assert(io.exists(path) == true, "io.exists 应该为真")
assert(io.exists("zilu_test_not_here.txt") == false, "io.exists 应该为假")

-- 句柄
local handle = io.open(path, "r")
assert(handle ~= nil, "io.open 失败")
local line = handle:read("l")
assert(line == "hello zilu", "句柄读第一行: " .. tostring(line))
handle:close()

-- ---- os ----
os_.mkdir("zilu_test_dir")
assert(os_.stat("zilu_test_dir").is_dir == true, "stat 应该认出目录")
assert(type(os_.listdir(".")) == "table", "listdir 应该是表")
assert(os_.getenv("PATH") ~= nil, "PATH 应该有值")
assert(os_.getenv("ZILU_NO_SUCH_VAR_12345") == nil, "不存在的变量应该是 nil")

local run = os_.execute("echo zilu")
assert(run.ok == true, "execute 应该成功")
assert(run.output:find("zilu") ~= nil, "execute 的输出不对")
assert(run.code == 0, "退出码应该是 0")

-- ---- json ----
assert(json.encode({1, 2, 3}) == "[1,2,3]", "数组编码不对")
assert(json.encode("hi") == '"hi"', "字符串编码不对")
assert(json.encode(true) == "true", "布尔编码不对")
assert(json.encode(nil) == "null", "nil 编码不对")

local obj = json.decode(json.encode({ name = "zilu", n = 3 }))
assert(obj.name == "zilu", "对象往返丢了 name")
assert(obj.n == 3, "对象往返丢了 n")

local decoded = json.decode('{"a":[1,2],"b":"x"}')
assert(decoded.a[2] == 2, "嵌套数组不对")
assert(decoded.b == "x", "嵌套字段不对")
assert(json.decode("null") == nil, "null 应该解成 nil")

-- ---- csv ----
local rows = csv.decode('a,b,c\n1,"x,y",3\n')
assert(#rows == 2, "CSV 行数不对")
assert(rows[1][2] == "b", "CSV 表头不对")
assert(rows[2][2] == "x,y", "CSV 引号里的逗号不对")
assert(rows[2][3] == "3", "CSV 单元不对")

local csv_text = csv.encode({ { "a", "b" }, { "1", "x,y" } })
assert(csv_text == 'a,b\n1,"x,y"', "CSV 编码不对: " .. csv_text)

-- ---- tsv ----
local tsv_rows = tsv.decode("a\tb\n1\t2\n")
assert(#tsv_rows == 2, "TSV 行数不对")
assert(tsv_rows[1][2] == "b", "TSV 表头不对")
assert(tsv_rows[2][2] == "2", "TSV 单元不对")

-- ---- yaml ----
local doc = yaml.decode("name: zilu\ncount: 3\nnested:\n  key: value\nlist:\n  - one\n  - two\n")
assert(doc.name == "zilu", "YAML 标量不对")
assert(doc.count == 3, "YAML 数字不对")
assert(doc.nested.key == "value", "YAML 嵌套不对")
assert(#doc.list == 2 and doc.list[2] == "two", "YAML 序列不对")

local yaml_text = yaml.encode({ name = "zilu", count = 3 })
assert(yaml_text:find("name: zilu") ~= nil, "YAML 编码不对: " .. yaml_text)

-- ---- crypto ----
assert(crypto.sha256("abc") ==
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sha256 不对")
assert(crypto.sha256("") ==
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "空串的 sha256 不对")
assert(#crypto.sha512("abc") == 128, "sha512 长度不对")
assert(#crypto.hmac_sha256("key", "abc") == 64, "hmac 长度不对")
assert(crypto.random_bytes(16) ~= crypto.random_bytes(16), "随机数不该相同")

-- ---- encoding ----
assert(encoding.base64_encode("hello") == "aGVsbG8=", "base64 编码不对")
assert(encoding.base64_decode("aGVsbG8=") == "hello", "base64 解码不对")
assert(encoding.hex_encode("hi") == "6869", "hex 编码不对")
assert(encoding.hex_decode("6869") == "hi", "hex 解码不对")
assert(encoding.url_encode("a b&c") == "a%20b%26c", "url 编码不对")
assert(encoding.url_decode("a%20b%26c") == "a b&c", "url 解码不对")

-- 收尾
os_.remove("zilu_test_dir")
os_.remove(path)

print("ALL OK")
