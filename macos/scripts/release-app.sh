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
SPARKLE_ARCHIVES_DIR="${SPARKLE_ARCHIVES_DIR:-${MACOS_DIR}/build/sparkle}"

PUBLIC_KEY="$(plutil -extract SUPublicEDKey raw Resources/Info.plist.template 2>/dev/null || true)"
if [[ -z "${PUBLIC_KEY}" || "${PUBLIC_KEY}" == *"REPLACE"* ]]; then
  fail "SUPublicEDKey is not configured; run Sparkle's generate_keys once and put the public key in macos/Resources/Info.plist.template"
fi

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

GENERATE_APPCAST="$(find "${MACOS_DIR}/.build/artifacts" -type f -name generate_appcast -perm -111 -print -quit 2>/dev/null || true)"
if [[ -z "${GENERATE_APPCAST}" ]]; then
  fail "Sparkle tools not found; run swift build in macos/ first"
fi
mkdir -p "${SPARKLE_ARCHIVES_DIR}"
cp "${DIST_DIR}/${ARCHIVE}" "${SPARKLE_ARCHIVES_DIR}/${ARCHIVE}"
"${GENERATE_APPCAST}" \
  --download-url-prefix "https://github.com/${REPO}/releases/download/${TAG}/" \
  --link "https://github.com/${REPO}/releases" \
  --maximum-deltas 0 \
  "${SPARKLE_ARCHIVES_DIR}"
# generate_appcast applies the prefix to older archives too, but each one is in the release of its own version.
sed -i '' -E 's|/app-v[^/"]+/NodePulse-([^/"]+)\.zip"|/app-v\1/NodePulse-\1.zip"|' "${SPARKLE_ARCHIVES_DIR}/appcast.xml"
if ! grep -q 'sparkle:edSignature="' "${SPARKLE_ARCHIVES_DIR}/appcast.xml"; then
  fail "generated appcast.xml is not signed; SUPublicEDKey must match the Sparkle key in your keychain"
fi
cp "${SPARKLE_ARCHIVES_DIR}/appcast.xml" "${DIST_DIR}/appcast.xml"
echo "Notarized ${DIST_DIR}/${ARCHIVE}"
echo "Generated ${DIST_DIR}/appcast.xml"

if "${PUBLISH}"; then
  gh release create "${TAG}" "${DIST_DIR}/${ARCHIVE}" "${DIST_DIR}/${ARCHIVE}.sha256" "${DIST_DIR}/appcast.xml" \
    -R "${REPO}" --target "${COMMIT}" --title "NodePulse ${VERSION}" \
    --notes "Requires macOS 27 or later. See [CHANGELOG.md](https://github.com/${REPO}/blob/${TAG}/CHANGELOG.md) for changes."
fi
