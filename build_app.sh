#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

TEAM_ID="${TEAM_ID:-9ZXF22A8H2}"
RELEASE="${RELEASE:-0}"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"

if [ "${1:-}" = "--release" ]; then
    RELEASE=1
fi

find_identity() {
    local prefix="$1"
    local match=""
    if [ -n "$TEAM_ID" ]; then
        match="$(security find-identity -v -p codesigning | grep -F "$prefix" | grep -F "($TEAM_ID)" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
    fi
    if [ -z "$match" ]; then
        match="$(security find-identity -v -p codesigning | grep -F "$prefix" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
    fi
    printf '%s' "$match"
}

if [ "$RELEASE" = "1" ]; then
    if [ -z "$SIGN_IDENTITY" ]; then
        SIGN_IDENTITY="$(find_identity "Developer ID Application:")"
    fi
    if [ -z "$SIGN_IDENTITY" ]; then
        echo "Error: No 'Developer ID Application' certificate found in Keychain for team ${TEAM_ID}." >&2
        echo "Create one in Xcode -> Settings -> Accounts -> Manage Certificates -> '+' -> Developer ID Application." >&2
        exit 1
    fi
    echo "Building DansTVRemote via Xcode (Release, Developer ID signed for distribution)..."
    xcodebuild \
        -project DansTVRemote.xcodeproj \
        -scheme DansTVRemote \
        -configuration Release \
        -derivedDataPath DerivedData \
        DEVELOPMENT_TEAM="$TEAM_ID" \
        CODE_SIGN_STYLE=Manual \
        CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
        OTHER_CODE_SIGN_FLAGS="--timestamp" \
        ENABLE_HARDENED_RUNTIME=YES \
        build
else
    echo "Building DansTVRemote via Xcode (Release, signed for local run)..."
    xcodebuild \
        -project DansTVRemote.xcodeproj \
        -scheme DansTVRemote \
        -configuration Release \
        -derivedDataPath DerivedData \
        DEVELOPMENT_TEAM="$TEAM_ID" \
        -allowProvisioningUpdates \
        build
fi

rm -rf DansTVRemote.app AppleTVRemote.app
cp -R DerivedData/Build/Products/Release/DansTVRemote.app ./DansTVRemote.app

if [ "$RELEASE" = "1" ]; then
    echo "Re-signing app bundle with Hardened Runtime + secure timestamp..."
    codesign --force --deep --options runtime --timestamp \
        --entitlements Resources/DansTVRemote.entitlements \
        --sign "$SIGN_IDENTITY" \
        DansTVRemote.app
    codesign --verify --deep --strict --verbose=2 DansTVRemote.app
fi

echo "Verifying code signature..."
codesign -dvv DansTVRemote.app 2>&1 | grep -E "Identifier=|Authority=|TeamIdentifier=|Signature=|Timestamp=" || true
echo "Built and signed: $(pwd)/DansTVRemote.app"
