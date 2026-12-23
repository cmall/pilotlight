#!/bin/bash
# Updates Pilotlight on this Mac or Linux machine, whatever version it has:
#   curl -fsSL https://github.com/cmall/pilotlight/raw/main/update.sh | bash
set -euo pipefail
from=https://github.com/cmall/pilotlight/raw/releases
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

update_mac() {
  local app=/Applications/Pilotlight.app new="$work/Pilotlight.app"
  installed() { defaults read "$app/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo none; }
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "Pilotlight needs macOS 14 or later."; exit 1; }
  echo "Installed: $(installed). Downloading..."
  curl -fsSL "$from/Pilotlight.zip" -o "$work/Pilotlight.zip"
  ditto -x -k "$work/Pilotlight.zip" "$work"
  # Only a copy signed by its makers and checked by Apple replaces the old one.
  codesign --verify --deep --strict -R '=anchor apple generic and certificate leaf[subject.OU] = "KNMRPVJV99"' "$new"
  spctl --assess --type execute "$new"
  osascript -e 'quit app id "com.rosserlabs.pilotlight"' >/dev/null 2>&1 || true
  pkill -x Pilotlight 2>/dev/null || true
  pkill -x Pulsewatch 2>/dev/null || true # Its first name
  sleep 2
  [ ! -e "$app" ] || mv "$app" "$work/old.app"
  if ! ditto "$new" "$app"; then
    rm -rf "$app"
    [ ! -e "$work/old.app" ] || mv "$work/old.app" "$app"
    echo "Couldn't replace it. The old version is still there."; exit 1
  fi
  open "$app" || echo "Installed, but it can only open while someone's logged in to this Mac."
  echo "Now: $(installed). From here on it updates itself."
}

update_linux() {
  echo "Downloading..."
  curl -fsSL "$from/pilotlight-linux.tgz" | tar -xz -C "$work"
  sudo bash "$work/install.sh"
  echo "Now: $(sed -n 's/^VERSION = "\(.*\)"/\1/p' /opt/pilotlight/pilotlight-agent.py)."
}

case "$(uname -s)" in
  Darwin) update_mac ;;
  Linux) update_linux ;;
  *) echo "This is for Macs and Linux. For Windows, see the README."; exit 1 ;;
esac
