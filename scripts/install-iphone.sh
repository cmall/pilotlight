#!/bin/bash
# Builds the iPhone app and installs it on a paired device.
# Usage: scripts/install-iphone.sh <device name or UDID>
# Signs with the team's wildcard development profile: no iCloud push.
set -euo pipefail
cd "$(dirname "$0")/.."
device="${1:?device name or UDID}"
xcodegen generate --quiet
xcodebuild -project Pilotlight.xcodeproj -scheme PilotlightMobile -configuration Release \
  -destination generic/platform=iOS -derivedDataPath .build/dd-device \
  -quiet build
app=.build/dd-device/Build/Products/Release-iphoneos/Pilotlight.app
codesign --verify --deep --strict "$app"
xcrun devicectl device install app --device "$device" "$app"
