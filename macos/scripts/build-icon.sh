#!/usr/bin/env bash
set -euo pipefail

# Compiles Resources/AppIcon.icon into Resources/Compiled. Needs the full Xcode, not only the command
# line tools, so the output is committed and package-app.sh just copies it.

MACOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT_DIR="${MACOS_DIR}/Resources/Compiled"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

xcrun actool "${MACOS_DIR}/Resources/AppIcon.icon" \
  --compile "${WORK_DIR}" \
  --app-icon AppIcon \
  --platform macosx \
  --target-device mac \
  --minimum-deployment-target 27.0 \
  --output-partial-info-plist "${WORK_DIR}/partial.plist" \
  --output-format human-readable-text --errors --warnings

mkdir -p "${OUTPUT_DIR}"
cp "${WORK_DIR}/Assets.car" "${WORK_DIR}/AppIcon.icns" "${OUTPUT_DIR}/"
echo "Compiled icon into ${OUTPUT_DIR}"
