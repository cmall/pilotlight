# Pilotlight

Watches the Macs, Windows PCs and Linux machines on your network: CPU, memory, network, containers, media apps and internet speed, with an alert when one goes down. There's a Mac app, an iPhone and iPad app with widgets, and small agents for Windows and Linux.

## Install

**Mac** (macOS 14 or later). Download [Pilotlight.zip](https://github.com/cmall/pilotlight/raw/releases/Pilotlight.zip), unzip it and move Pilotlight to Applications. Or in Terminal, which also replaces an older copy:

```sh
curl -fL https://github.com/cmall/pilotlight/raw/releases/Pilotlight.zip -o /tmp/Pilotlight.zip && { pkill -x Pilotlight; sleep 2; rm -rf /Applications/Pilotlight.app; ditto -x -k /tmp/Pilotlight.zip /Applications; open /Applications/Pilotlight.app; }
```

From 1.5 on, Macs update themselves. To update an older Mac, or a Linux machine, run this on it:

```sh
curl -fsSL https://github.com/cmall/pilotlight/raw/main/update.sh | bash
```

**Windows** (10 or later, 64-bit). Installs the agent, or updates it. Open Terminal or PowerShell as administrator (right-click Start) and paste:

```powershell
$p="$env:TEMP\pilotlight"; iwr https://github.com/cmall/pilotlight/raw/releases/pilotlight-windows.zip -OutFile "$p.zip" -UseBasicParsing; Expand-Archive "$p.zip" $p -Force; powershell -ExecutionPolicy Bypass -File "$p\install.ps1"
```

To remove it, run the last part again with `-Uninstall` at the end.

**Linux** (systemd, Python 3.8 or later). Installs the agent, or updates it:

```sh
mkdir -p pilotlight && curl -fL https://github.com/cmall/pilotlight/raw/releases/pilotlight-linux.tgz | tar -xz -C pilotlight && sudo pilotlight/install.sh
```

Use the same network key on every machine.

## How it works

The Mac app takes either role or both:

- **Share this Mac**: samples CPU, memory, network, load, disk and thermal state every 2 s and keeps 1 h of full-resolution history plus 24 h of 1-minute averages. It advertises itself over Bonjour and serves the data to monitors.
- **Monitor other machines**: finds shared Macs automatically, or by address for other subnets and VPNs. It shows live graphs and raises alerts.

If monitoring is on for your servers too, they watch each other. When one crashes, the others alert you.

## Features
- **Sort, group and rename machines.** Drag cards or groups into any order, and collapse a group into a one-line summary.
- Dashboard with an overview grid, a per-server view with CPU, memory and network charts (15m/1h/6h/24h), and stat tiles.
- Menu bar item with an at-a-glance status for every server. It can run without a Dock icon.
- **Restart detection.** Each Mac records whether it saw an orderly shutdown (NSWorkspace's will-power-off notification). When it comes back under a new boot time, it classifies the restart as *normal*, *unexpected* (panic, power loss or watchdog reset) or *unknown*, and attaches the hardware shutdown cause that Apple silicon reports (`kern.shutdownreason`).
- **Alerts** for down (after a configurable delay), back online, and restarted. Alerts go to macOS notifications and optionally a webhook: ntfy (push to your phone for free), Slack, Discord or generic JSON. Alerts are paused while the monitoring Mac itself sleeps.
- **Security.** Connections use TLS with a pre-shared key derived from a shared network key (PBKDF2-SHA256, 200k rounds). A Mac with the wrong key can't connect or read anything.

## Build
Requires Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open Pilotlight.xcodeproj        # set your Team, then Run
# or from the command line (ad-hoc signed):
xcodebuild -scheme Pilotlight -derivedDataPath .build/dd CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual build
xcodebuild -scheme Pilotlight -derivedDataPath .build/dd CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual test
```

`project.yml` is the source of truth. Edit it rather than the generated `.xcodeproj`.

## Setting up your servers
1. Install on each Mac mini. On first launch, keep the generated network key on one Mac and paste it into the others.
2. Leave **Share this Mac** on. Turn on **Monitor other Macs** if that Mini should also alert you about the others.
3. Settings › General: turn on **Open at login**, and optionally turn off **Show in Dock**.
4. Allow **Local Network** access when macOS asks (System Settings › Privacy & Security › Local Network).
5. For alerts on your phone, use Pilotlight for iPhone (below), or install ntfy, subscribe to a hard-to-guess topic, and paste `https://ntfy.sh/<topic>` into Settings › Alerts.

### Without anyone logged in
The app runs only while the account that opened it is logged in. For a server, install the background service instead, from an administrator account on it:
```
curl -fsSL https://github.com/cmall/pilotlight/raw/main/mac-service.sh | sudo bash
```
It starts with the Mac, takes over the settings and history of the Pilotlight that was there (or asks for the network key), and updates itself. It runs as the administrator, not as root, so it sees every process but only that account's Docker and media app settings. It shares the Mac; it doesn't monitor others or send alerts. To remove it, use `sudo bash -s -- --uninstall`.

With FileVault on, nothing runs after a restart until someone unlocks the disk. The App Store edition can't install a service.

## Layout
```
Pilotlight/
  App/        App entry, AppModel (wires everything), AppSettings
  Shared/     Wire models, framing, TLS-PSK transport, history buffer, formatting
  Agent/      SystemSampler (mach/sysctl), RestartTracker, AgentServer (NWListener+Bonjour), AgentService
  Monitor/    PeerLink (NWConnection), MonitorService (discovery, reconnects, alert logic), Alerter, Server
  Views/      SwiftUI: dashboard, charts (Canvas), settings, menu bar, onboarding
update.sh     Updates a Mac or Linux machine, whatever version it has
mac-service.sh  Runs Pilotlight on a Mac with nobody logged in
linux/        Linux agent and installer
windows/      Windows agent and installer
PilotlightMobile/
  App/      iPhone/iPad app: tabs, pairing, settings, iCloud alert subscription
  Core/     Shared with the widgets: one-shot fetcher, stored snapshot, alert inbox, widget views
  Widgets/  WidgetKit extension
PilotlightMobileUITests/  Tour of the app and widgets against real Macs (PilotlightTour scheme)
PilotlightTests/  Unit tests + a real loopback TLS handshake test (right and wrong key)
scripts/make-icon.swift  Renders the app icon
```

## Editions

| | Direct download (`Pilotlight` target) | Mac App Store (`PilotlightAppStore` target) |
|---|---|---|
| Sandbox | No | Yes |
| Top processes by CPU/memory | Yes | No (sandbox hides other processes) |
| Docker containers + alerts | Yes | No (sandbox blocks the Docker socket) |
| Updates | Sparkle, can install unattended | App Store |
| Signing | Developer ID, notarized | App Store distribution |

The direct edition imports settings and this Mac's identity from the old sandbox container on first launch (`LegacyMigration.swift`).

### Releases

`main` holds the source and `appcast.xml`, the feed installed Macs check every 4 hours. The `releases` branch holds only the latest builds and is replaced each time, so they don't pile up in the history.

To release, raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`, then:

```sh
scripts/release-mac.sh "What changed, one line each"   # builds and notarizes
scripts/publish.sh                                     # signs and pushes the builds, then the source and feed
```

Updates are signed with an EdDSA key in the login keychain (Sparkle account `pilotlight`). Back it up with `generate_keys --account pilotlight -x <file>`. The Windows and Linux agents and the iPhone app don't update themselves.

## Media & internet (direct edition)

Each Mac reads the media apps running on it and sends the results to monitors over the encrypted link, so API keys never leave that Mac.

| App | Found at | Credentials found automatically from |
|---|---|---|
| Plex | :32400 | `~/Library/Preferences/com.plexapp.plexmediaserver.plist` (PlexOnlineToken) |
| Sonarr / Radarr | :8989 / :7878, or the Docker-published port | `config.xml` in `~/.config/<App>` or the container's `/config` bind mount |
| Transmission | :9091 | none needed by default; Docker `USER`/`PASS` env |
| NZBGet | :6789 | Docker `NZBGET_USER`/`NZBGET_PASS`, `nzbget.conf`, then NZBGet's default login |

Anything else: Settings › Media on that Mac (secrets go in the keychain).

Internet: every Mac checks reachability and latency every 30 s (TCP connect to 1.1.1.1, 8.8.8.8, 9.9.9.9) and logs outages. Speed tests use `/usr/bin/networkQuality -c -s`; every Mac runs its own.

Pilotlight was called Pulsewatch; the wire protocol keeps the `_pulsewatch._tcp` Bonjour type and key-derivation salt so old and new versions interoperate. On first launch it imports the old settings (`LegacyMigration.swift`).

## Design notes

- **Laptops don't raise "down" alerts.** A machine says when it's going to sleep (`.asleep`), and anything with a battery is *Away* rather than *Down*. Per server: Settings › Servers › When unreachable, on each Mac that alerts. Versions before 1.3 still alert, so update every Mac.
- **Machine types** (`MachineKind`): Raspberry Pi models, other boards, mini PCs, NASes, servers, laptops and virtual machines, from the model name and the firmware's case type. Their pictures are drawn in code (`MachineDrawing`).
- **Mac pictures** come from macOS itself (`MacPictures.swift`, looked up by model) and are sent to phones over the encrypted link. None of Apple's artwork is in the app.
- **Tailscale** state, version, updates and sign-in expiry per machine (`tailscale status --json`, every minute). Optional on each Mac: Keep Tailscale running (reopens it and runs `tailscale up` after two "stopped" checks; at most every 5 minutes).
- **Connection:** Wi-Fi or Ethernet, link speed, local and Tailscale IPs.
- **Speed tests** run on every machine, not one per network. They postpone themselves while another known machine is testing, and are skipped on hotspots.
- **Names, groups and order** (`Arrangement`) travel between Macs and on to phones; the latest edit wins.
- **Posters:** `ArtworkCollector` on each Mac fetches them from its own Plex, Sonarr and Radarr, and sends small JPEGs, so tokens and API keys stay on that Mac.
- **Look:** flat, native surfaces; no gradients or glows. See `Views/Theme.swift`.
- **CPU:** charts are drawn in a `Canvas` on a 5–60 s clock that stops when the window is covered (`LiveView`).

## Linux (`linux/`)

`pilotlight-agent.py` is one file with no dependencies beyond Python 3.8+ and OpenSSL 1.1.1+ (called through `ctypes` for TLS-PSK). `sudo ./install.sh` creates a `pilotlight` system user, a hardened systemd service and, if Avahi is there, a Bonjour advert. `--uninstall` removes it all. It shares; it doesn't monitor or alert, and doesn't read media apps. Speed tests use Cloudflare (`speed.cloudflare.com`); set `"speedTestHours": 0` in `/etc/pilotlight/config.json` to turn them off.

Test against a running agent with key `test-key`: `TEST_RUNNER_PL_LINUX=host:port xcodebuild test -scheme Pilotlight …`

## iPhone and iPad (`PilotlightMobile`, iOS 18+)

A viewer for what the Macs report. It connects straight to them with the same encrypted protocol, so there's no server in between. Install on a paired device with `scripts/install-iphone.sh <device>`.

- **Pairing:** Settings › General › Show Pairing Code on a Mac (1.2+) shows a QR code with the network key and addresses. Typing the key works too.
- **Away from home:** Bonjour covers the local network; everywhere else it uses the addresses from pairing plus each Mac's Tailscale address, so the phone needs Tailscale on.
- **Widgets:** All Servers, One Server, Media and Internet, for the Home and Lock Screens. They fetch directly from the Macs about every 15 minutes, as iOS allows. If *no* Mac answers, they say so instead of calling every Mac down.
- **Storage:** app and widgets share a keychain access group (not an app group), which works with a wildcard provisioning profile.

### How notifications reach the phone
1. **iCloud (instant):** Macs save alerts to the user's private CloudKit database; the phone's `CKQuerySubscription` makes Apple push them. Macs noticing the same incident derive the same record name, so there's one push. Needs the setup below.
2. **Background checks (always on):** background refresh and widget refreshes read the Macs' alert logs and post local notifications. iOS picks the timing, so these can be an hour or more late.

### iCloud alerts: one-time setup
1. Sign in to Xcode (Settings › Accounts) and set your team in `project.yml`.
2. Build with `PL_CLOUD=-Cloud PL_CLOUD_CONTAINER=iCloud.com.rosserlabs.pilotlight -allowProvisioningUpdates` (Mac: also `CODE_SIGN_STYLE=Automatic "CODE_SIGN_IDENTITY=Apple Development"`). Xcode registers the capabilities and the container.
3. Run the Debug Mac app with `-cloud-self-test`. It creates the `Alert` record type and indexes in Development. "Bad Container" means the container is still being created; retry in a few minutes.
4. In the CloudKit Console, choose Deploy Schema Changes. For release, archive the Mac app and export it with method `developer-id` and `iCloudContainerEnvironment` Production, and build the phone app with `PL_CLOUD_ENV=Production`. Both must use the same environment.
5. Every Mac that should send alerts must be signed in to the same iCloud account as the phone.

## Windows (`windows/`)
`pilotlight-windows.py` loads the Linux agent for the protocol, history and internet checks, and replaces what reads the machine with Windows calls. `install.ps1` downloads Python's embeddable package from python.org (pinned by checksum), sets up a scheduled task that runs at startup as LOCAL SERVICE, and opens port 52741 to private networks and Tailscale only. Restarts are explained from Windows's own event log.

Every push that touches it is installed and tested on real Windows machines (`.github/workflows/windows.yml`).

## License

[MIT](LICENSE). See [CONTRIBUTING.md](CONTRIBUTING.md) to help out and [SECURITY.md](SECURITY.md) to report a security problem.

The Mac app includes [Sparkle](https://github.com/sparkle-project/Sparkle) for updates, under [its own license](https://github.com/sparkle-project/Sparkle/blob/2.x/LICENSE). The Windows installer downloads [Python](https://www.python.org) from python.org. Product names belong to their owners, and Pilotlight isn't connected to them.
