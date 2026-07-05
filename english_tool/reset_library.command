#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
TS="$(date +%Y%m%d_%H%M%S)"
BACKUP_DIR="${ROOT}/_backup_library_${TS}"

echo "[reset] Root: ${ROOT}"
echo "[reset] This will MOVE your current learning materials (mp3/pdf/vtt + generated indexes + share_pack) into:"
echo "        ${BACKUP_DIR}"
echo "[reset] It will NOT touch: models/, tools/, mac_app/"
echo

mkdir -p "${BACKUP_DIR}"

move_if_exists() {
  local p="$1"
  if [ -e "${p}" ]; then
    echo "[reset] moving: ${p}"
    mv "${p}" "${BACKUP_DIR}/" 2>/dev/null || {
      cp -R "${p}" "${BACKUP_DIR}/"
      rm -rf "${p}"
    }
  fi
}

move_if_exists "${ROOT}/mp3"
move_if_exists "${ROOT}/pdf"
move_if_exists "${ROOT}/vtt"
move_if_exists "${ROOT}/lessons.json"
move_if_exists "${ROOT}/lessons.js"
move_if_exists "${ROOT}/name_map.tsv"
move_if_exists "${ROOT}/logs"
move_if_exists "${ROOT}/share_pack"
move_if_exists "${ROOT}/dist"

for d in "${ROOT}"/share_pack_*; do
  if [ -d "${d}" ]; then
    move_if_exists "${d}"
  fi
done

mkdir -p "${ROOT}/mp3" "${ROOT}/pdf" "${ROOT}/vtt" "${ROOT}/logs"

echo
echo "[reset] Done."
echo "[reset] Next steps:"
echo "  1) Put new mp3 into: ${ROOT}/mp3"
echo "  2) Put new pdf into: ${ROOT}/pdf"
echo "  3) Double-click: ${ROOT}/run.command"
echo "  4) Double-click: ${ROOT}/build_share_pack.command"
echo "  5) (Optional) Double-click: ${ROOT}/build_mac_app.command"
echo
echo "[reset] Backup kept at: ${BACKUP_DIR}"
echo "        (You can delete that backup later if you are sure.)"
echo
read -n 1 -s -r -p "Press any key to exit..."
echo
