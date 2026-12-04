#!/bin/bash
# Builds build/Slotbar.app. Optional: SIGN_ID="Your Certificate Name" ./build.sh
# (a stable signing identity keeps the Accessibility permission across rebuilds).
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Slotbar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"

swiftc -O -swift-version 5 \
    -target "$(uname -m)-apple-macos14.0" \
    -module-name Slotbar \
    Sources/*.swift \
    -o "$APP/Contents/MacOS/Slotbar"

codesign --force --sign "${SIGN_ID:--}" "$APP"
echo "Built $APP"
