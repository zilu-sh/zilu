#!/usr/bin/env bash
# 跑 zilu 各模块的功能测试：三种宿主各来一遍。
#
#   LUA51=/path/to/lua5.1 LUA54=/path/to/lua5.4 bash tests/run.sh
#
# 没给的宿主就跳过。Luau 那一路用 zilu 命令行（它内嵌 Luau 并预载了模块）。

set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

script="tests/lua/test_zilu.lua"
fail=0

run_lua() {
    local name=$1 bin=$2 libdir=$3
    if [ -z "$bin" ] || [ ! -x "$bin" ]; then
        echo "· 跳过 $name（没给 $name 的路径）"
        return
    fi
    if [ ! -d "$libdir" ]; then
        echo "· 跳过 $name（缺 $libdir，先 zig build）"
        return
    fi
    local tmp
    tmp=$(mktemp -d)
    cp -R "$libdir/zilu" "$tmp/"
    cp "$script" "$tmp/"
    if (cd "$tmp" && LUA_CPATH="./?.so;./?/init.so" "$bin" test_zilu.lua); then
        echo "✓ $name"
    else
        echo "✗ $name"
        fail=1
    fi
    rm -rf "$tmp"
}

echo "zilu 模块测试"
echo

run_lua "Lua 5.1" "${LUA51:-}" "zig-out/lib/lua/5.1"
run_lua "Lua 5.4" "${LUA54:-}" "zig-out/lib/lua/5.4"

# Luau：走命令行（模块已经链进宿主）
if [ -x "zig-out/bin/zilu" ]; then
    if zig-out/bin/zilu run --non-sandbox "$script"; then
        echo "✓ Luau"
    else
        echo "✗ Luau"
        fail=1
    fi
else
    echo "· 跳过 Luau（缺 zig-out/bin/zilu，先 zig build）"
fi

echo
if [ "$fail" = 0 ]; then
    echo "全部通过"
else
    echo "有失败"
fi
exit "$fail"
