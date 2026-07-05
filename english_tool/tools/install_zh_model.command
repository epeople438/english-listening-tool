#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT_DIR"

echo "== English Listening Tool: Install Argos en->zh language model (.argosmodel) =="
echo "Root: $ROOT_DIR"
echo

MODEL_DIR="models/argosmodel"
mkdir -p "$MODEL_DIR"

echo "Put the downloaded *.argosmodel file(s) into:"
echo "  $ROOT_DIR/$MODEL_DIR"
echo

# Ensure venv exists
if [[ ! -d ".venv" ]]; then
  echo "[1/3] Creating Python venv (.venv)..."
  python3 -m venv ".venv"
fi

# Activate
# shellcheck disable=SC1091
source ".venv/bin/activate"

echo "[2/3] Checking argostranslate..."
python - <<'PY'
import sys
try:
    import argostranslate  # noqa
    print("OK: argostranslate installed")
except Exception as e:
    print("ERROR: argostranslate not installed in .venv:", e)
    print("Please connect to a normal network (or mobile hotspot) and run run.command once to auto-install.")
    sys.exit(2)
PY

echo "[3/3] Installing *.argosmodel from $MODEL_DIR ..."
python - <<'PY'
import glob, os, sys
import argostranslate.package as pkg

model_dir = os.path.join(os.getcwd(), "models", "argosmodel")
paths = sorted(glob.glob(os.path.join(model_dir, "*.argosmodel")))
if not paths:
    print("ERROR: No .argosmodel files found in:", model_dir)
    sys.exit(3)

ok=0
for p in paths:
    try:
        print("Installing:", os.path.basename(p))
        pkg.install_from_path(p)
        ok += 1
    except Exception as e:
        print("WARN: failed:", os.path.basename(p), "=>", e)
print("Installed:", ok, "package(s).")
PY

echo
echo "If you see 'Installed: 1 package(s).', you're ready."
echo "Next step: run translate_only.command (or run.command) to generate zh/bi subtitles."
echo
read -n 1 -s -r -p "Press any key to close..."
echo
