#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:-0.1.0}"
UNIVERSAL="${UNIVERSAL:-0}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
ASC_KEY_PATH="${ASC_KEY_PATH:-}"
ASC_KEY_ID="${ASC_KEY_ID:-}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-}"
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

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
  codesign --force --deep --sign - "${APP_DIR}"
else
  codesign --force --deep --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${APP_DIR}"
fi
codesign --verify --strict --verbose=2 "${APP_DIR}"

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

if [[ "${SIGN_IDENTITY}" != "-" ]]; then
  codesign --force --timestamp --sign "${SIGN_IDENTITY}" "${DMG_PATH}"
fi

if [[ -n "${ASC_KEY_PATH}" && -n "${ASC_KEY_ID}" && -n "${ASC_ISSUER_ID}" ]]; then
  xcrun notarytool submit "${DMG_PATH}" \
    --key "${ASC_KEY_PATH}" \
    --key-id "${ASC_KEY_ID}" \
    --issuer "${ASC_ISSUER_ID}" \
    --wait
  xcrun stapler staple "${DMG_PATH}"
  xcrun stapler validate "${DMG_PATH}"
elif [[ -n "${NOTARY_PROFILE}" ]]; then
  xcrun notarytool submit "${DMG_PATH}" \
    --keychain-profile "${NOTARY_PROFILE}" \
    --wait
  xcrun stapler staple "${DMG_PATH}"
  xcrun stapler validate "${DMG_PATH}"
fi

shasum -a 256 "${DMG_PATH}" > "${DMG_PATH}.sha256"

echo "Packaged ${DMG_PATH}"
cat "${DMG_PATH}.sha256"
