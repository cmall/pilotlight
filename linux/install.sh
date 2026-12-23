#!/bin/bash
# Installs, updates or removes the Pilotlight agent on a Linux machine with systemd.
#   sudo ./install.sh              install or update (asks for the network key the first time)
#   sudo ./install.sh --uninstall
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" = 0 ] || { echo "Run it with sudo."; exit 1; }
command -v systemctl >/dev/null || { echo "This needs systemd."; exit 1; }

avahi=/etc/avahi/services/pilotlight.service
if [ "${1:-}" = --uninstall ]; then
  systemctl disable --now pilotlight 2>/dev/null || true
  rm -rf /etc/systemd/system/pilotlight.service /opt/pilotlight /etc/pilotlight /var/lib/pilotlight "$avahi"
  systemctl daemon-reload
  userdel pilotlight 2>/dev/null || true
  echo "Removed."
  exit
fi

python=/usr/bin/python3
"$python" -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null || { echo "This needs Python 3.8 or later at $python."; exit 1; }

id pilotlight >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin pilotlight
# Lets it list containers. (Docker's group is powerful; the agent only ever sends GET requests.)
if getent group docker >/dev/null; then usermod -aG docker pilotlight; fi

install -d -m 755 /opt/pilotlight
install -m 755 pilotlight-agent.py /opt/pilotlight/
install -d -m 750 -o root -g pilotlight /etc/pilotlight

if [ ! -f /etc/pilotlight/config.json ]; then
  read -rsp "Network key (Pilotlight › Settings › General on your Mac): " key </dev/tty; echo
  [ -n "$key" ] || { echo "No key given."; exit 1; }
  umask 077
  # Through the environment, so the key never shows up in the process list.
  PL_KEY="$key" "$python" - <<'PY' >/etc/pilotlight/config.json
import json, os, socket, uuid
print(json.dumps({"networkKey": os.environ["PL_KEY"].strip(), "name": socket.gethostname().split(".")[0],
                  "port": 52741, "agentID": str(uuid.uuid4()).upper()}, indent=2))
PY
  chown root:pilotlight /etc/pilotlight/config.json
  chmod 640 /etc/pilotlight/config.json
fi

cat >/etc/systemd/system/pilotlight.service <<UNIT
[Unit]
Description=Pilotlight agent
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=$python -I /opt/pilotlight/pilotlight-agent.py
User=pilotlight
StateDirectory=pilotlight
Restart=always
RestartSec=5
Nice=5
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK
CapabilityBoundingSet=

[Install]
WantedBy=multi-user.target
UNIT

# Lets Macs on the same network find it by themselves.
if [ -d /etc/avahi/services ]; then
  "$python" - <<'PY' >"$avahi"
import json
from xml.sax.saxutils import escape
c = json.load(open("/etc/pilotlight/config.json"))
print('<?xml version="1.0"?><!DOCTYPE service-group SYSTEM "avahi-service.dtd">\n<service-group><name>%s</name>'
      '<service><type>_pulsewatch._tcp</type><port>%d</port><txt-record>id=%s</txt-record></service></service-group>'
      % (escape(c["name"]), c["port"], escape(c["agentID"])))
PY
  chmod 644 "$avahi"
fi

systemctl daemon-reload
systemctl enable --quiet pilotlight
systemctl restart pilotlight
sleep 2
if ! systemctl is-active --quiet pilotlight; then
  journalctl -u pilotlight -n 20 --no-pager
  exit 1
fi
echo "Running. In Pilotlight on your Mac, click + and enter: $(hostname)"
if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  echo "The firewall (ufw) is on. If it can't connect: sudo ufw allow 52741/tcp"
fi
