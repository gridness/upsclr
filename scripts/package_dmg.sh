#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_BUNDLE="${1:-dist/Upsclr.app}"
OUT_DIR="${2:-dist}"

if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "Error: ${APP_BUNDLE} not found. Run 'just bundle' first." >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_BUNDLE}/Contents/Info.plist")"
DMG_NAME="Upsclr_${VERSION}_arm64.dmg"
DMG_PATH="${OUT_DIR}/${DMG_NAME}"
SHA_PATH="${DMG_PATH}.sha256"

STAGE_DIR="$(mktemp -d /tmp/upsclr-dmg-stage.XXXXXX)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

mkdir -p "${OUT_DIR}"
cp -R "${APP_BUNDLE}" "${STAGE_DIR}/Upsclr.app"
ln -s /Applications "${STAGE_DIR}/Applications"

rm -f "${DMG_PATH}" "${SHA_PATH}"
echo "==> Packaging ${DMG_PATH}..."
hdiutil create \
    -volname "Upsclr ${VERSION}" \
    -srcfolder "${STAGE_DIR}" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "${DMG_PATH}" >/dev/null

SHA256="$(shasum -a 256 "${DMG_PATH}" | awk '{print $1}')"
printf '%s  %s\n' "${SHA256}" "${DMG_NAME}" > "${SHA_PATH}"

SIZE="$(du -sh "${DMG_PATH}" | awk '{print $1}')"
echo "==> Done: ${DMG_PATH} (${SIZE})"
echo "==> SHA256: ${SHA256}"
