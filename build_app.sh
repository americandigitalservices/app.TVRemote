#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

echo "Building AppleTVRemote via Xcode (Release, signed for local run)..."
xcodebuild \
    -project AppleTVRemote.xcodeproj \
    -scheme AppleTVRemote \
    -configuration Release \
    -derivedDataPath DerivedData \
    -allowProvisioningUpdates \
    build

rm -rf AppleTVRemote.app
cp -R DerivedData/Build/Products/Release/AppleTVRemote.app ./AppleTVRemote.app

echo "Verifying code signature..."
codesign -dvv AppleTVRemote.app 2>&1 | grep -E "Identifier=|Authority=|TeamIdentifier=|Signature=" || true
echo "Built and signed: $(pwd)/AppleTVRemote.app"
