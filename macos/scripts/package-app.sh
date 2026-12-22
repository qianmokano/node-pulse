#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DIST_DIR="${MACOS_DIR}/dist"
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

# Ad-hoc local signature so Keychain and Apple Events work cleanly without Xcode archive
codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1 || true

echo "Packaged ${APP_BUNDLE}"
