#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:-0.1.0}"
UNIVERSAL="${UNIVERSAL:-0}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
SCRATCH_PATH="${SCRATCH_PATH:-${ROOT_DIR}/.build}"
DIST_DIR="${ROOT_DIR}/dist"
APP_DIR="${DIST_DIR}/GCPBar.app"
DMG_STAGING="${DIST_DIR}/dmg-staging"
DMG_NAME="GCPBar-${VERSION}.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"
EXTRA_FLAGS=()

if [[ -n "${SWIFT_EXTRA_FLAGS:-}" ]]; then
  read -r -a EXTRA_FLAGS <<< "${SWIFT_EXTRA_FLAGS}"
fi

cd "${ROOT_DIR}"

if [[ "${UNIVERSAL}" == "1" ]]; then
  swift build -c release --arch arm64 --arch x86_64 --scratch-path "${SCRATCH_PATH}" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}
  BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --scratch-path "${SCRATCH_PATH}" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"} --show-bin-path)"
else
  swift build -c release --scratch-path "${SCRATCH_PATH}" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"}
  BIN_DIR="$(swift build -c release --scratch-path "${SCRATCH_PATH}" ${EXTRA_FLAGS[@]+"${EXTRA_FLAGS[@]}"} --show-bin-path)"
fi

BIN_PATH="${BIN_DIR}/GCPBar"

rm -rf "${APP_DIR}" "${DMG_STAGING}" "${DMG_PATH}" "${DMG_PATH}.sha256"
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources"
cp "${BIN_PATH}" "${APP_DIR}/Contents/MacOS/GCPBar"
cp "${ROOT_DIR}/Resources/Info.plist" "${APP_DIR}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION#v}" "${APP_DIR}/Contents/Info.plist"
chmod +x "${APP_DIR}/Contents/MacOS/GCPBar"

codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_DIR}"
codesign --verify --verbose=2 "${APP_DIR}"

mkdir -p "${DMG_STAGING}"
cp -R "${APP_DIR}" "${DMG_STAGING}/GCPBar.app"
ln -s /Applications "${DMG_STAGING}/Applications"

hdiutil create \
  -volname "GCP Bar" \
  -srcfolder "${DMG_STAGING}" \
  -ov \
  -format UDZO \
  "${DMG_PATH}"

rm -rf "${DMG_STAGING}"
shasum -a 256 "${DMG_PATH}" > "${DMG_PATH}.sha256"

echo "Packaged ${DMG_PATH}"
cat "${DMG_PATH}.sha256"
