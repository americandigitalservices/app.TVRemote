#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="DansTVRemote"
REPO_SLUG="americandigitalservices/app.TVRemote"
VERSION="${1:-1.0.0}"
TAG="v${VERSION}"
TEAM_ID="${TEAM_ID:-9ZXF22A8H2}"
NOTARY_PROFILE="${NOTARY_PROFILE:-notary-profile}"
SPARKLE_ACCOUNT="${SPARKLE_ACCOUNT:-american-digital-services}"

semver_to_build_number() {
    local v="${1#v}"
    v="${v%%-*}"
    local major minor patch
    IFS='.' read -r major minor patch <<< "$v"
    major="${major:-0}"
    minor="${minor:-0}"
    patch="${patch:-0}"
    echo $(( 10#$major * 10000 + 10#$minor * 100 + 10#$patch ))
}

BUILD_NUMBER="${BUILD_NUMBER:-$(semver_to_build_number "$VERSION")}"

DIST_DIR="dist"
DMG_FINAL="${DIST_DIR}/${APP_NAME}-${VERSION}.dmg"
DMG_BASENAME="$(basename "$DMG_FINAL")"
SHA_FILE="${DMG_FINAL}.sha256"
APPCAST_FILE="${DIST_DIR}/appcast.xml"

if ! command -v gh >/dev/null 2>&1; then
    echo "Error: GitHub CLI ('gh') is required. Install with: brew install gh" >&2
    exit 1
fi

if ! gh auth status >/dev/null 2>&1; then
    echo "Error: GitHub CLI is not authenticated. Run: gh auth login" >&2
    exit 1
fi

if [ ! -f "$DMG_FINAL" ]; then
    echo "Release DMG not found at ${DMG_FINAL}; building notarized release first..."
    TEAM_ID="$TEAM_ID" RELEASE=1 NOTARIZE=1 NOTARY_PROFILE="$NOTARY_PROFILE" ./build_dmg.sh "$VERSION"
fi

echo "1) Verifying notarization staple on ${DMG_FINAL}..."
if ! xcrun stapler validate "$DMG_FINAL"; then
    echo "Error: ${DMG_FINAL} is not notarized/stapled. Run 'make release VERSION=${VERSION}' first." >&2
    exit 1
fi

echo "2) Generating SHA-256 checksum..."
(cd "$DIST_DIR" && shasum -a 256 "$DMG_BASENAME" > "$(basename "$SHA_FILE")")
cat "$SHA_FILE"

echo "3) Signing DMG with Sparkle EdDSA key and generating appcast.xml..."
SIGN_UPDATE="DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
if [ ! -x "$SIGN_UPDATE" ]; then
    echo "Resolving Sparkle package tools..."
    xcodebuild -resolvePackageDependencies -project DansTVRemote.xcodeproj -scheme DansTVRemote -derivedDataPath DerivedData >/dev/null
fi
if [ ! -x "$SIGN_UPDATE" ]; then
    echo "Error: Sparkle sign_update tool not found at ${SIGN_UPDATE}" >&2
    exit 1
fi

ED_SIGNATURE="$("$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" -p "$DMG_FINAL")"
"$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" --verify "$DMG_FINAL" "$ED_SIGNATURE"
DMG_BYTES="$(stat -f%z "$DMG_FINAL")"
PUB_DATE="$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")"

cat > "$APPCAST_FILE" << EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Dan's TV Remote</title>
    <link>https://github.com/${REPO_SLUG}</link>
    <description>Most recent changes with links to updates.</description>
    <language>en</language>
    <item>
      <title>Version ${VERSION}</title>
      <pubDate>${PUB_DATE}</pubDate>
      <sparkle:version>${BUILD_NUMBER}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>https://github.com/${REPO_SLUG}/releases/tag/${TAG}</sparkle:releaseNotesLink>
      <enclosure url="https://github.com/${REPO_SLUG}/releases/download/${TAG}/${DMG_BASENAME}" length="${DMG_BYTES}" type="application/octet-stream" sparkle:edSignature="${ED_SIGNATURE}" />
    </item>
  </channel>
</rss>
EOF
echo "Generated ${APPCAST_FILE} (version=${VERSION}, build=${BUILD_NUMBER}, bytes=${DMG_BYTES})"

echo "4) Ensuring git tag ${TAG} is pushed to origin..."
if ! git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null 2>&1; then
    if [ -n "$(git status --porcelain)" ]; then
        echo "Warning: working tree has uncommitted changes; tagging current HEAD as ${TAG}." >&2
    fi
    git tag -a "$TAG" -m "Release ${TAG}"
fi
git push origin HEAD
git push origin "$TAG"

echo "5) Publishing GitHub Release ${TAG} (DMG + SHA-256 + appcast.xml)..."
if gh release view "$TAG" >/dev/null 2>&1; then
    echo "Release ${TAG} already exists; uploading/replacing assets..."
    gh release upload "$TAG" "$DMG_FINAL" "$SHA_FILE" "$APPCAST_FILE" --clobber
else
    gh release create "$TAG" "$DMG_FINAL" "$SHA_FILE" "$APPCAST_FILE" \
        --title "Dan's TV Remote ${TAG}" \
        --generate-notes
fi

RELEASE_URL="$(gh release view "$TAG" --json url -q .url)"
echo ""
echo "Published! ${RELEASE_URL}"
echo "Sparkle appcast: https://github.com/${REPO_SLUG}/releases/latest/download/appcast.xml"
