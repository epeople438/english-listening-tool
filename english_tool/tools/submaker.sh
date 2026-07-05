#!/usr/bin/env bash
set -euo pipefail

# =========================
# English Listening Tool
# Batch mp3 -> VTT (en/zh/bi)
# Incremental: only process new/changed items
# =========================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MP3_DIR="${ROOT_DIR}/mp3"
PDF_DIR="${ROOT_DIR}/pdf"
VTT_DIR="${ROOT_DIR}/vtt"
MODELS_DIR="${ROOT_DIR}/models"
LOG_DIR="${ROOT_DIR}/logs"

mkdir -p "${MP3_DIR}" "${PDF_DIR}" "${VTT_DIR}" "${MODELS_DIR}" "${LOG_DIR}"

LOG_FILE="${LOG_DIR}/_last_run.log"
# Log stdout and stderr to terminal + file (keep streams separate to protect command substitutions).
exec > >(tee "${LOG_FILE}")
exec 2> >(tee -a "${LOG_FILE}" >&2)

ts() { date +"[%H:%M:%S]"; }

FORCE="${FORCE:-0}"            # FORCE=1 -> re-generate even if outputs exist
SKIP_TRANSLATE="${SKIP_TRANSLATE:-0}"  # SKIP_TRANSLATE=1 -> English only

echo "$(ts) English Listening Tool - Subtitle Generator (Mac)"
echo "$(ts) Root: ${ROOT_DIR}"

# Reduce Gatekeeper friction
if command -v xattr >/dev/null 2>&1; then
  xattr -dr com.apple.quarantine "${ROOT_DIR}" >/dev/null 2>&1 || true
fi

ensure_brew_pkg() {
  local pkg="$1"
  if ! command -v brew >/dev/null 2>&1; then
    echo "$(ts) ERROR: Homebrew not found. Install: https://brew.sh/"
    exit 1
  fi
  if ! brew list "${pkg}" >/dev/null 2>&1; then
    echo "$(ts) Installing ${pkg} via Homebrew..."
    brew install "${pkg}"
  fi
}

ensure_python3() {
  if command -v python3 >/dev/null 2>&1; then
    return 0
  fi
  echo "$(ts) python3 not found. Installing python via Homebrew (needed for Chinese subtitles)..."
  brew install python
}

find_whisper() {
  if command -v whisper-cli >/dev/null 2>&1; then
    command -v whisper-cli
    return 0
  fi
  local pfx
  pfx="$(brew --prefix whisper-cpp 2>/dev/null || true)"
  if [[ -n "${pfx}" && -x "${pfx}/bin/whisper-cli" ]]; then
    echo "${pfx}/bin/whisper-cli"
    return 0
  fi
  return 1
}

sanitize_base() {
  local s="$1"
  s="$(echo "$s" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
  s="${s%.mp3}"; s="${s%.MP3}"
  s="$(echo "$s" | tr -s ' ' )"
  s="$(echo "$s" | sed -E 's/[[:space:]]+$//; s/[.]+$//')"
  echo "$s"
}

short_hash() {
  local s="$1"
  echo -n "$s" | shasum -a 1 | awk '{print substr($1,1,6)}'
}

mtime() {
  # mtime in seconds since epoch (macOS: stat -f %m)
  local f="$1"
  if [[ ! -f "$f" ]]; then
    echo 0
    return 0
  fi
  stat -f %m "$f" 2>/dev/null || echo 0
}

ensure_model() {
  local model_name="ggml-base.en.bin"
  local model_path="${MODELS_DIR}/${model_name}"

  if [[ -f "${model_path}" ]]; then
    echo "$(ts) Model exists: ${model_path}" >&2
    echo "${model_path}"
    return 0
  fi

  echo "$(ts) Whisper model missing. Downloading: ${model_name} (first time only)" >&2
  local urls=(
    "https://hf-mirror.com/ggerganov/whisper.cpp/resolve/main/${model_name}"
    "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/${model_name}"
  )

  for u in "${urls[@]}"; do
    echo "$(ts) Trying: ${u}" >&2
    if curl -L --fail --retry 2 --retry-delay 2 --connect-timeout 10 --max-time 300 -o "${model_path}.tmp" "${u}"; then
      local sz
      sz=$(wc -c < "${model_path}.tmp" | tr -d ' ')
      if [[ "${sz}" -lt 1000000 ]]; then
        echo "$(ts) WARN: downloaded file too small (${sz} bytes)." >&2
        rm -f "${model_path}.tmp"
        continue
      fi
      if head -c 64 "${model_path}.tmp" | grep -qiE '<!doctype|<html|error'; then
        echo "$(ts) WARN: downloaded HTML/error page, not a model." >&2
        rm -f "${model_path}.tmp"
        continue
      fi
      mv "${model_path}.tmp" "${model_path}"
      echo "$(ts) Model saved: ${model_path}" >&2
      echo "${model_path}"
      return 0
    fi
  done

  echo "$(ts) ERROR: failed to download model." >&2
  echo "Please download ${model_name} manually and place it here:" >&2
  echo "  ${model_path}" >&2
  exit 1
}

ensure_venv_and_argos() {
  local venv="${ROOT_DIR}/.venv"
  if [[ ! -d "${venv}" ]]; then
    echo "$(ts) Creating Python venv for Chinese/Bilingual subtitles..."
    python3 -m venv "${venv}"
  fi

  local py="${venv}/bin/python3"
  if [[ ! -x "${py}" ]]; then
    echo "$(ts) WARN: venv python not found at ${py}."
    return 1
  fi

  "${py}" -m pip -q install --upgrade pip >/dev/null
  "${py}" -m pip -q install argostranslate >/dev/null || {
    echo "$(ts) WARN: failed to install argostranslate (pip/network)." >&2
    return 1
  }

  # Offline-first: install local *.argosmodel if present, else try online.
  if "${py}" "${ROOT_DIR}/tools/argos_setup.py" >/tmp/argos_setup.out 2>/tmp/argos_setup.err; then
    cat /tmp/argos_setup.out
    return 0
  fi
  echo "$(ts) WARN: Argos setup failed." >&2
  cat /tmp/argos_setup.err >&2 || true
  return 1
}

generate_lessons() {
  echo "$(ts) Generating lessons.json and lessons.js..."
  python3 "${ROOT_DIR}/tools/make_lessons.py" \
    --mp3_dir "${MP3_DIR}" --pdf_dir "${PDF_DIR}" --vtt_dir "${VTT_DIR}" \
    --out_json "${ROOT_DIR}/lessons.json" --out_js "${ROOT_DIR}/lessons.js" \
    --name_map "${ROOT_DIR}/name_map.tsv" >/dev/null
  echo "$(ts) lessons.json / lessons.js generated."
}

main() {
  shopt -s nullglob
  local mp3s=( "${MP3_DIR}"/*.mp3 "${MP3_DIR}"/*.MP3 )
  if [[ ${#mp3s[@]} -eq 0 ]]; then
    echo "$(ts) No mp3 files found in: ${MP3_DIR}"
    echo "Put mp3 files into mp3/ and run again."
    return 0
  fi

  # Pre-scan: decide whether we need whisper / translate.
  local needs_whisper=0
  local needs_translate=0
  for mp3 in "${mp3s[@]}"; do
    local fn base h base_trunc out_id en_vtt
    fn="$(basename "$mp3")"
    base="$(sanitize_base "${fn}")"
    h="$(short_hash "${fn}")"
    base_trunc="${base}"
    if [[ ${#base_trunc} -gt 80 ]]; then base_trunc="${base_trunc:0:80}"; fi
    out_id="${base_trunc}_${h}"
    en_vtt="${VTT_DIR}/${out_id}.en.vtt"

    if [[ "${FORCE}" == "1" || ! -f "${en_vtt}" || $(mtime "$mp3") -gt $(mtime "${en_vtt}") ]]; then
      needs_whisper=1
    fi

    if [[ "${SKIP_TRANSLATE}" != "1" && -f "${en_vtt}" ]]; then
      local zh_vtt bi_vtt
      zh_vtt="${VTT_DIR}/${out_id}.zh.vtt"
      bi_vtt="${VTT_DIR}/${out_id}.bi.vtt"
      if [[ "${FORCE}" == "1" || ! -f "${zh_vtt}" || ! -f "${bi_vtt}" || $(mtime "${en_vtt}") -gt $(mtime "${zh_vtt}") || $(mtime "${en_vtt}") -gt $(mtime "${bi_vtt}") ]]; then
        needs_translate=1
      fi
    fi
  done

  local whisper_bin=""
  local model_path=""
  if [[ ${needs_whisper} -eq 1 ]]; then
    ensure_brew_pkg "ffmpeg"
    ensure_brew_pkg "whisper-cpp"
    if ! whisper_bin="$(find_whisper)"; then
      echo "$(ts) ERROR: whisper-cli not found after installing whisper-cpp."
      exit 1
    fi
    echo "$(ts) whisper-cli: ${whisper_bin}"
    model_path="$(ensure_model)"
  else
    echo "$(ts) No new/changed mp3 requiring Whisper."
  fi

  local translation_ready=0
  local vpy="${ROOT_DIR}/.venv/bin/python3"
  if [[ "${SKIP_TRANSLATE}" == "1" ]]; then
    echo "$(ts) SKIP_TRANSLATE=1 -> generating English subtitles only."
  elif [[ ${needs_translate} -eq 1 ]]; then
    ensure_python3
    if ensure_venv_and_argos; then
      translation_ready=1
      echo "$(ts) Chinese/Bilingual translation ready (Argos)."
    else
      echo "$(ts) Chinese/Bilingual translation NOT ready; will output English only."
    fi
  else
    echo "$(ts) No new/changed items requiring translation."
  fi

  # Temp dir for WAVs (only used when whisper runs)
  TMP_WAV_DIR="$(mktemp -d)"
  trap '[[ -n "${TMP_WAV_DIR:-}" ]] && rm -rf "${TMP_WAV_DIR}"' EXIT

  echo "$(ts) Starting batch: ${#mp3s[@]} mp3"
  local ok_en=0 ok_zh=0 ok_bi=0 fail=0
  local skip_en=0 skip_tr=0

  for mp3 in "${mp3s[@]}"; do
    local fn base h base_trunc out_id
    fn="$(basename "$mp3")"
    base="$(sanitize_base "${fn}")"
    h="$(short_hash "${fn}")"

    base_trunc="${base}"
    if [[ ${#base_trunc} -gt 80 ]]; then base_trunc="${base_trunc:0:80}"; fi
    out_id="${base_trunc}_${h}"

    local en_vtt zh_vtt bi_vtt
    en_vtt="${VTT_DIR}/${out_id}.en.vtt"
    zh_vtt="${VTT_DIR}/${out_id}.zh.vtt"
    bi_vtt="${VTT_DIR}/${out_id}.bi.vtt"

    # -------- English --------
    if [[ ${needs_whisper} -eq 1 && ( "${FORCE}" == "1" || ! -f "${en_vtt}" || $(mtime "$mp3") -gt $(mtime "${en_vtt}") ) ]]; then
      local wav wlog
      wav="${TMP_WAV_DIR}/${out_id}.wav"
      echo "$(ts) [EN] ${fn} -> ${out_id}.en.vtt"
      ffmpeg -hide_banner -loglevel error -i "${mp3}" -ar 16000 -ac 1 -c:a pcm_s16le "${wav}"

      wlog="${LOG_DIR}/${out_id}.whisper.log"
      if "${whisper_bin}" -m "${model_path}" -f "${wav}" -l en -ovtt -of "${VTT_DIR}/${out_id}.en" >"${wlog}" 2>&1; then
        if [[ -f "${en_vtt}" ]]; then
          ok_en=$((ok_en+1))
        else
          echo "$(ts) ERROR: whisper finished but .en.vtt not found for ${fn}"
          fail=$((fail+1))
          continue
        fi
      else
        echo "$(ts) ERROR: whisper failed for ${fn}. See ${wlog}"
        tail -n 20 "${wlog}" || true
        fail=$((fail+1))
        continue
      fi
    else
      if [[ -f "${en_vtt}" ]]; then
        echo "$(ts) [SKIP EN] ${fn} (up-to-date)"
        skip_en=$((skip_en+1))
        ok_en=$((ok_en+1))
      else
        # No en_vtt and we didn't run whisper (e.g., missing deps / logic). Count as failure.
        echo "$(ts) ERROR: missing English VTT for ${fn}."
        fail=$((fail+1))
        continue
      fi
    fi

    # -------- Chinese/Bilingual --------
    if [[ ${translation_ready} -eq 1 ]]; then
      if [[ "${FORCE}" == "1" || ! -f "${zh_vtt}" || ! -f "${bi_vtt}" || $(mtime "${en_vtt}") -gt $(mtime "${zh_vtt}") || $(mtime "${en_vtt}") -gt $(mtime "${bi_vtt}") ]]; then
        local tlog
        tlog="${LOG_DIR}/${out_id}.translate.log"
        echo "$(ts) [ZH/BI] ${out_id}.en.vtt -> .zh/.bi"
        if "${vpy}" "${ROOT_DIR}/tools/translate_vtt.py" \
            --en_vtt "${en_vtt}" \
            --out_zh_vtt "${zh_vtt}" \
            --out_bi_vtt "${bi_vtt}" >"${tlog}" 2>&1; then
          [[ -f "${zh_vtt}" ]] && ok_zh=$((ok_zh+1))
          [[ -f "${bi_vtt}" ]] && ok_bi=$((ok_bi+1))
        else
          echo "$(ts) WARN: translate failed for ${fn}. English is OK. See ${tlog}"
          tail -n 20 "${tlog}" || true
        fi
      else
        echo "$(ts) [SKIP ZH/BI] ${fn} (up-to-date)"
        skip_tr=$((skip_tr+1))
        ok_zh=$((ok_zh+1))
        ok_bi=$((ok_bi+1))
      fi
    fi
  done

  generate_lessons

  echo
  echo "$(ts) Done."
  echo "English VTT OK: ${ok_en} (skipped: ${skip_en}), Chinese OK: ${ok_zh}, Bilingual OK: ${ok_bi}, Failed: ${fail}"
  echo "Output: ${VTT_DIR}"
  echo "Player: open ${ROOT_DIR}/player/index.html"
}

main "$@"
