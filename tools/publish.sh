#!/usr/bin/env bash
# 构建矩阵 → 打成包 → 上传到 R2 → 更新索引。
#
#   BUCKET=zilu bash tools/publish.sh                 # 只构建当前平台
#   BUCKET=zilu ALL=1 bash tools/publish.sh          # 全部矩阵
#
# 需要：zig、xz、wrangler（npm i -g wrangler 或 npx wrangler）、R2 桶已建好。
#
# 产物在 R2 上的位置：
#   zilu/<模块>/<版本>-<系统>-<架构>.tar.xz                    模块（zilu pm 用）
#   zilu/<模块>/<版本>-<系统>-<架构>.tar.gz                    同一份的 gzip 版（luarocks 用）
#   zilu/cli/<版本>-<系统>-<架构>[.exe].xz                     命令行
#   index.json                                                  索引
#   rockspec/<系统>-<架构>/<lua版本>/<包名>-<版本>-1.rockspec   luarocks 的清单
#
# 为什么是 tar.xz：
#   - xz：用户要的。同样的字节数，比 zip 小得多。
#   - tar：luarocks 的 source 要能解开；里面的路径还得是它认得的布局。

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

BUCKET=${BUCKET:-zilu}
# 版本号的正本在 crate/Cargo.toml —— crates.io 上那个 crate 跟产物一起发版
VERSION=${VERSION:-$(sed -n 's/^version = "\(.*\)"$/\1/p' "$root/crate/Cargo.toml" | head -1)}
[ -n "$VERSION" ] || VERSION=0.0.0
STAGE="$root/.stage"

# 目标：<zig 目标> <os> <arch>
TARGETS=(
    "aarch64-macos macos aarch64"
    "x86_64-macos macos x86_64"
    "x86_64-linux-gnu linux x86_64"
    "aarch64-linux-gnu linux aarch64"
    "x86_64-windows-gnu windows x86_64"
    "aarch64-windows-gnu windows aarch64"
)
if [ -z "${ALL:-}" ]; then
    # 只做当前平台的
    host_os=$(uname -s | tr '[:upper:]' '[:lower:]')
    case "$host_os" in
        darwin) host_os=macos ;;
        linux) host_os=linux ;;
    esac
    host_arch=$(uname -m)
    case "$host_arch" in
        arm64 | aarch64) host_arch=aarch64 ;;
        x86_64 | amd64) host_arch=x86_64 ;;
    esac
    host_target="$host_arch-$host_os"
    case "$host_target" in
        x86_64-windows) host_target="x86_64-windows-gnu" ;;
        aarch64-windows) host_target="aarch64-windows-gnu" ;;
    esac
    TARGETS=("$host_target $host_os $host_arch")
fi

modules=(io json csv tsv yaml crypto encoding os http compress process path)
flavors=(5.1 5.3 5.4 5.5 luau)

log() { printf '\033[2m%s\033[0m\n' "$*"; }
die() {
    printf '\033[31m%s\033[0m\n' "$*" >&2
    exit 1
}

command -v zig >/dev/null || die "没有 zig"
command -v xz >/dev/null || die "没有 xz"

# wrangler：全局装了用全局的，没装就 npx（第一次会下载）
if command -v wrangler >/dev/null; then
    WRANGLER=(wrangler)
else
    WRANGLER=(npx --yes wrangler@latest)
fi

# 多账号时必须指明 —— zilu.ljh.sh 在个人账号里
export CLOUDFLARE_ACCOUNT_ID=${CLOUDFLARE_ACCOUNT_ID:-d8caf3f6df38f81423fd3ed39534f753}

# UPLOAD_ONLY=1：产物已经在暂存目录里了，只上传，不再构建。
if [ -z "${UPLOAD_ONLY:-}" ]; then
    rm -rf "$STAGE"
    mkdir -p "$STAGE"
else
    [ -d "$STAGE" ] || die "暂存目录不在：${STAGE}"
fi

log "版本 ${VERSION}，桶 ${BUCKET}，${#TARGETS[@]} 个平台 × ${#flavors[@]} 个 Lua 版本 × ${#modules[@]} 个模块"

for entry in "${TARGETS[@]}"; do
    [ -z "${UPLOAD_ONLY:-}" ] || break

    read -r target os arch <<<"$entry"
    log "构建 ${target}"

    rm -rf "$root/zig-out"
    zig build -Doptimize=ReleaseFast -Dtarget="$target" || die "构建 ${target} 失败"

    for module in "${modules[@]}"; do
        # 一个包装着这个模块的所有 Lua 版本 —— 装的人只取自己那份。
        # 布局跟装完的样子一样：
        #   zilu/lua/5.4/csv.so
        #   zilu/luau/csv.dylib
        layout="$STAGE/ziplayout"
        rm -rf "$layout"
        mkdir -p "$layout/zilu/lua" "$layout/zilu/luau"

        for flavor in "${flavors[@]}"; do
            if [ "$flavor" = luau ]; then
                dir="$root/zig-out/lib/luau/zilu"
            else
                dir="$root/zig-out/lib/lua/$flavor/zilu"
            fi

            src=""
            for ext in so dll dylib; do
                if [ -f "$dir/$module.$ext" ]; then
                    src="$dir/$module.$ext"
                    break
                fi
            done
            [ -n "$src" ] || die "找不到产物 ${dir}/${module}.*"

            ext="${src##*.}"
            if [ "$flavor" = luau ]; then
                mkdir -p "$layout/zilu/luau"
                cp "$src" "$layout/zilu/luau/$module.$ext"
            else
                mkdir -p "$layout/zilu/lua/$flavor"
                cp "$src" "$layout/zilu/lua/$flavor/$module.$ext"
            fi
        done

        # 两份：xz 给 zilu pm（用户要的格式），gz 给 luarocks
        # （luarocks 只会解开 gz/bz2/zip，读不了 xz）
        #
        # COPYFILE_DISABLE=1：macOS 的 tar 默认会把扩展属性存成 ._xxx 的
        # AppleDouble 条目（在 Linux/Windows 上解出来就是一堆垃圾文件）。
        key="zilu/$module/$VERSION-$os-$arch"
        mkdir -p "$(dirname "$STAGE/$key")"
        (cd "$layout" && COPYFILE_DISABLE=1 tar -cf - zilu | xz -9 -T0 >"$STAGE/$key.tar.xz")
        (cd "$layout" && COPYFILE_DISABLE=1 tar -cf - zilu | gzip -9 >"$STAGE/$key.tar.gz")
        rm -rf "$layout"
    done

    # 命令行本身：给还没装 zilu 的人一个下载的地方
    cli="$root/zig-out/bin/zilu"
    [ -f "$cli" ] || cli="$root/zig-out/bin/zilu.exe"
    if [ -f "$cli" ]; then
        exe=""
        [ "$os" = windows ] && exe=".exe"
        cli_key="zilu/cli/$VERSION-$os-$arch$exe.xz"
        mkdir -p "$(dirname "$STAGE/$cli_key")"
        xz -9 -T0 -c "$cli" >"$STAGE/$cli_key"
    fi
done

log "生成索引与 luarocks 清单"
python3 "$root/tools/gen-index.py" --stage "$STAGE" --version "$VERSION" --out "$STAGE/index.json"

# 上传的小工具：把暂存目录里的相对路径算好，交给 wrangler。
# WRANGLER 是数组（可能是 "npx --yes wrangler@latest"）——
# 这里要拆成一个个参数，不能当成一个命令名。
#
# 并发上传会偶发失败（wrangler 每个都是独立进程），所以重试几次。
cat >"$STAGE/_upload.sh" <<EOF
#!/usr/bin/env bash
set -uo pipefail
file="\$1"
rel="\${file#"$STAGE"/}"
for attempt in 1 2 3 4; do
    if ${WRANGLER[*]} r2 object put "$BUCKET/\$rel" --file="\$file" --remote >/dev/null 2>&1; then
        exit 0
    fi
    sleep \$((attempt * 3))
done
echo "上传失败: \$rel" >&2
exit 1
EOF
chmod +x "$STAGE/_upload.sh"

# 只在本地攒产物，不上传 —— 本地试 pm 用
if [ -n "${STAGE_ONLY:-}" ]; then
    log "只暂存，不上传。产物在 ${STAGE}"
    exit 0
fi

log "上传产物"
find "$STAGE" -type f \( -name "*.tar.xz" -o -name "*.tar.gz" -o -path "$STAGE/zilu/cli/*" \) -print0 |
    xargs -0 -P 3 -n 1 "$STAGE/_upload.sh"

log "上传索引与清单"
"${WRANGLER[@]}" r2 object put "$BUCKET/index.json" --file="$STAGE/index.json" --remote 2>&1 | tail -1
if [ -d "$STAGE/rockspec" ]; then
    find "$STAGE/rockspec" -type f -name "*.rockspec" -print0 |
        xargs -0 -P 3 -n 1 "$STAGE/_upload.sh"
fi

log "好了。索引：https://zilu.ljh.sh/index.json"
