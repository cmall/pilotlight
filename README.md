# Pilotlight

Watches the CPU, memory, network, containers and media apps on your Macs and Linux machines, and tells you when one goes down.

This repository holds the releases. Installed Macs update themselves from here.

## Mac (macOS 14 or later)

Download [Pilotlight.zip](https://github.com/cmall/pilotlight/raw/main/Pilotlight.zip), unzip it and move Pilotlight to Applications. Or in Terminal:

```sh
curl -fL https://github.com/cmall/pilotlight/raw/main/Pilotlight.zip -o /tmp/Pilotlight.zip && ditto -x -k /tmp/Pilotlight.zip /Applications && open /Applications/Pilotlight.app
```

Use the same network key on every machine.

## Linux (systemd, Python 3.8 or later)

Installs the agent, or updates it:

```sh
mkdir -p pilotlight && curl -fL https://github.com/cmall/pilotlight/raw/main/pilotlight-linux.tgz | tar -xz -C pilotlight && sudo pilotlight/install.sh
```

`sudo pilotlight/install.sh --uninstall` removes it.
