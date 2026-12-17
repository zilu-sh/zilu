#!/usr/bin/env bash
# 跑 zilu 各模块的功能测试：每种宿主各来一遍。
#
#   LUA51=... LUA53=... LUA54=... LUA55=... bash tests/run.sh
#
# 没给的宿主就跳过。命令行（zilu run）那一路用内嵌的 Luau，
# 库装在一个临时的 ZILU_HOME 里 —— 不碰用户自己的 ~/.zilu。

set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

scripts=(tests/lua/test_zilu.lua tests/lua/test_modules.luau)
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
    local tmp ok=1
    tmp=$(mktemp -d)
    cp -R "$libdir/zilu" "$tmp/"
    for script in "${scripts[@]}"; do
        cp "$script" "$tmp/"
        if ! (cd "$tmp" && LUA_CPATH="./?.so;./?/init.so" "$bin" "$(basename "$script")"); then
            ok=0
        fi
    done
    if [ "$ok" = 1 ]; then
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
run_lua "Lua 5.3" "${LUA53:-}" "zig-out/lib/lua/5.3"
run_lua "Lua 5.4" "${LUA54:-}" "zig-out/lib/lua/5.4"
run_lua "Lua 5.5" "${LUA55:-}" "zig-out/lib/lua/5.5"

# 命令行：内嵌的 Luau + 机器上的普通 Lua。
# 库装在临时的 ZILU_HOME 里 —— 跟用户自己的 ~/.zilu 无关。
# ZILU_LUAROCKS_TREE 指到一个不存在的目录：宿主会自动注入 luarocks 的树，
# 指着真的树的话，测试可能被别处的包"救"过去。
if [ -x "zig-out/bin/zilu" ]; then
    tmp=$(mktemp -d)
    cp -R zig-out/lib "$tmp/"
    ok=1
    for script in "${scripts[@]}"; do
        if ! ZILU_HOME="$tmp" ZILU_LUAROCKS_TREE="$tmp/no-luarocks" \
            zig-out/bin/zilu run --non-sandbox "$script"; then
            ok=0
        fi
    done
    if [ "$ok" = 1 ]; then
        echo "✓ zilu run（内嵌 Luau + 机器上的 Lua）"
    else
        echo "✗ zilu run（内嵌 Luau + 机器上的 Lua）"
        fail=1
    fi
    rm -rf "$tmp"
else
    echo "· 跳过 zilu run（缺 zig-out/bin/zilu，先 zig build）"
fi

echo
if [ "$fail" = 0 ]; then
    echo "全部通过"
else
    echo "有失败"
fi
exit "$fail"
