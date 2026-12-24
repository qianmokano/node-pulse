#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DIST_DIR="${DIST_DIR:-${MACOS_DIR}/dist}"
APP_BUNDLE="${DIST_DIR}/NodePulse.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_BIN_DIR="${CONTENTS_DIR}/MacOS"
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${MACOS_DIR}"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
BIN_PATH="${BIN_DIR}/NodePulse"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: compiled binary not found at ${BIN_PATH}" >&2
  exit 1
fi

SPARKLE_FRAMEWORK="${BIN_DIR}/Sparkle.framework"
if [[ ! -d "${SPARKLE_FRAMEWORK}" ]]; then
  SPARKLE_FRAMEWORK="$(find "${MACOS_DIR}/.build/artifacts" -type d -name Sparkle.framework -print -quit 2>/dev/null || true)"
fi
if [[ -z "${SPARKLE_FRAMEWORK}" || ! -d "${SPARKLE_FRAMEWORK}" ]]; then
  echo "Error: Sparkle.framework not found; run swift build -c release first" >&2
  exit 1
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_BIN_DIR}" "${FRAMEWORKS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_BIN_DIR}/NodePulse"
chmod 0755 "${MACOS_BIN_DIR}/NodePulse"
if ! otool -l "${MACOS_BIN_DIR}/NodePulse" | grep -q '@executable_path/\.\./Frameworks'; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "${MACOS_BIN_DIR}/NodePulse"
fi
cp "${MACOS_DIR}/Resources/Info.plist.template" "${CONTENTS_DIR}/Info.plist"
cp "${MACOS_DIR}/Resources/Compiled/Assets.car" "${MACOS_DIR}/Resources/Compiled/AppIcon.icns" "${RESOURCES_DIR}/"
# The app and NodePulseCore both look up strings in the main bundle.
for catalog in Localizable InfoPlist; do
  xcrun xcstringstool compile "${MACOS_DIR}/Resources/${catalog}.xcstrings" --output-directory "${RESOURCES_DIR}"
done
# ditto keeps Sparkle.framework's version symlinks and executable permissions intact.
ditto "${SPARKLE_FRAMEWORK}" "${FRAMEWORKS_DIR}/Sparkle.framework"

sign_code() {
  if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "${CODESIGN_IDENTITY}" "$1"
  else
    codesign --force --sign - "$1"
  fi
}

SPARKLE_DEST="${FRAMEWORKS_DIR}/Sparkle.framework"
for xpc in "${SPARKLE_DEST}/Versions/B/XPCServices/"*.xpc; do
  if [[ -d "${xpc}" ]]; then
    sign_code "${xpc}"
  fi
done
sign_code "${SPARKLE_DEST}/Versions/B/Updater.app"
sign_code "${SPARKLE_DEST}/Versions/B/Autoupdate"
sign_code "${SPARKLE_DEST}"

# Set CODESIGN_IDENTITY to a "Developer ID Application" certificate for a build that can be notarized.
# Without it the app gets an ad hoc signature, which is enough for local use.
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  codesign --force --options runtime --timestamp \
    --entitlements "${MACOS_DIR}/Resources/NodePulse.entitlements" \
    --sign "${CODESIGN_IDENTITY}" "${APP_BUNDLE}"
else
  codesign --force --sign - "${APP_BUNDLE}"
fi
codesign --verify --strict --deep "${APP_BUNDLE}"

echo "Packaged ${APP_BUNDLE}"
