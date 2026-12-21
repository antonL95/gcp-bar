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
RW_DMG_PATH="${DIST_DIR}/GCPBar-${VERSION}-rw.dmg"
VOLUME_NAME="GCP Bar"
BG_IMAGE="${ROOT_DIR}/Resources/dmg-background.tiff"
VOLUME_ICON="${ROOT_DIR}/Resources/AppIcon.icns"
ATTACHED_DEVICE=""

cleanup() {
  if [[ -n "${ATTACHED_DEVICE}" ]]; then
    hdiutil detach "${ATTACHED_DEVICE}" -force >/dev/null 2>&1 || true
  fi
  rm -rf "${DMG_STAGING}" "${RW_DMG_PATH}"
}
trap cleanup EXIT

if [[ ! -f "${BG_IMAGE}" ]]; then
  echo "Missing DMG background image: ${BG_IMAGE}" >&2
  exit 1
fi

cd "${ROOT_DIR}"
rm -rf "${DMG_STAGING}" "${DMG_PATH}" "${DMG_PATH}.sha256" "${RW_DMG_PATH}"
VERSION="${VERSION}" UNIVERSAL="${UNIVERSAL}" SIGN_IDENTITY="${SIGN_IDENTITY}" SCRATCH_PATH="${SCRATCH_PATH}" \
  "${ROOT_DIR}/scripts/bundle-app.sh"

mkdir -p "${DMG_STAGING}/.background"
cp -R "${APP_DIR}" "${DMG_STAGING}/GCPBar.app"
ln -s /Applications "${DMG_STAGING}/Applications"
cp "${BG_IMAGE}" "${DMG_STAGING}/.background/background.tiff"

STAGING_KB="$(du -sk "${DMG_STAGING}" | awk '{print $1}')"
DMG_SIZE_MB="$(( (STAGING_KB / 1024) + 24 ))"

hdiutil create \
  -volname "${VOLUME_NAME}" \
  -srcfolder "${DMG_STAGING}" \
  -fs HFS+ \
  -fsargs "-c c=64,a=16,e=16" \
  -format UDRW \
  -size "${DMG_SIZE_MB}m" \
  -ov \
  "${RW_DMG_PATH}"

ATTACH_OUTPUT="$(hdiutil attach -readwrite -noverify -noautoopen "${RW_DMG_PATH}")"
ATTACHED_DEVICE="$(printf '%s\n' "${ATTACH_OUTPUT}" | awk '/^\/dev\// {print $1; exit}')"
MOUNT_DIR="$(printf '%s\n' "${ATTACH_OUTPUT}" | awk -F'\t' 'NF >= 3 && $3 != "" {print $3; exit}')"

if [[ -z "${ATTACHED_DEVICE}" || -z "${MOUNT_DIR}" ]]; then
  echo "Failed to mount temporary DMG: ${RW_DMG_PATH}" >&2
  exit 1
fi

MOUNTED_VOL_NAME="$(basename "${MOUNT_DIR}")"

chflags hidden "${MOUNT_DIR}/.background" 2>/dev/null || true

osascript - "${MOUNTED_VOL_NAME}" <<'APPLESCRIPT'
on run argv
  set volName to item 1 of argv
  tell application "Finder"
    tell disk volName
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set the bounds of container window to {100, 100, 700, 508}
      set viewOptions to the icon view options of container window
      set arrangement of viewOptions to not arranged
      set icon size of viewOptions to 104
      set text size of viewOptions to 13
      set background picture of viewOptions to file ".background:background.tiff"
      set position of item "GCPBar.app" of container window to {165, 180}
      set position of item "Applications" of container window to {435, 180}
      update without registering applications
      delay 1
      close
      open
      delay 1
      close
    end tell
  end tell
end run
APPLESCRIPT

for _ in $(seq 1 20); do
  if [[ -s "${MOUNT_DIR}/.DS_Store" ]]; then
    break
  fi
  sleep 0.5
done

if [[ ! -s "${MOUNT_DIR}/.DS_Store" ]]; then
  echo "Warning: .DS_Store was not written on ${MOUNT_DIR}" >&2
fi

if [[ -f "${VOLUME_ICON}" ]]; then
  cp "${VOLUME_ICON}" "${MOUNT_DIR}/.VolumeIcon.icns"
  if command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "${MOUNT_DIR}"
  fi
  chflags hidden "${MOUNT_DIR}/.VolumeIcon.icns" 2>/dev/null || true
fi

chmod -Rf go-w "${MOUNT_DIR}" 2>/dev/null || true
sync

DETACHED=0
for _ in $(seq 1 5); do
  if hdiutil detach "${ATTACHED_DEVICE}" >/dev/null 2>&1; then
    DETACHED=1
    break
  fi
  sleep 1
done

if [[ "${DETACHED}" -ne 1 ]]; then
  hdiutil detach "${ATTACHED_DEVICE}" -force
fi
ATTACHED_DEVICE=""

hdiutil convert "${RW_DMG_PATH}" \
  -format UDZO \
  -imagekey zlib-level=9 \
  -ov \
  -o "${DMG_PATH}"

rm -rf "${DMG_STAGING}" "${RW_DMG_PATH}"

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

(cd "${DIST_DIR}" && shasum -a 256 "${DMG_NAME}" > "${DMG_NAME}.sha256")

echo "Packaged ${DMG_PATH}"
cat "${DMG_PATH}.sha256"
