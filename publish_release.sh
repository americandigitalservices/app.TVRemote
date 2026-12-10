#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="DansTVRemote"
VERSION="${1:-1.0.0}"
TAG="v${VERSION}"
TEAM_ID="${TEAM_ID:-9ZXF22A8H2}"
NOTARY_PROFILE="${NOTARY_PROFILE:-notary-profile}"

DIST_DIR="dist"
DMG_FINAL="${DIST_DIR}/${APP_NAME}-${VERSION}.dmg"
SHA_FILE="${DMG_FINAL}.sha256"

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
(cd "$DIST_DIR" && shasum -a 256 "$(basename "$DMG_FINAL")" > "$(basename "$SHA_FILE")")
cat "$SHA_FILE"

echo "3) Ensuring git tag ${TAG} is pushed to origin..."
if ! git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null 2>&1; then
    if [ -n "$(git status --porcelain)" ]; then
        echo "Warning: working tree has uncommitted changes; tagging current HEAD as ${TAG}." >&2
    fi
    git tag -a "$TAG" -m "Release ${TAG}"
fi
git push origin HEAD
git push origin "$TAG"

echo "4) Publishing GitHub Release ${TAG}..."
if gh release view "$TAG" >/dev/null 2>&1; then
    echo "Release ${TAG} already exists; uploading/replacing assets..."
    gh release upload "$TAG" "$DMG_FINAL" "$SHA_FILE" --clobber
else
    gh release create "$TAG" "$DMG_FINAL" "$SHA_FILE" \
        --title "Dan's TV Remote ${TAG}" \
        --generate-notes
fi

RELEASE_URL="$(gh release view "$TAG" --json url -q .url)"
echo ""
echo "Published! ${RELEASE_URL}"
