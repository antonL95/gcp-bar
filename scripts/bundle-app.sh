#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="${ROOT_DIR}/dist/GCPBar.app"
SCRATCH_PATH="${SCRATCH_PATH:-${ROOT_DIR}/.build}"
EXTRA_FLAGS=()

if [[ -n "${SWIFT_EXTRA_FLAGS:-}" ]]; then
  read -r -a EXTRA_FLAGS <<< "${SWIFT_EXTRA_FLAGS}"
fi

cd "${ROOT_DIR}"
swift build -c release --scratch-path "${SCRATCH_PATH}" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}

BIN_DIR="$(swift build -c release --scratch-path "${SCRATCH_PATH}" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"} --show-bin-path)"
BIN_PATH="${BIN_DIR}/GCPBar"

rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources"
cp "${BIN_PATH}" "${APP_DIR}/Contents/MacOS/GCPBar"
cp "${ROOT_DIR}/Resources/Info.plist" "${APP_DIR}/Contents/Info.plist"
if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
  cp "${ROOT_DIR}/Resources/AppIcon.icns" "${APP_DIR}/Contents/Resources/AppIcon.icns"
fi
chmod +x "${APP_DIR}/Contents/MacOS/GCPBar"

codesign --force --deep --sign - "${APP_DIR}"
codesign --verify --verbose=2 "${APP_DIR}"

echo "Built ${APP_DIR}"
