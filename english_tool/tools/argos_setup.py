#!/usr/bin/env python3
"""Argos Translate setup.

Goal: make Chinese subtitles work reliably at scale.

Behavior:
1) If an en->zh model is already installed, exit OK.
2) Else, if local *.argosmodel files exist under <root>/models/argosmodel (or <root>/models),
   install them (offline) and exit OK.
3) Else, attempt to download from Argos package index (requires internet).

Exit codes:
 0 -> ready
 1 -> not ready
"""

from __future__ import annotations

import sys
from pathlib import Path

import argostranslate.package


def _root_dir() -> Path:
    # .../english_tool/tools/argos_setup.py -> root is parent of tools
    return Path(__file__).resolve().parents[1]


def _has_en_zh_installed() -> bool:
    for p in argostranslate.package.get_installed_packages():
        if p.from_code == "en" and p.to_code.startswith("zh"):
            return True
    return False


def _install_local_models(root: Path) -> bool:
    candidates = []
    for d in [root / "models" / "argosmodel", root / "models"]:
        if not d.exists():
            continue
        candidates.extend(sorted(d.glob("*.argosmodel")))

    if not candidates:
        return False

    installed_any = False
    for m in candidates:
        try:
            argostranslate.package.install_from_path(str(m))
            installed_any = True
        except Exception:
            # keep trying other files
            continue

    return installed_any and _has_en_zh_installed()


def _install_from_index() -> None:
    argostranslate.package.update_package_index()
    available = argostranslate.package.get_available_packages()
    candidates = [p for p in available if p.from_code == "en" and p.to_code.startswith("zh")]
    if not candidates:
        raise RuntimeError("No en->zh package available from Argos index")

    pkg = candidates[0]
    path = pkg.download()
    argostranslate.package.install_from_path(path)


def main() -> int:
    root = _root_dir()

    if _has_en_zh_installed():
        print("OK (installed)")
        return 0

    if _install_local_models(root):
        print("OK (local)")
        return 0

    # last resort: try online
    _install_from_index()

    if _has_en_zh_installed():
        print("OK (index)")
        return 0

    raise RuntimeError("Argos en->zh package install did not complete")


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as e:
        print(f"ERROR: {e}", file=sys.stderr)
        raise SystemExit(1)
