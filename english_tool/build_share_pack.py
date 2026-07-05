#!/usr/bin/env python3
# -*- coding: utf-8 -*-

import shutil
import stat
import sys
from pathlib import Path


def die(msg: str, code: int = 1):
    print(f"ERROR: {msg}", file=sys.stderr)
    sys.exit(code)


def copy_tree(src: Path, dst: Path):
    if not src.exists():
        die(f"Missing: {src}")
    if dst.exists():
        shutil.rmtree(dst)
    shutil.copytree(src, dst)


def copy_dir_if_exists(src: Path, dst: Path):
    if src.exists():
        if dst.exists():
            shutil.rmtree(dst)
        shutil.copytree(src, dst)


def copy_file_if_exists(src: Path, dst: Path):
    if src.exists():
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)


def write_executable(path: Path, content: str):
    path.write_text(content, encoding="utf-8")
    mode = path.stat().st_mode
    path.chmod(mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def main():
    root = Path(__file__).resolve().parent

    mp3 = root / "mp3"
    pdf = root / "pdf"
    vtt = root / "vtt"
    lessons_js = root / "lessons.js"
    lessons_json = root / "lessons.json"

    if not lessons_js.exists():
        print("WARN: lessons.js not found. If you added new MP3, run ./run.command first to generate lessons.js.")

    dest = root / "share_pack"
    if dest.exists():
        shutil.rmtree(dest)
    dest.mkdir(parents=True)

    copy_dir_if_exists(mp3, dest / "mp3")
    copy_dir_if_exists(pdf, dest / "pdf")
    copy_dir_if_exists(vtt, dest / "vtt")
    copy_file_if_exists(lessons_js, dest / "lessons.js")
    copy_file_if_exists(lessons_json, dest / "lessons.json")

    # Use the normal player directly: no license gate.
    copy_tree(root / "player", dest / "player")

    (dest / "打开播放器.html").write_text(
        '<!doctype html><meta charset="utf-8"><title>Open Player</title>'
        '<meta http-equiv="refresh" content="0; url=player/index.html">\n'
        '<p><a href="player/index.html">打开播放器</a></p>\n',
        encoding="utf-8",
    )

    friend_readme = (
        "1) 解压 share_pack.zip\n"
        "2) 打开 share_pack/打开播放器.html（或 share_pack/player/index.html）\n"
        "3) 直接开始学习（不需要许可证）\n"
    )
    (dest / "README_给朋友.txt").write_text(friend_readme, encoding="utf-8")
    (dest / "README_.txt").write_text(friend_readme, encoding="utf-8")

    write_executable(
        dest / "open_player.command",
        """#!/bin/bash
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"
PORT="${PORT:-8765}"
URL="http://127.0.0.1:${PORT}/player/index.html"
if command -v python3 >/dev/null 2>&1; then
  PY=python3
elif command -v python >/dev/null 2>&1; then
  PY=python
else
  echo "ERROR: 找不到 python3/python。可直接用 Safari 打开 player/index.html。"
  read -n 1 -s -r -p "按任意键退出..."
  exit 1
fi
(open "$URL" >/dev/null 2>&1 || true) &
exec "$PY" -m http.server "$PORT" --bind 127.0.0.1
""",
    )

    (dest / "win_player.bat").write_text(
        "@echo off\r\n"
        "setlocal enabledelayedexpansion\r\n"
        "set \"DIR=%~dp0\"\r\n"
        "cd /d \"%DIR%\"\r\n"
        "set \"PORT=8765\"\r\n"
        "set \"URL=http://127.0.0.1:%PORT%/player/index.html\"\r\n"
        "where python3 >nul 2>nul\r\n"
        "if %errorlevel%==0 (\r\n"
        "  set \"PY=python3\"\r\n"
        ") else (\r\n"
        "  where python >nul 2>nul\r\n"
        "  if %errorlevel%==0 (\r\n"
        "    set \"PY=python\"\r\n"
        "  ) else (\r\n"
        "    echo ERROR: 找不到 Python。请先安装 Python 3。\r\n"
        "    pause\r\n"
        "    exit /b 1\r\n"
        "  )\r\n"
        ")\r\n"
        "start \"\" \"%URL%\"\r\n"
        "\"%PY%\" -m http.server %PORT% --bind 127.0.0.1\r\n",
        encoding="utf-8",
    )

    print("\nOK: share_pack created.")
    print(f"Path: {dest}")
    print("No license step is required now.\n")


if __name__ == "__main__":
    main()
