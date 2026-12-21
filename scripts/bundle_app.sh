#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="Upsclr"
APP_BUNDLE="dist/${APP_NAME}.app"
CONTENTS="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS}/MacOS"
FRAMEWORKS_DIR="${CONTENTS}/Frameworks"
RESOURCES_DIR="${CONTENTS}/Resources"

BUILD_CONFIG="${UPSCLR_BUILD_CONFIG:-release}"
if [[ "${BUILD_CONFIG}" != "release" && "${BUILD_CONFIG}" != "debug" ]]; then
    echo "Error: UPSCLR_BUILD_CONFIG must be 'release' or 'debug', got '${BUILD_CONFIG}'." >&2
    exit 1
fi

echo "==> Validating Resources/Info.plist..."
plutil -lint Resources/Info.plist >/dev/null

echo "==> Building ${BUILD_CONFIG} binaries (UpsclrApp + upsclr CLI)..."
swift build -c "${BUILD_CONFIG}" --disable-index-store

CANDIDATE_BIN_DIR=".build/arm64-apple-macosx/${BUILD_CONFIG}"
if [[ -x "${CANDIDATE_BIN_DIR}/UpsclrApp" && -x "${CANDIDATE_BIN_DIR}/upsclr" ]]; then
    BIN_DIR="${CANDIDATE_BIN_DIR}"
else
    BIN_DIR="$(swift build -c "${BUILD_CONFIG}" --show-bin-path)"
fi
GUI_BIN="${BIN_DIR}/UpsclrApp"
CLI_BIN="${BIN_DIR}/upsclr"

if [[ ! -d "Resources/Models/universal-2x.mlmodelc" ]]; then
    echo "Error: compiled Core ML models missing in Resources/Models/. Run 'just models' first." >&2
    exit 1
fi

if [[ ! -f "Resources/AppIcon.icns" ]]; then
    echo "==> Generating AppIcon.icns..."
    swift scripts/generate_icon.swift Resources/AppIcon.icns
fi

# Locate Sparkle.framework built/unpacked by SwiftPM
SPARKLE_FW=""
for candidate in \
    "${BIN_DIR}/Sparkle.framework" \
    ".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" \
    $(find .build -path "*/Sparkle.xcframework/macos-*/Sparkle.framework" -maxdepth 6 2>/dev/null || true)
do
    if [[ -d "${candidate}" ]]; then
        SPARKLE_FW="${candidate}"
        break
    fi
done

if [[ -z "${SPARKLE_FW}" ]]; then
    echo "Error: could not locate Sparkle.framework inside .build/" >&2
    exit 1
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p \
    "${MACOS_DIR}" \
    "${FRAMEWORKS_DIR}" \
    "${RESOURCES_DIR}/Models" \
    "${RESOURCES_DIR}/Skill" \
    "${RESOURCES_DIR}/completions"

cp "Resources/Info.plist" "${CONTENTS}/Info.plist"
cp "${GUI_BIN}" "${MACOS_DIR}/UpsclrApp"
cp "${CLI_BIN}" "${MACOS_DIR}/upsclr"
chmod +x "${MACOS_DIR}/UpsclrApp" "${MACOS_DIR}/upsclr"

echo "==> Embedding Sparkle.framework from ${SPARKLE_FW}..."
cp -R "${SPARKLE_FW}" "${FRAMEWORKS_DIR}/Sparkle.framework"

# Ensure UpsclrApp resolves @rpath/Sparkle.framework inside Contents/Frameworks
if ! otool -l "${MACOS_DIR}/UpsclrApp" | grep -q "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "${MACOS_DIR}/UpsclrApp"
fi

# Stamp actual installed macOS SDK version on the GUI binary so macOS 26+/27 enables native Liquid Glass
# while keeping minimum deployment target at macOS 15.0.
SDK_VER="$(xcrun --show-sdk-version 2>/dev/null || true)"
if [[ -n "${SDK_VER}" && -x /usr/bin/vtool ]]; then
    /usr/bin/vtool -set-build-version macos 15.0 "${SDK_VER}" -replace \
        -output "${MACOS_DIR}/UpsclrApp" "${MACOS_DIR}/UpsclrApp"
fi

cp "Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
cp "Resources/Skill/SKILL.md" "${RESOURCES_DIR}/Skill/SKILL.md"
cp "Resources/Models/manifest.json" "${RESOURCES_DIR}/Models/manifest.json"
cp -R Resources/Models/*.mlmodelc "${RESOURCES_DIR}/Models/"

echo "==> Generating bundled shell completions..."
"${CLI_BIN}" completions print zsh > "${RESOURCES_DIR}/completions/_upsclr"
"${CLI_BIN}" completions print bash > "${RESOURCES_DIR}/completions/upsclr.bash"
"${CLI_BIN}" completions print fish > "${RESOURCES_DIR}/completions/upsclr.fish"
test -s "${RESOURCES_DIR}/completions/_upsclr"
test -s "${RESOURCES_DIR}/completions/upsclr.bash"
test -s "${RESOURCES_DIR}/completions/upsclr.fish"

echo "==> Ad-hoc code signing ${APP_BUNDLE} (nested Sparkle XPC/Updater inside-out)..."
SPARKLE_B="${FRAMEWORKS_DIR}/Sparkle.framework/Versions/B"
for nested in \
    "${SPARKLE_B}/XPCServices/Installer.xpc" \
    "${SPARKLE_B}/XPCServices/Downloader.xpc" \
    "${SPARKLE_B}/Autoupdate" \
    "${SPARKLE_B}/Updater.app" \
    "${FRAMEWORKS_DIR}/Sparkle.framework"
do
    if [[ -e "${nested}" ]]; then
        codesign --force --sign - "${nested}"
    fi
done
codesign --force --sign - "${MACOS_DIR}/upsclr"
codesign --force --sign - "${MACOS_DIR}/UpsclrApp"
codesign --force --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

SIZE="$(du -sh "${APP_BUNDLE}" | awk '{print $1}')"
echo "==> Done: ${APP_BUNDLE} (${SIZE})"
