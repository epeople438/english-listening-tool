#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT_DIR"

echo "== English Listening Tool: Translate existing .en.vtt to zh/bi =="
echo "Root: $ROOT_DIR"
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

echo "[3/3] Translating..."
mkdir -p vtt logs

count=0
for f in vtt/*.en.vtt; do
  [[ -f "$f" ]] || continue
  base="${f%.en.vtt}"
  bn="$(basename "$base")"
  echo " - $bn -> .zh.vtt / .bi.vtt"
  python tools/translate_vtt.py \
    --en_vtt "$f" \
    --out_zh_vtt "${base}.zh.vtt" \
    --out_bi_vtt "${base}.bi.vtt" >"logs/${bn}.translate_only.log" 2>&1 || {
      echo "   WARN: translate failed for $bn (see logs/${bn}.translate_only.log)."
      continue
    }
  count=$((count+1))
done

echo
echo "Translated: $count file(s)."
echo "Rebuilding lessons.js..."
python3 tools/make_lessons.py \
  --mp3_dir mp3 --pdf_dir pdf --vtt_dir vtt \
  --out_json lessons.json --out_js lessons.js \
  --name_map name_map.tsv >/dev/null || true

echo "Done. You can open: player/index.html"
echo
read -n 1 -s -r -p "Press any key to close..."
echo
