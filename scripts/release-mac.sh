#!/bin/bash
# Builds, notarizes and packages a release into dist/releases. Try it, then run
# scripts/publish.sh.
# Usage: scripts/release-mac.sh "What's new, one line per change"
set -euo pipefail
cd "$(dirname "$0")/.."
team=KNMRPVJV99
repo=dist/releases
notes="${1:?release notes}"
version=$(sed -n 's/.*MARKETING_VERSION: "\(.*\)"/\1/p' project.yml)
build=$(sed -n 's/.*CURRENT_PROJECT_VERSION: "\(.*\)"/\1/p' project.yml)
mkdir -p "$repo"
out=.build/release-$version-$build
[ ! -e "$out" ] || { echo "$out exists. Raise CURRENT_PROJECT_VERSION in project.yml."; exit 1; }
mkdir -p "$out"

plist() { # plist <file> <destination>
  cat >"$1" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>destination</key><string>$2</string>
<key>teamID</key><string>$team</string>
<key>signingStyle</key><string>automatic</string>
<key>iCloudContainerEnvironment</key><string>Production</string>
</dict></plist>
P
}

echo "Building $version ($build)…"
xcodegen generate --quiet
xcodebuild -project Pilotlight.xcodeproj -scheme Pilotlight -destination 'generic/platform=macOS' \
  -derivedDataPath .build/dd-cloud -allowProvisioningUpdates -quiet -archivePath "$out/Pilotlight.xcarchive" \
  PL_CLOUD=-Cloud PL_CLOUD_CONTAINER=iCloud.com.rosserlabs.pilotlight PL_CLOUD_ENV=Production \
  DEVELOPMENT_TEAM=$team CODE_SIGN_STYLE=Automatic "CODE_SIGN_IDENTITY=Apple Development" archive

echo "Notarizing with Apple…"
plist "$out/upload.plist" upload
xcodebuild -exportArchive -archivePath "$out/Pilotlight.xcarchive" -exportOptionsPlist "$out/upload.plist" \
  -exportPath "$out/upload" -allowProvisioningUpdates >"$out/upload.log" 2>&1 || { tail -20 "$out/upload.log"; exit 1; }
for _ in $(seq 40); do
  xcodebuild -exportNotarizedApp -archivePath "$out/Pilotlight.xcarchive" -exportPath "$out/app" >"$out/notarize.log" 2>&1 && break
  sleep 15
done
app="$out/app/Pilotlight.app"
[ -d "$app" ] || { tail -20 "$out/notarize.log"; exit 1; }

codesign --verify --deep --strict "$app"
signed=$(codesign -dvv "$app" 2>&1)
[[ "$signed" == *"TeamIdentifier=$team"* ]] || { echo "Signed by the wrong team."; exit 1; }
xcrun stapler validate "$app"
spctl -a -vv "$app"

zip="Pilotlight-$version.zip"
ditto -c -k --keepParent "$app" "$repo/$zip"
cp "$repo/$zip" "$repo/Pilotlight.zip" # A fixed name for first installs.
COPYFILE_DISABLE=1 tar -czf "$repo/pilotlight-linux.tgz" -C linux install.sh pilotlight-agent.py
rm -f "$repo/pilotlight-windows.zip"
zip -qjX "$repo/pilotlight-windows.zip" windows/install.ps1 windows/pilotlight-windows.py linux/pilotlight-agent.py
printf "%s\n" "$version" >"$repo/version"
printf "%s\n" "$build" >"$repo/build"
printf "%s\n" "$notes" >"$repo/notes"
echo "Ready: $version ($build). Publish it with scripts/publish.sh"
