-- 新模块的功能测试
--
-- 每个模块单独 require：普通 Lua 走 package.loadlib（zulu/<名字>.so），
-- Luau 走命令行内建的 require（从聚合表里取）。两种宿主都能跑这一份。
local compress = require("zilu.compress")
local process = require("zilu.process")
local path = require("zilu.path")
local http = require("zilu.http")

-- compress
local packed = compress.gzip("hello hello hello")
assert(compress.gunzip(packed) == "hello hello hello", "gzip 往返不对")
local z = compress.zlib("zlib data")
assert(compress.unzlib(z) == "zlib data", "zlib 往返不对")
print("compress: gzip", #packed, "字节；zlib", #z, "字节")

-- path
assert(path.join("a", "b", "c.txt") == "a/b/c.txt", "join 不对")
assert(path.dirname("a/b/c.txt") == "a/b", "dirname 不对")
assert(path.basename("a/b/c.txt") == "c.txt", "basename 不对")
assert(path.extension("a/b/c.txt") == ".txt", "extension 不对")
print("path: join/dirname/basename/extension 都对")

-- process
local r = process.run({ "echo", "hello" })
assert(r.ok, "process 失败: " .. tostring(r.error))
assert(r.output == "hello\n", "process 输出不对: " .. string.format("%q", r.output))
local r2 = process.run({ "sh", "-c", "echo oops >&2; exit 3" })
assert(r2.ok == false and r2.code == 3, "process 的退出码不对")
assert(r2.error:find("oops") ~= nil, "process 的 stderr 不对")
print("process: 分开收 stdout/stderr、退出码都对")

-- http
local res = http.get("https://example.com")
assert(res.status == 200, "http 状态码不对: " .. tostring(res.status))
assert(#res.body > 100, "http 正文太短")
print("http:", res.status, #res.body, "字节")

print("NEW MODULES OK")
