#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
PKG_DIR="${ROOT}/mac_app"
APP_NAME="EnglishListeningTool"
BIN_NAME="EnglishToolMacApp"
DIST_DIR="${ROOT}/dist"
APP_DIR="${DIST_DIR}/${APP_NAME}.app"
STAGE_DIR="${PKG_DIR}/.app_resources"
RESOURCE_ROOT="${STAGE_DIR}/english_tool"

echo "== Build macOS App =="
echo "Root: ${ROOT}"

if [[ ! -d "${PKG_DIR}" ]]; then
  echo "ERROR: missing ${PKG_DIR}"
  exit 1
fi

if [[ ! -f "${ROOT}/lessons.js" ]]; then
  echo "ERROR: lessons.js not found. Please run run.command first."
  exit 1
fi

echo "[1/4] Preparing resource bundle..."
rm -rf "${STAGE_DIR}"
mkdir -p "${RESOURCE_ROOT}"
cp -R "${ROOT}/player" "${RESOURCE_ROOT}/player"
cp "${ROOT}/lessons.js" "${RESOURCE_ROOT}/lessons.js"
[[ -f "${ROOT}/lessons.json" ]] && cp "${ROOT}/lessons.json" "${RESOURCE_ROOT}/lessons.json" || true
[[ -d "${ROOT}/mp3" ]] && cp -R "${ROOT}/mp3" "${RESOURCE_ROOT}/mp3" || true
[[ -d "${ROOT}/pdf" ]] && cp -R "${ROOT}/pdf" "${RESOURCE_ROOT}/pdf" || true
[[ -d "${ROOT}/vtt" ]] && cp -R "${ROOT}/vtt" "${RESOURCE_ROOT}/vtt" || true

echo "[2/4] Building Swift app binary..."
export HOME="${PKG_DIR}/.swift_home"
export CLANG_MODULE_CACHE_PATH="${PKG_DIR}/.build/clang-module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="${PKG_DIR}/.build/swiftpm-module-cache"
mkdir -p "${HOME}" "${CLANG_MODULE_CACHE_PATH}" "${SWIFTPM_MODULECACHE_OVERRIDE}"
(cd "${PKG_DIR}" && swift build -c release --disable-sandbox)

BIN_PATH="${PKG_DIR}/.build/release/${BIN_NAME}"
if [[ ! -x "${BIN_PATH}" ]]; then
  echo "ERROR: build output missing: ${BIN_PATH}"
  exit 1
fi

echo "[3/4] Packaging .app bundle..."
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources"
cp "${BIN_PATH}" "${APP_DIR}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_DIR}/Contents/MacOS/${APP_NAME}"
cp -R "${RESOURCE_ROOT}" "${APP_DIR}/Contents/Resources/english_tool"

cat > "${APP_DIR}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key>
  <string>com.englishtool.macapp</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

echo "[4/4] Done."
echo "App output: ${APP_DIR}"
echo "You can open it with: open \"${APP_DIR}\""
echo
read -n 1 -s -r -p "Press any key to exit..."
echo
