#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT_DIR"

BUNDLE_ID="${BUNDLE_ID:-com.americandigitalservices.DansTVRemote}"
TEAM_ID="${TEAM_ID:-9ZXF22A8H2}"
CONFIG="${CONFIGURATION:-Release}"
DEVICE_FILTER="${DEVICE:-}"
LAUNCH="${LAUNCH:-1}"

if ! command -v xcodegen >/dev/null 2>&1; then
    echo "Error: xcodegen is required (brew install xcodegen)" >&2
    exit 1
fi

echo "==> Generating Xcode project..."
xcodegen generate >/dev/null

echo "==> Discovering reachable iOS developer devices on local network / USB..."
TMP_JSON="$(mktemp -t devicectl.XXXXXX.json)"
trap 'rm -f "$TMP_JSON"' EXIT

xcrun devicectl list devices --json-output "$TMP_JSON" >/dev/null

TARGETS="$(python3 - "$TMP_JSON" "$DEVICE_FILTER" <<'PY'
import json, sys

path = sys.argv[1]
filt = sys.argv[2].strip().lower()
data = json.load(open(path))
devices = data.get("result", {}).get("devices", [])

matched = []
for d in devices:
    hw = d.get("hardwareProperties", {})
    cp = d.get("connectionProperties", {})
    dp = d.get("deviceProperties", {})

    if hw.get("reality") != "physical":
        continue
    if hw.get("platform") != "iOS":
        continue
    if cp.get("pairingState") != "paired":
        continue
    if cp.get("tunnelState") == "unavailable":
        continue
    if dp.get("developerModeStatus") != "enabled":
        continue

    ident = d.get("identifier", "")
    udid = hw.get("udid", "")
    name = dp.get("name", "iOS Device")
    model = hw.get("marketingName") or hw.get("productType") or "iOS"
    transport = cp.get("transportType", "unknown")

    if filt:
        haystack = f"{name} {udid} {ident} {model}".lower()
        if filt not in haystack:
            continue

    matched.append((ident, udid, name, model, transport))

for ident, udid, name, model, transport in matched:
    print(f"{ident}\t{udid}\t{name}\t{model}\t{transport}")
PY
)"

if [[ -z "$TARGETS" ]]; then
    echo "No reachable paired iOS developer devices found${DEVICE_FILTER:+ matching '$DEVICE_FILTER'}." >&2
    echo "Ensure your iPhone/iPad is unlocked on the same Wi-Fi (or connected via USB), paired in Xcode, and has Developer Mode enabled." >&2
    echo "" >&2
    xcrun devicectl list devices >&2 || true
    exit 1
fi

echo "Target device(s):"
FIRST_UDID=""
while IFS=$'\t' read -r ident udid name model transport; do
    [[ -z "$FIRST_UDID" ]] && FIRST_UDID="$udid"
    echo "  • $name ($model) [$transport] — $udid"
done <<< "$TARGETS"

build_for_destination() {
    local dest="$1"
    xcodebuild \
        -project DansTVRemote.xcodeproj \
        -scheme DansTVRemoteiOS \
        -configuration "$CONFIG" \
        -destination "$dest" \
        -derivedDataPath DerivedData \
        DEVELOPMENT_TEAM="$TEAM_ID" \
        -allowProvisioningUpdates \
        -allowProvisioningDeviceRegistration \
        build
}

profile_contains_udid() {
    local app_path="$1"
    local udid="$2"
    local prof="$app_path/embedded.mobileprovision"
    [[ -f "$prof" ]] || return 1
    security cms -D -i "$prof" 2>/dev/null | grep -q "$udid"
}

echo ""
echo "==> Building signed DansTVRemoteiOS ($CONFIG)..."
build_for_destination "id=$FIRST_UDID"

APP_PATH="$ROOT_DIR/DerivedData/Build/Products/${CONFIG}-iphoneos/DansTVRemote.app"
if [[ ! -d "$APP_PATH" ]]; then
    echo "Error: Built iOS app not found at $APP_PATH" >&2
    exit 1
fi

# Ensure every target device UDID is included in the embedded provisioning profile;
# if a cached wildcard profile is missing a newer device (e.g. an iPad), ask Xcode
# to refresh provisioning against that specific device ID before installing.
while IFS=$'\t' read -r ident udid name model transport; do
    [[ -z "$udid" ]] && continue
    if ! profile_contains_udid "$APP_PATH" "$udid"; then
        echo "==> Refreshing provisioning profile to include $name ($udid)..."
        build_for_destination "id=$udid"
    fi
done <<< "$TARGETS"

DEPLOYED=0
FAILED=0
while IFS=$'\t' read -r ident udid name model transport; do
    [[ -z "$ident" ]] && continue
    echo ""
    echo "==> Installing Dan's TV Remote onto $name ($model) via $transport..."
    if xcrun devicectl device install app --device "$ident" "$APP_PATH"; then
        DEPLOYED=$((DEPLOYED + 1))
        if [[ "$LAUNCH" == "1" ]]; then
            echo "==> Launching on $name..."
            if ! xcrun devicectl device process launch --terminate-existing --device "$ident" "$BUNDLE_ID" 2>/dev/null; then
                echo "    (Installed on $name — unlock the device to launch it automatically next time.)"
            fi
        fi
    else
        echo "Warning: Failed to install onto $name ($udid)" >&2
        FAILED=$((FAILED + 1))
    fi
done <<< "$TARGETS"

echo ""
if [[ "$FAILED" -gt 0 ]]; then
    echo "Done: deployed to $DEPLOYED device(s), $FAILED failed."
else
    echo "Done: deployed to $DEPLOYED device(s)."
fi
if [[ "$DEPLOYED" -eq 0 ]]; then
    exit 1
fi
