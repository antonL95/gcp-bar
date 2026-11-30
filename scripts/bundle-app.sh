#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="${ROOT_DIR}/dist/GCPBar.app"
SCRATCH_PATH="${SCRATCH_PATH:-${ROOT_DIR}/.build}"
VERSION="${VERSION:-}"
UNIVERSAL="${UNIVERSAL:-0}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
BUILD_FLAGS=(-c release --scratch-path "${SCRATCH_PATH}")

if [[ "${UNIVERSAL}" == "1" ]]; then
  BUILD_FLAGS+=(--arch arm64 --arch x86_64)
fi

if [[ -n "${SWIFT_EXTRA_FLAGS:-}" ]]; then
  read -r -a EXTRA_FLAGS <<< "${SWIFT_EXTRA_FLAGS}"
  BUILD_FLAGS+=("${EXTRA_FLAGS[@]}")
fi

cd "${ROOT_DIR}"
swift build "${BUILD_FLAGS[@]}"
BIN_DIR="$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)"

rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources"
cp "${BIN_DIR}/GCPBar" "${APP_DIR}/Contents/MacOS/GCPBar"
cp "${ROOT_DIR}/Resources/Info.plist" "${APP_DIR}/Contents/Info.plist"
if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
  cp "${ROOT_DIR}/Resources/AppIcon.icns" "${APP_DIR}/Contents/Resources/AppIcon.icns"
fi
if [[ -n "${VERSION}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION#v}" "${APP_DIR}/Contents/Info.plist"
fi
chmod +x "${APP_DIR}/Contents/MacOS/GCPBar"

SIGN_FLAGS=(--force --sign "${SIGN_IDENTITY}")
if [[ "${SIGN_IDENTITY}" != "-" ]]; then
  SIGN_FLAGS+=(--options runtime --timestamp)
fi
codesign "${SIGN_FLAGS[@]}" "${APP_DIR}/Contents/MacOS/GCPBar"
codesign "${SIGN_FLAGS[@]}" "${APP_DIR}"
codesign --verify --strict --verbose=2 "${APP_DIR}"

echo "Built ${APP_DIR}"
