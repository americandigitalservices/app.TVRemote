#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

TEAM_ID="${TEAM_ID:-9ZXF22A8H2}"
VERSION="${VERSION:-1.0.0}"
RELEASE="${RELEASE:-0}"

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

if [ "${1:-}" = "--release" ]; then
    RELEASE=1
fi

if [ "$RELEASE" = "1" ]; then
    ARCHIVE_PATH="DerivedData/DansTVRemote.xcarchive"
    EXPORT_DIR="DerivedData/Export-DeveloperID"
    rm -rf "$ARCHIVE_PATH" "$EXPORT_DIR"

    echo "Archiving DansTVRemote via Xcode (Release, Developer ID)..."
    xcodebuild \
        -project DansTVRemote.xcodeproj \
        -scheme DansTVRemote \
        -configuration Release \
        -derivedDataPath DerivedData \
        -archivePath "$ARCHIVE_PATH" \
        DEVELOPMENT_TEAM="$TEAM_ID" \
        MARKETING_VERSION="$VERSION" \
        CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
        ENABLE_HARDENED_RUNTIME=YES \
        -allowProvisioningUpdates \
        archive

    echo "Exporting Developer ID signed DansTVRemote.app..."
    xcodebuild \
        -exportArchive \
        -archivePath "$ARCHIVE_PATH" \
        -exportPath "$EXPORT_DIR" \
        -exportOptionsPlist Resources/ExportOptions-DeveloperID.plist \
        -allowProvisioningUpdates

    rm -rf DansTVRemote.app AppleTVRemote.app
    cp -R "${EXPORT_DIR}/DansTVRemote.app" ./DansTVRemote.app

    echo "Verifying strict deep code signature..."
    codesign --verify --deep --strict --verbose=2 DansTVRemote.app
else
    echo "Building DansTVRemote via Xcode (Release, signed for local run)..."
    xcodebuild \
        -project DansTVRemote.xcodeproj \
        -scheme DansTVRemote \
        -configuration Release \
        -derivedDataPath DerivedData \
        DEVELOPMENT_TEAM="$TEAM_ID" \
        MARKETING_VERSION="$VERSION" \
        CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
        -allowProvisioningUpdates \
        build

    rm -rf DansTVRemote.app AppleTVRemote.app
    cp -R DerivedData/Build/Products/Release/DansTVRemote.app ./DansTVRemote.app
fi

echo "Signature details:"
codesign -dvv DansTVRemote.app 2>&1 | grep -E "Identifier=|Authority=|TeamIdentifier=|Signature=|Timestamp=" || true
echo "Built and signed: $(pwd)/DansTVRemote.app"
