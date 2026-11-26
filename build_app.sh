#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

echo "Building AppleTVRemote (release)..."
swift build -c release

APP_DIR="AppleTVRemote.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp .build/release/AppleTVRemote "$APP_DIR/Contents/MacOS/AppleTVRemote"

cat > "$APP_DIR/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>AppleTVRemote</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.AppleTVRemote</string>
    <key>CFBundleName</key>
    <string>Apple TV Remote</string>
    <key>CFBundleDisplayName</key>
    <string>Apple TV Remote</string>
    <key>CFBundleVersion</key>
    <string>1.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Apple TV Remote needs local network access to discover and control Apple TVs on your Wi-Fi.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_companion-link._tcp</string>
        <string>_airplay._tcp</string>
    </array>
</dict>
</plist>
EOF

echo "Packaged standalone native app at: $(pwd)/$APP_DIR"
