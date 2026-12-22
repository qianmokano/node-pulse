#!/usr/bin/env bash
set -euo pipefail

# Builds a signed and notarized NodePulse.app on this Mac.
# Usage:
#   ./scripts/release-app.sh             Build, sign and notarize only
#   ./scripts/release-app.sh --publish   Also create the GitHub release
#
# Needs a "Developer ID Application" certificate in the keychain and notarization credentials saved
# with `xcrun notarytool store-credentials`. See CONTRIBUTING.md.

MACOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROFILE="${NOTARY_PROFILE:-nodepulse-notary}"
REPO="qianmokano/node-pulse"
# Separate from dist/, which may hold a running development build.
export DIST_DIR="${MACOS_DIR}/build/release"
APP="${DIST_DIR}/NodePulse.app"

fail() {
  echo "Error: $*" >&2
  exit 1
}

PUBLISH=false
case "${1:-}" in
  "") ;;
  --publish) PUBLISH=true ;;
  *) fail "unknown option $1" ;;
esac

cd "${MACOS_DIR}"
VERSION="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist.template)"
TAG="app-v${VERSION}"
ARCHIVE="NodePulse-${VERSION}.zip"

if "${PUBLISH}"; then
  [[ -z "$(git status --porcelain)" ]] || fail "commit or stash your changes first"
  COMMIT="$(git rev-parse HEAD)"
  [[ "$(gh api "repos/${REPO}/commits/main" -q .sha)" == "${COMMIT}" ]] \
    || fail "HEAD is not the latest commit of main on GitHub"
  if gh release view "${TAG}" -R "${REPO}" >/dev/null 2>&1; then
    fail "release ${TAG} already exists, increase the version first"
  fi
fi

if [[ -z "${CODESIGN_IDENTITY:-}" ]]; then
  CODESIGN_IDENTITY="$(security find-identity -v -p codesigning \
    | awk '/Developer ID Application/ && !id {id = $2} END {print id}')"
  [[ -n "${CODESIGN_IDENTITY}" ]] || fail "no Developer ID Application certificate in the keychain"
fi
export CODESIGN_IDENTITY

xcrun notarytool history --keychain-profile "${PROFILE}" >/dev/null \
  || fail "cannot use notarization profile ${PROFILE}"

swift test
rm -rf "${DIST_DIR}"
./scripts/package-app.sh

ditto -c -k --keepParent "${APP}" "${DIST_DIR}/submission.zip"
xcrun notarytool submit "${DIST_DIR}/submission.zip" --keychain-profile "${PROFILE}" \
  --wait --timeout 40m --output-format json > "${DIST_DIR}/notary.json" || true
STATUS="$(plutil -extract status raw "${DIST_DIR}/notary.json" 2>/dev/null || true)"
if [[ "${STATUS}" != "Accepted" ]]; then
  cat "${DIST_DIR}/notary.json" >&2
  if ID="$(plutil -extract id raw "${DIST_DIR}/notary.json" 2>/dev/null)"; then
    xcrun notarytool log "${ID}" --keychain-profile "${PROFILE}" >&2 || true
  fi
  fail "notarization was not accepted"
fi

xcrun stapler staple "${APP}"
codesign --verify --strict --check-notarization -R="notarized" "${APP}"
rm "${DIST_DIR}/submission.zip"
ditto -c -k --keepParent "${APP}" "${DIST_DIR}/${ARCHIVE}"
(cd "${DIST_DIR}" && shasum -a 256 "${ARCHIVE}" > "${ARCHIVE}.sha256")
echo "Notarized ${DIST_DIR}/${ARCHIVE}"

if "${PUBLISH}"; then
  gh release create "${TAG}" "${DIST_DIR}/${ARCHIVE}" "${DIST_DIR}/${ARCHIVE}.sha256" \
    -R "${REPO}" --target "${COMMIT}" --title "NodePulse ${VERSION}" \
    --notes "Requires macOS 27 or later. See [CHANGELOG.md](https://github.com/${REPO}/blob/${TAG}/CHANGELOG.md) for changes."
fi
