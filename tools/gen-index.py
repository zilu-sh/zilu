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
            {"flavor": "5.4", "os": "macos", "arch": "aarch64",
             "path": "zilu/csv/5.4-macos-aarch64.so"}
          ]
        }
      ]
    }

pm 按当前平台从 files 里挑；luarocks 的清单指向 zip。
"""
import argparse
import json
import pathlib
import re

# 模块的中文说明 —— 从仓里的注册表拿
REGISTRY = pathlib.Path(__file__).resolve().parent.parent / "registry.json"

KEY_RE = re.compile(r"^zilu/(?P<module>[a-z0-9_-]+)/(?P<flavor>[\d.]+|luau)-(?P<os>[a-z]+)-(?P<arch>[a-z0-9_]+)\.(?P<ext>[a-z]+)$")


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
        entry = modules.setdefault(module, {
            "name": module,
            "package": descriptions.get(module, {}).get("package", f"zilu-{module}"),
            "version": args.version,
            "description": descriptions.get(module, {}).get("description", ""),
            "files": [],
        })
        entry["files"].append({
            "flavor": match.group("flavor"),
            "os": match.group("os"),
            "arch": match.group("arch"),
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

    # luarocks 的清单：每个模块一份，指向该平台的 zip
    rockspec_dir = stage / "rockspec"
    rockspec_dir.mkdir(parents=True, exist_ok=True)

    for module, entry in modules.items():
        for arch_dir in {f["os"] + "-" + f["arch"] for f in entry["files"]}:
            os_name, arch = arch_dir.split("-", 1)
            zip_key = f"zilu/{module}/zilu-{module}-{args.version}-{os_name}-{arch}.zip"
            if not (stage / zip_key).exists():
                continue
            rockspec = f"""package = "{entry['package']}"
version = "{args.version}-1"
source = {{
   url = "https://zilu.ljh.sh/{zip_key}",
}}
description = {{
   summary = "{entry['description']}",
   license = "MIT",
}}
dependencies = {{
   "lua >= 5.1",
}}
build = {{
   type = "builtin",
   modules = {{
      ["zilu.{module}"] = "lib/zilu/{module}.so",
   }},
}}
"""
            (rockspec_dir / f"{entry['package']}-{args.version}-1.rockspec").write_text(rockspec, encoding="utf-8")

    print(f"清单：{len(list(rockspec_dir.glob('*.rockspec')))} 份")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
