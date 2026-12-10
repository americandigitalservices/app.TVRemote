#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

echo "Building DansTVRemote via Xcode (Release, signed for local run)..."
xcodebuild \
    -project DansTVRemote.xcodeproj \
    -scheme DansTVRemote \
    -configuration Release \
    -derivedDataPath DerivedData \
    -allowProvisioningUpdates \
    build

rm -rf DansTVRemote.app AppleTVRemote.app
cp -R DerivedData/Build/Products/Release/DansTVRemote.app ./DansTVRemote.app

echo "Verifying code signature..."
codesign -dvv DansTVRemote.app 2>&1 | grep -E "Identifier=|Authority=|TeamIdentifier=|Signature=" || true
echo "Built and signed: $(pwd)/DansTVRemote.app"
