#!/usr/bin/env bash
# 构建矩阵 → 打成包 → 上传到 R2 → 更新索引。
#
#   BUCKET=zilu bash tools/publish.sh                 # 只构建当前平台
#   BUCKET=zilu ALL=1 bash tools/publish.sh          # 全部矩阵
#
# 需要：zig、wrangler（npm i -g wrangler 或 npx wrangler）、R2 桶已建好。
#
# 产物在 R2 上的位置：
#   zilu/<模块>/<lua版本>-<系统>-<架构>.<ext>          动态库
#   zilu/<模块>/zilu-<模块>-<版本>-<系统>-<架构>.zip   给 luarocks 的包
#   index.json                                        索引
#   rockspec/<名字>-<版本>-1.rockspec                 luarocks 的清单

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
    "x86_64-linux linux x86_64"
    "aarch64-linux linux aarch64"
    "x86_64-windows windows x86_64"
    "aarch64-windows windows aarch64"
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
    TARGETS=("$host_target $host_os $host_arch")
fi

modules=(io json csv tsv yaml crypto encoding os)
flavors=(5.1 5.4 luau)

log() { printf '\033[2m%s\033[0m\n' "$*"; }
die() {
    printf '\033[31m%s\033[0m\n' "$*" >&2
    exit 1
}

command -v zig >/dev/null || die "没有 zig"

# wrangler：全局装了用全局的，没装就 npx（第一次会下载）
if command -v wrangler >/dev/null; then
    WRANGLER=(wrangler)
else
    WRANGLER=(npx --yes wrangler@latest)
fi

# 多账号时必须指明 —— zilu.ljh.sh 在个人账号里
export CLOUDFLARE_ACCOUNT_ID=${CLOUDFLARE_ACCOUNT_ID:-d8caf3f6df38f81423fd3ed39534f753}

rm -rf "$STAGE"
mkdir -p "$STAGE"

log "版本 ${VERSION}，桶 ${BUCKET}"

for entry in "${TARGETS[@]}"; do
    read -r target os arch <<<"$entry"
    log "构建 ${target}"

    rm -rf "$root/zig-out"
    zig build -Doptimize=ReleaseFast -Dtarget="$target" || die "构建 ${target} 失败"

    for module in "${modules[@]}"; do
        for flavor in "${flavors[@]}"; do
            if [ "$flavor" = luau ]; then
                src="$root/zig-out/lib/luau/zilu/$module.dylib"
                [ -f "$src" ] || src="$root/zig-out/lib/luau/zilu/$module.so"
                [ -f "$src" ] || src="$root/zig-out/lib/luau/zilu/$module.dll"
            else
                src="$root/zig-out/lib/lua/$flavor/zilu/$module.so"
                [ -f "$src" ] || src="$root/zig-out/lib/lua/$flavor/zilu/$module.dll"
            fi
            [ -f "$src" ] || die "找不到产物 ${src}"

            ext="${src##*.}"
            key="zilu/$module/$flavor-$os-$arch.$ext"
            dst="$STAGE/$key"
            mkdir -p "$(dirname "$dst")"
            cp "$src" "$dst"

            # 给 luarocks 的 zip：里面要是 lib/zilu/<模块>.<ext>
            zip_path="$STAGE/zilu/$module/zilu-$module-$VERSION-$os-$arch.zip"
            mkdir -p "$(dirname "$zip_path")"
            layout="$STAGE/ziplayout/$module/lib/zilu"
            rm -rf "$STAGE/ziplayout/$module"
            mkdir -p "$layout"
            cp "$src" "$layout/$module.$ext"
            (cd "$STAGE/ziplayout/$module" && zip -qr "$zip_path" lib)
        done
    done
done

log "上传产物"
while IFS= read -r file; do
    rel="${file#"$STAGE"/}"
    "${WRANGLER[@]}" r2 object put "$BUCKET/$rel" --file="$file" --remote 2>&1 | tail -1
done < <(find "$STAGE/zilu" -type f -name "*.so" -o -type f -name "*.dylib" -o -type f -name "*.dll" -o -type f -name "*.zip")

log "生成索引"
python3 "$root/tools/gen-index.py" --stage "$STAGE" --version "$VERSION" --out "$STAGE/index.json"

log "上传索引与清单"
"${WRANGLER[@]}" r2 object put "$BUCKET/index.json" --file="$STAGE/index.json" --remote 2>&1 | tail -1
while IFS= read -r file; do
    rel="${file#"$STAGE"/}"
    "${WRANGLER[@]}" r2 object put "$BUCKET/$rel" --file="$file" --remote 2>&1 | tail -1
done < <(find "$STAGE/rockspec" -type f -name "*.rockspec" 2>/dev/null)

log "好了。索引：https://zilu.ljh.sh/index.json"
