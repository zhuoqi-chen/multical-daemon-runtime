#!/usr/bin/env python3
"""Update the three CLI version arguments from their official stable releases."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import stat
import sys
import tempfile
import urllib.error
import urllib.request


SOURCES = {
    "MULTICA_VERSION": (
        "https://api.github.com/repos/multica-ai/multica/releases/latest",
        "tag_name",
    ),
    "CODEX_VERSION": ("https://registry.npmjs.org/@openai/codex/latest", "version"),
    "PLAYWRIGHT_CLI_VERSION": (
        "https://registry.npmjs.org/@playwright/cli/latest",
        "version",
    ),
}


def latest_version(name):
    url, field = SOURCES[name]
    request = urllib.request.Request(
        url,
        headers={
            "User-Agent": "multica-runtime-version-updater",
            "Cache-Control": "no-cache",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            release = json.load(response)
        version = release[field]
        if name == "MULTICA_VERSION" and isinstance(version, str):
            version = version.removeprefix("v")
        if (
            not isinstance(version, str)
            or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version)
            or release.get("prerelease")
            or release.get("draft")
        ):
            raise ValueError(f"不是稳定版本：{version!r}")
        return version
    except (OSError, ValueError, KeyError, TypeError, urllib.error.URLError) as error:
        raise ValueError(f"{name} 查询失败（{url}）：{error}") from error


def main():
    parser = argparse.ArgumentParser(description="更新 Dockerfile 中三个 CLI 的最新稳定版本")
    parser.add_argument("--dry-run", action="store_true", help="仅预览，不修改文件")
    parser.add_argument(
        "--dockerfile",
        type=Path,
        default=Path(__file__).resolve().parent.parent / "Dockerfile",
        help="Dockerfile 路径（默认为项目根目录下的 Dockerfile）",
    )
    args = parser.parse_args()
    dockerfile = args.dockerfile.resolve()
    original = dockerfile.read_bytes().decode("utf-8")
    patterns = {}
    for name in SOURCES:
        pattern = re.compile(
            rf"^([ \t]*ARG[ \t]+{name}=)([^\s#]+)([ \t]*(?:#[^\r\n]*)?\r?)$",
            re.MULTILINE,
        )
        if len(pattern.findall(original)) != 1:
            raise ValueError(f"{dockerfile} 必须且只能包含一条 ARG {name}=...")
        patterns[name] = pattern

    # Resolve every version before changing the file; a failed query writes nothing.
    with ThreadPoolExecutor(max_workers=len(SOURCES)) as pool:
        versions = dict(zip(SOURCES, pool.map(latest_version, SOURCES)))

    updated = original
    for name, version in versions.items():
        current = patterns[name].search(original).group(2)
        print(f"{name}: {current} -> {version}"
              + ("（已是最新）" if current == version else ""))
        updated = patterns[name].sub(
            lambda match: match.group(1) + version + match.group(3), updated
        )

    if args.dry_run:
        print("预览完成，未修改文件。")
    elif updated == original:
        print("全部已是最新稳定版，无需修改。")
    else:
        # Replace atomically and preserve file permissions.
        temporary = None
        try:
            with tempfile.NamedTemporaryFile(dir=dockerfile.parent, delete=False) as file:
                temporary = Path(file.name)
                file.write(updated.encode("utf-8"))
                os.fchmod(file.fileno(), stat.S_IMODE(dockerfile.stat().st_mode))
            os.replace(temporary, dockerfile)
        finally:
            if temporary is not None:
                temporary.unlink(missing_ok=True)
        print(f"已更新 {dockerfile}")
        print("重建并启用新版本：docker compose up -d --build")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError) as error:
        print(f"错误：{error}", file=sys.stderr)
        sys.exit(1)
