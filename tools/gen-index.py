#!/usr/bin/env python3
"""从暂存的产物生成索引与 luarocks 清单。

索引（index.json）是 pm 的唯一入口：
    {
      "version": "0.2.0",
      "modules": [
        {
          "name": "csv",
          "package": "zilu-csv",
          "version": "0.2.0",
          "description": "...",
          "files": [
            {"flavor": "5.4", "os": "macos", "arch": "aarch64", "ext": "so",
             "path": "zilu/csv/0.2.0-macos-aarch64.tar.xz"}
          ]
        }
      ]
    }

一个产物里装着这个模块的所有 Lua 版本，pm 按 (flavor, os, arch) 挑文件，
再从包里取出自己那份。

luarocks 的清单：**一个平台一份**，Lua 版本在清单文件名里。
luarocks 读不了 xz（只会 gz/bz2/zip），所以清单指向同内容的 .tar.gz。
包里的布局是 zilu/lua/<版本>/<模块>.<ext>，
`build.type = "none"` + `install.lib` 让 luarocks 把预编译的模块
直接装进 C 库目录（package.cpath 找得到的地方），不重新编译。
"""
import argparse
import json
import pathlib
import re

# 模块的中文说明 —— 从仓里的注册表拿
REGISTRY = pathlib.Path(__file__).resolve().parent.parent / "registry.json"

# zilu/<模块>/<版本>-<系统>-<架构>.tar.xz
KEY_RE = re.compile(
    r"^zilu/(?P<module>[a-z0-9_-]+)/"
    r"(?P<version>[0-9.]+)-(?P<os>[a-z]+)-(?P<arch>[a-z0-9_]+)\.tar\.xz$"
)

# 产物里装着哪些 Lua 版本
FLAVORS = ("5.1", "5.3", "5.4", "5.5", "luau")

# luarocks 认的平台名 —— 我们这边的 os 名跟它的不一样
LUAROCKS_PLATFORM = {
    "macos": "macosx",
    "linux": "linux",
    "windows": "windows",
}


def module_ext(os_name: str, flavor: str) -> str:
    """动态库的扩展名。普通 Lua 一律 .so（Lua 的 cpath 默认就是 ?.so）。"""
    if os_name == "windows":
        return "dll"
    if flavor == "luau" and os_name == "macos":
        return "dylib"
    return "so"


def main() -> int:
    parser = argparse.ArgumentParser(description="生成 zilu 的索引与 luarocks 清单")
    parser.add_argument("--stage", required=True, help="暂存目录")
    parser.add_argument("--version", required=True)
    parser.add_argument("--out", required=True, help="index.json 写到哪里")
    args = parser.parse_args()

    stage = pathlib.Path(args.stage)

    descriptions = {}
    if REGISTRY.exists():
        data = json.loads(REGISTRY.read_text(encoding="utf-8"))
        for package in data.get("packages", []):
            name = package["name"].removeprefix("zilu-")
            descriptions[name] = {
                "package": package["name"],
                "description": package.get("description", ""),
            }

    modules: dict[str, dict] = {}
    for path in sorted(stage.rglob("*")):
        if not path.is_file():
            continue
        rel = path.relative_to(stage).as_posix()
        match = KEY_RE.match(rel)
        if not match:
            continue

        module = match.group("module")
        os_name = match.group("os")
        arch = match.group("arch")

        entry = modules.setdefault(module, {
            "name": module,
            "package": descriptions.get(module, {}).get("package", f"zilu-{module}"),
            "version": args.version,
            "description": descriptions.get(module, {}).get("description", ""),
            "files": [],
        })

        for flavor in FLAVORS:
            entry["files"].append({
                "flavor": flavor,
                "os": os_name,
                "arch": arch,
                "ext": module_ext(os_name, flavor),
                "path": rel,
            })

    index = {
        "version": args.version,
        "modules": [modules[name] for name in sorted(modules)],
    }

    out = pathlib.Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(index, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"索引：{out}（{len(index['modules'])} 个模块）")

    rockspec_dir = stage / "rockspec"
    rockspec_dir.mkdir(parents=True, exist_ok=True)

    count = 0
    for module, entry in modules.items():
        # 按平台分组：一份清单对应一个平台
        by_platform: dict[tuple[str, str], list[dict]] = {}
        for file in entry["files"]:
            by_platform.setdefault((file["os"], file["arch"]), []).append(file)

        for (os_name, arch), files in sorted(by_platform.items()):
            platform = LUAROCKS_PLATFORM.get(os_name, os_name)
            tar_key = f"zilu/{module}/{args.version}-{os_name}-{arch}.tar.gz"

            # 每个 Lua 版本一份清单 —— luarocks 的清单里没法按 Lua 版本分流。
            # 平台与 Lua 版本放在**目录**里：luarocks 要求清单的文件名
            # 正好是 <包名>-<版本>.rockspec，多一个后缀就报
            # "Inconsistency between rockspec filename and its contents"。
            for flavor in FLAVORS:
                if flavor == "luau":
                    continue  # luarocks 不管 Luau
                ext = module_ext(os_name, flavor)

                rockspec = f"""package = "{entry['package']}"
version = "{args.version}-1"
source = {{
   url = "https://zilu.ljh.sh/{tar_key}",
   dir = "zilu",
}}
description = {{
   summary = "{entry['description']}",
   license = "MIT",
   homepage = "https://github.com/zilu-sh/zilu",
}}
dependencies = {{
   "lua >= 5.1",
}}
supported_platforms = {{
   "{platform}",
}}
build = {{
   type = "none",
   install = {{
      lib = {{
         ["zilu.{module}"] = "lua/{flavor}/{module}.{ext}",
      }},
   }},
}}
"""
                out_dir = rockspec_dir / f"{os_name}-{arch}" / flavor
                out_dir.mkdir(parents=True, exist_ok=True)
                name = f"{entry['package']}-{args.version}-1.rockspec"
                (out_dir / name).write_text(rockspec, encoding="utf-8")
                count += 1

    print(f"清单：{count} 份")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
