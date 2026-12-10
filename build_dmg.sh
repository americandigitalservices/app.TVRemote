#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="DansTVRemote"
VOL_NAME="Dan's TV Remote"
VERSION="${1:-1.0.0}"
TEAM_ID="${TEAM_ID:-9ZXF22A8H2}"
RELEASE="${RELEASE:-0}"
NOTARIZE="${NOTARIZE:-0}"
NOTARY_PROFILE="${NOTARY_PROFILE:-DansTVRemote-Notary}"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"

DIST_DIR="dist"
DMG_FINAL="${DIST_DIR}/${APP_NAME}-${VERSION}.dmg"
DMG_RW="${DIST_DIR}/${APP_NAME}-${VERSION}-rw.dmg"
STAGING_DIR="${DIST_DIR}/dmg-staging"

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

# Prefer Developer ID Application automatically if available in Keychain
if [ -z "$SIGN_IDENTITY" ]; then
    DEV_ID="$(find_identity "Developer ID Application:")"
    if [ -n "$DEV_ID" ]; then
        SIGN_IDENTITY="$DEV_ID"
        RELEASE=1
    elif [ "$RELEASE" = "1" ] || [ "$NOTARIZE" = "1" ]; then
        echo "Error: Live release/notarization requires a 'Developer ID Application' certificate for team ${TEAM_ID}." >&2
        echo "Install one in Xcode -> Settings -> Accounts -> Manage Certificates -> '+' -> Developer ID Application." >&2
        exit 1
    else
        SIGN_IDENTITY="$(find_identity "Apple Development:")"
        echo "Note: No 'Developer ID Application' cert found; signing local-only DMG with: ${SIGN_IDENTITY}"
    fi
fi

if [ -z "$SIGN_IDENTITY" ]; then
    echo "Error: No valid code signing identity found in Keychain." >&2
    exit 1
fi

echo "1) Building signed ${APP_NAME}.app (RELEASE=${RELEASE})..."
TEAM_ID="$TEAM_ID" RELEASE="$RELEASE" SIGN_IDENTITY="$SIGN_IDENTITY" ./build_app.sh

echo "2) Preparing DMG staging folder..."
rm -rf "$STAGING_DIR" "$DMG_RW" "$DMG_FINAL"
mkdir -p "$STAGING_DIR"
cp -R "${APP_NAME}.app" "$STAGING_DIR/"
ln -s /Applications "$STAGING_DIR/Applications"

if [ -f "Resources/DMGVolumeIcon.icns" ]; then
    cp "Resources/DMGVolumeIcon.icns" "$STAGING_DIR/.VolumeIcon.icns"
fi

echo "3) Creating writable DMG..."
hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDRW \
    "$DMG_RW"

MOUNT_POINT="/Volumes/${VOL_NAME}"
if [ -d "$MOUNT_POINT" ]; then
    hdiutil detach "$MOUNT_POINT" -force >/dev/null 2>&1 || true
fi

echo "4) Mounting DMG to apply volume icon and Finder layout..."
hdiutil attach "$DMG_RW" -readwrite -noverify -noautoopen -mountpoint "$MOUNT_POINT"

if [ -f "${MOUNT_POINT}/.VolumeIcon.icns" ]; then
    SetFile -c icnC "${MOUNT_POINT}/.VolumeIcon.icns" || true
    SetFile -a C "$MOUNT_POINT" || true
fi

# Configure clean drag-to-Applications Finder window layout (best-effort)
osascript << EOF || true
tell application "Finder"
    tell disk "${VOL_NAME}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 140, 740, 460}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 104
        set position of item "${APP_NAME}.app" of container window to {150, 155}
        set position of item "Applications" of container window to {390, 155}
        close
        open
        update without registering applications
        delay 1
        close
    end tell
end tell
EOF

sync
hdiutil detach "$MOUNT_POINT"

echo "5) Compressing to final UDZO DMG..."
hdiutil convert "$DMG_RW" -format UDZO -imagekey zlib-level=9 -o "$DMG_FINAL"
rm -rf "$DMG_RW" "$STAGING_DIR"

# Also apply our custom DMG disk icon to the .dmg file itself in Finder
if [ -f "Resources/DMGVolumeIcon.icns" ]; then
    swift - << SWIFT || true
import AppKit
let icon = NSImage(contentsOfFile: "Resources/DMGVolumeIcon.icns")!
NSWorkspace.shared.setIcon(icon, forFile: "${DMG_FINAL}", options: [])
SWIFT
fi

echo "6) Signing DMG with: ${SIGN_IDENTITY}..."
if [ "$RELEASE" = "1" ]; then
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG_FINAL"
else
    codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$DMG_FINAL"
fi
codesign --verify --verbose=2 "$DMG_FINAL"
codesign -dvv "$DMG_FINAL" 2>&1 | grep -E "Identifier=|Authority=|TeamIdentifier=|Format=|Timestamp=" || true

if [ "$NOTARIZE" = "1" ]; then
    echo "7) Submitting DMG to Apple Notary Service (profile: ${NOTARY_PROFILE})..."
    if ! xcrun notarytool submit "$DMG_FINAL" --keychain-profile "$NOTARY_PROFILE" --wait; then
        echo "" >&2
        echo "Notarization failed. If '${NOTARY_PROFILE}' is not saved in Keychain yet, run once:" >&2
        echo "  xcrun notarytool store-credentials \"${NOTARY_PROFILE}\" --apple-id \"you@example.com\" --team-id \"${TEAM_ID}\" --password \"<app-specific-password>\"" >&2
        exit 1
    fi

    echo "8) Stapling notarization ticket to DMG..."
    xcrun stapler staple "$DMG_FINAL"
    xcrun stapler validate "$DMG_FINAL"
    spctl -a -t open --context context:primary-signature -v "$DMG_FINAL" || true
fi

ls -lh "$DMG_FINAL"
echo "Done! Signed DMG ready at: $(pwd)/${DMG_FINAL}"
