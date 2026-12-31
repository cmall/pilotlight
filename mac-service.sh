#!/bin/bash
# Keeps Pilotlight running on a Mac whether or not anyone is logged in.
#   curl -fsSL https://github.com/cmall/pilotlight/raw/main/mac-service.sh | sudo bash
# To remove it, use: sudo bash -s -- --uninstall
#
# Installs a separate copy that only root can change, run by launchd as the
# account you use sudo from, and a job that updates it every four hours.
# launchd runs that job (--update) from inside the installed, signed copy.
set -euo pipefail

from=https://raw.githubusercontent.com/cmall/pilotlight
folder="/Library/Application Support/Pilotlight"
app="$folder/Pilotlight.app"
config="$folder/service.json"
data="$folder/Data"
daemons=/Library/LaunchDaemons
service=com.rosserlabs.pilotlight.service
updater=com.rosserlabs.pilotlight.updater

build_of() { plutil -extract CFBundleVersion raw "$1/Contents/Info.plist" 2>/dev/null || echo 0; }

download() { # Leaves a checked copy at $work/Pilotlight.app
  curl -fsSL "$from/releases/Pilotlight.zip" -o "$work/Pilotlight.zip"
  ditto -x -k "$work/Pilotlight.zip" "$work"
  # Only a copy signed by its makers and checked by Apple is ever installed.
  codesign --verify --deep --strict -R '=anchor apple generic and identifier "com.rosserlabs.pilotlight" and certificate leaf[subject.OU] = "KNMRPVJV99"' "$work/Pilotlight.app"
  spctl --assess --type execute "$work/Pilotlight.app"
  [ -f "$work/Pilotlight.app/Contents/Resources/mac-service.sh" ] || { echo "The published version can't run as a service yet."; exit 1; }
}

put_in_place() {
  chown -R root:wheel "$work/Pilotlight.app"
  chmod -R go-w "$work/Pilotlight.app"
  rm -rf "${folder:?}/new.app"
  ditto "$work/Pilotlight.app" "$folder/new.app"
  [ ! -e "$app" ] || mv "$app" "$work/old.app"
  mv "$folder/new.app" "$app"
}

update() {
  local published
  published=$(curl -fsSL "$from/main/appcast.xml" | sed -n 's/.*<sparkle:version>\([0-9]*\)<.*/\1/p' | head -1)
  [ "${published:-0}" -gt "$(build_of "$app")" ] || exit 0
  download
  [ "$(build_of "$work/Pilotlight.app")" -gt "$(build_of "$app")" ] || exit 0
  put_in_place
  launchctl kickstart -k "system/$service"
  echo "Updated to build $(build_of "$app")."
}

uninstall() {
  launchctl bootout "system/$updater" 2>/dev/null || true
  launchctl bootout "system/$service" 2>/dev/null || true
  rm -f "${daemons:?}/${service:?}.plist" "${daemons:?}/${updater:?}.plist"
  rm -rf "/Library/Application Support/Pilotlight"
  echo "Removed. The Pilotlight app, if it's in Applications, is still there."
}

quoted() { # A JSON string
  local s=${1//\\/\\\\}
  s=${s//\"/\\\"}
  printf '"%s"' "$s"
}

setting() { # setting <user> <home> <key>. Read as the owner, never as root.
  sudo -u "$1" plutil -extract "$3" raw "$2/Library/Preferences/com.rosserlabs.pilotlight.plist" 2>/dev/null </dev/null || true
}

# The settings of whoever used Pilotlight here last, so this Mac stays the same
# machine to the others.
find_settings() {
  local home user file newest=0 time
  settings_user="" settings_home=""
  for home in /Users/*; do
    file="$home/Library/Preferences/com.rosserlabs.pilotlight.plist"
    [ -f "$file" ] || continue
    user=$(stat -f %Su "$file")
    [ -n "$(setting "$user" "$home" networkKey)" ] || continue
    time=$(stat -f %m "$file")
    if [ "$time" -gt "$newest" ]; then newest=$time settings_user=$user settings_home=$home; fi
  done
}

write_config() {
  local key="" id="" name="" item value file
  find_settings
  if [ -n "$settings_user" ]; then
    echo "Using the Pilotlight settings of $settings_user."
    key=$(setting "$settings_user" "$settings_home" networkKey)
    id=$(setting "$settings_user" "$settings_home" agentID)
    name=$(setting "$settings_user" "$settings_home" displayName)
  else
    read -rsp "Network key (Pilotlight > Settings > General on your main Mac): " key </dev/tty; echo
  fi
  [ "${#key}" -ge 8 ] || { echo "That's not a network key."; exit 1; }
  {
    printf '{\n  "networkKey": %s,\n  "agentID": %s' "$(quoted "$key")" "$(quoted "${id:-$(uuidgen)}")"
    [ -z "$name" ] || printf ',\n  "name": %s' "$(quoted "$name")"
    if [ -n "$settings_user" ]; then
      for item in port keepTailscaleRunning watchMedia speedTestsEnabled speedTestHours; do
        value=$(setting "$settings_user" "$settings_home" "$item")
        [[ ! "$value" =~ ^(true|false|[0-9]+)$ ]] || printf ',\n  "%s": %s' "$item" "$value"
      done
    fi
    printf ',\n  "data": %s\n}\n' "$(quoted "$data")"
  } >"$work/service.json"
  plutil -convert json -o /dev/null "$work/service.json"

  # Restarts and outages so far.
  if [ -n "$settings_user" ]; then
    for file in agent-state.json restart-events.json internet.json; do
      if sudo -u "$settings_user" cat "$settings_home/Library/Application Support/Pilotlight/$file" >"$work/$file" 2>/dev/null </dev/null; then
        install -m 600 -o "$runner" "$work/$file" "$data/$file"
      fi
    done
  fi
  install -m 600 -o "$runner" "$work/service.json" "$config"
}

launchd_job() { # launchd_job <label>, with the rest of the job on stdin
  {
    cat <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$1</string>
P
    cat -
    echo "</dict></plist>"
  } >"$work/$1.plist"
  plutil -lint -s "$work/$1.plist"
  install -m 644 -o root -g wheel "$work/$1.plist" "$daemons/$1.plist"
}

install_service() {
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "Pilotlight needs macOS 14 or later."; exit 1; }
  runner=${SUDO_USER:-root}
  [ "$runner" != root ] || { echo "Log in as an administrator and use sudo, so it can run as that account instead of root."; exit 1; }
  echo "Downloading..."
  download

  launchctl bootout "system/$updater" 2>/dev/null || true
  launchctl bootout "system/$service" 2>/dev/null || true
  pkill -x Pilotlight 2>/dev/null || true # In anyone's session
  sleep 2

  install -d -m 755 -o root -g wheel "$folder"
  install -d -m 700 -o "$runner" "$data"
  if [ -f "$config" ]; then chown "$runner" "$config"; chown -R "$runner" "$data"; else write_config; fi

  # The app has to know about the service too, or both would share this Mac.
  local main=/Applications/Pilotlight.app owner
  if [ -d "$main" ] && [ "$(build_of "$main")" -lt "$(build_of "$work/Pilotlight.app")" ]; then
    owner=$(stat -f %u:%g "$main")
    mv "$main" "$work/main.app"
    ditto "$work/Pilotlight.app" "$main"
    chown -R "$owner" "$main"
  fi
  put_in_place

  launchd_job "$service" <<P
<key>ProgramArguments</key><array>
<string>$app/Contents/MacOS/Pilotlight</string><string>-service</string><string>$config</string>
</array>
<key>UserName</key><string>$runner</string>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
P
  launchd_job "$updater" <<P
<key>ProgramArguments</key><array>
<string>/bin/bash</string><string>$app/Contents/Resources/mac-service.sh</string><string>--update</string>
</array>
<key>StartInterval</key><integer>14400</integer>
P
  /usr/libexec/ApplicationFirewall/socketfilterfw --add "$app/Contents/MacOS/Pilotlight" >/dev/null 2>&1 || true
  launchctl bootstrap system "$daemons/$service.plist"
  launchctl bootstrap system "$daemons/$updater.plist"

  local port
  port=$(plutil -extract port raw "$config" 2>/dev/null) || port=52741
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if nc -z 127.0.0.1 "$port" 2>/dev/null; then
      echo "Running as $runner, with or without anyone logged in. It updates itself."
      return
    fi
    sleep 2
  done
  echo "Installed, but it isn't answering yet. See: sudo launchctl print system/$service"
  exit 1
}

main() {
  [ "$(uname -s)" = Darwin ] || { echo "This is for Macs."; exit 1; }
  [ "$(id -u)" = 0 ] || { echo "Run it with sudo."; exit 1; }
  work=$(mktemp -d)
  trap 'rm -rf "${work:?}"' EXIT
  case "${1:-}" in
    "") install_service ;;
    --update) update ;;
    --uninstall) uninstall ;;
    *) echo "Unknown option $1"; exit 1 ;;
  esac
}

# On one line, so an update replacing this file can't confuse the shell reading it.
main "$@"; exit
