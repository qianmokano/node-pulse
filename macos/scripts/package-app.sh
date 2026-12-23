#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DIST_DIR="${DIST_DIR:-${MACOS_DIR}/dist}"
APP_BUNDLE="${DIST_DIR}/NodePulse.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_BIN_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${MACOS_DIR}"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/NodePulse"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: compiled binary not found at ${BIN_PATH}" >&2
  exit 1
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_BIN_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_BIN_DIR}/NodePulse"
chmod 0755 "${MACOS_BIN_DIR}/NodePulse"
cp "${MACOS_DIR}/Resources/Info.plist.template" "${CONTENTS_DIR}/Info.plist"
cp "${MACOS_DIR}/Resources/Compiled/Assets.car" "${MACOS_DIR}/Resources/Compiled/AppIcon.icns" "${RESOURCES_DIR}/"

# Set CODESIGN_IDENTITY to a "Developer ID Application" certificate for a build that can be notarized.
# Without it the app gets an ad hoc signature, which is enough for local use.
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  codesign --force --options runtime --timestamp \
    --entitlements "${MACOS_DIR}/Resources/NodePulse.entitlements" \
    --sign "${CODESIGN_IDENTITY}" "${APP_BUNDLE}"
else
  codesign --force --sign - "${APP_BUNDLE}"
fi
codesign --verify --strict "${APP_BUNDLE}"

echo "Packaged ${APP_BUNDLE}"
