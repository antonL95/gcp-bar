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
if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
  cp "${ROOT_DIR}/Resources/AppIcon.icns" "${APP_DIR}/Contents/Resources/AppIcon.icns"
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION#v}" "${APP_DIR}/Contents/Info.plist"
chmod +x "${APP_DIR}/Contents/MacOS/GCPBar"

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
  codesign --force --sign - "${APP_DIR}/Contents/MacOS/GCPBar"
  codesign --force --sign - "${APP_DIR}"
else
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${APP_DIR}/Contents/MacOS/GCPBar"
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${APP_DIR}"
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

notarize_and_staple() {
  local auth_args=("$@")
  local result_json
  result_json="$(xcrun notarytool submit "${DMG_PATH}" "${auth_args[@]}" --wait --output-format json)"
  echo "${result_json}"

  local status submission_id
  status="$(python3 -c 'import json, sys; print(json.load(sys.stdin).get("status", ""))' <<< "${result_json}")"
  submission_id="$(python3 -c 'import json, sys; print(json.load(sys.stdin).get("id", ""))' <<< "${result_json}")"

  if [[ "${status}" != "Accepted" ]]; then
    echo "Notarization failed with status: ${status}"
    if [[ -n "${submission_id}" ]]; then
      xcrun notarytool log "${submission_id}" "${auth_args[@]}" || true
    fi
    exit 1
  fi

  xcrun stapler staple "${DMG_PATH}"
  xcrun stapler validate "${DMG_PATH}"
}

if [[ -n "${ASC_KEY_PATH}" && -n "${ASC_KEY_ID}" && -n "${ASC_ISSUER_ID}" ]]; then
  notarize_and_staple --key "${ASC_KEY_PATH}" --key-id "${ASC_KEY_ID}" --issuer "${ASC_ISSUER_ID}"
elif [[ -n "${NOTARY_PROFILE}" ]]; then
  notarize_and_staple --keychain-profile "${NOTARY_PROFILE}"
fi

shasum -a 256 "${DMG_PATH}" > "${DMG_PATH}.sha256"

echo "Packaged ${DMG_PATH}"
cat "${DMG_PATH}.sha256"
