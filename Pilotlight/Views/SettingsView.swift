import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            ServersSettings()
                .tabItem { Label("Servers", systemImage: "server.rack") }
            AlertSettings()
                .tabItem { Label("Alerts", systemImage: "bell") }
            #if !APPSTORE
            MediaSettings()
                .tabItem { Label("Media", systemImage: "play.tv") }
            #endif
        }
        .frame(width: 560)
        .frame(minHeight: 420)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var showKey = false
    @State private var launchAtLogin = false
    @State private var pairing = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                if BackgroundService.isInstalled {
                    LabeledContent("Sharing", value: "By the background service")
                } else {
                    Toggle("Share this Mac's stats", isOn: $settings.shareThisMac)
                    TextField("Name", text: $settings.displayName, prompt: Text(AppSettings.computerName))
                        .disabled(!settings.shareThisMac)
                    TextField("Port", value: $settings.port, format: .number.grouping(.never))
                        .disabled(!settings.shareThisMac)
                    LabeledContent("Status") {
                        Text(sharingStatus).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("This Mac")
            } footer: {
                Text(BackgroundService.isInstalled
                     ? "It runs whether or not anyone is logged in, and updates itself."
                     : "Turn this on for each Mac mini you want to watch.")
            }

            Section {
                Toggle("Monitor other Macs", isOn: $settings.monitorOthers)
                Toggle("Find Macs automatically (Bonjour)", isOn: $settings.useBonjour)
                    .disabled(!settings.monitorOthers)
            } header: {
                Text("Monitoring")
            } footer: {
                Text("Turn monitoring on for this Mac too if you want your Mac minis to alert you when one of the others goes down.")
            }

            Section {
                HStack {
                    Group {
                        if showKey {
                            TextField("Network key", text: $settings.networkKey)
                        } else {
                            SecureField("Network key", text: $settings.networkKey)
                        }
                    }
                    .font(.body.monospaced())
                    Button(showKey ? "Hide" : "Show") { showKey.toggle() }
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(settings.networkKey, forType: .string)
                    }
                }
            } header: {
                Text("Network Key")
            } footer: {
                Text("Every Mac must use the same key. It encrypts the connection and keeps other people's Macs out.")
            }

            Section {
                HStack {
                    Text("Pilotlight for iPhone and iPad")
                    Spacer()
                    Button("Show Pairing Code…") { pairing = true }
                        .disabled(settings.networkKey.isEmpty)
                }
            } header: {
                Text("iPhone")
            }

            Section("App") {
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, value in
                        model.launchAtLogin = value
                        launchAtLogin = model.launchAtLogin
                    }
                Toggle("Show in Dock", isOn: $settings.showInDock)
            }

            #if !APPSTORE
            if let tailscale = model.agent.tailscale, tailscale.state != .notInstalled {
                Section {
                    Toggle("Keep Tailscale running", isOn: $settings.keepTailscaleRunning)
                    LabeledContent("Status") {
                        Text([tailscale.label, tailscale.version.map { "version \($0)" }, tailscale.update.map { "\($0) available" }]
                            .compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Tailscale on This Mac")
                } footer: {
                    Text("If Tailscale quits or is turned off, Pilotlight turns it back on within a few minutes. Leave this off if you sometimes disconnect on purpose. It can't sign in for you.")
                }
            }
            #endif

            if model.updater.isAvailable {
                @Bindable var updater = model.updater
                Section {
                    Toggle("Install updates automatically", isOn: $updater.installAutomatically)
                    LabeledContent("Version \(SystemInfo.appVersion())") {
                        Button("Check Now") { model.updater.checkForUpdates() }
                    }
                } header: {
                    Text("Updates")
                } footer: {
                    Text("Recommended for unattended servers: Pilotlight restarts itself in a few seconds after updating.")
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $pairing) { PairPhoneView(link: model.pairingLink) }
        .onAppear { launchAtLogin = model.launchAtLogin }
    }

    private var sharingStatus: String {
        switch model.agent.serverState {
        case .stopped: "Off"
        case .starting: "Starting…"
        case .ready(let port): "Sharing on port \(port) · \(model.agent.monitorCount) connected"
        case .failed(let error): error
        }
    }
}

private struct ServersSettings: View {
    @Environment(AppModel.self) private var model
    @State private var newHost = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                ForEach(model.settings.manualHosts, id: \.self) { host in
                    HStack {
                        Text(host)
                        Spacer()
                        Text(linkStatus(host)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Button(role: .destructive) {
                            model.monitor.removeManualHost(host)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove")
                    }
                }
                HStack {
                    TextField("Add address", text: $newHost, prompt: Text("mini-2.local or 10.0.0.12"))
                        .onSubmit(add)
                    Button("Add", action: add).disabled(newHost.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("Manual Addresses")
            } footer: {
                Text("Use these for Macs that Bonjour can't find, such as ones on another subnet or a VPN. Default port: \(String(Transport.defaultPort)).")
            }

            Section("Known Servers") {
                if model.monitor.servers.isEmpty {
                    Text("None yet").foregroundStyle(.secondary)
                }
                ForEach(model.monitor.sortedServers) { server in
                    HStack {
                        StatusDot(status: server.status)
                        Text(server.name)
                        Spacer()
                        Toggle("When unreachable", isOn: Binding(
                            get: { server.watchesOffline },
                            set: { model.monitor.setAlertsWhenOffline(server, $0) }))
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .disabled(server.muted)
                            .help("Laptops start with this off, because they sleep and leave the network")
                        Toggle("Alerts", isOn: Binding(
                            get: { !server.muted },
                            set: { model.monitor.setMuted(server, !$0) }))
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                        Button("Remove") { model.monitor.forget(server) }
                            .disabled(server.isOnline)
                            .help(server.isOnline ? "Only offline servers can be removed" : "Forget this server")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func add() {
        error = model.monitor.addManualHost(newHost)
        if error == nil { newHost = "" }
    }

    private func linkStatus(_ host: String) -> String {
        guard let key = EndpointKey.parse(host), let link = model.monitor.links[key] else { return "" }
        if let id = link.agentID, let server = model.monitor.servers[id] {
            return server.isOnline ? "Connected: \(server.name)" : "Offline"
        }
        switch link.state {
        case .idle: return ""
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .failed(let reason): return reason
        }
    }
}

private struct AlertSettings: View {
    @Environment(AppModel.self) private var model
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Picker("Alert when a server is unreachable for", selection: $settings.alertDelay) {
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("2 minutes").tag(120)
                    Text("5 minutes").tag(300)
                    Text("15 minutes").tag(900)
                }
                Toggle("Alert when a server comes back online", isOn: $settings.alertOnRecovery)
                Toggle("Alert when a server restarts", isOn: $settings.alertOnRestart)
                Toggle("Alert when a Docker container stops", isOn: $settings.alertOnContainers)
                Toggle("Alert when the internet goes down", isOn: $settings.alertOnInternet)
            } header: {
                Text("When to Alert")
            } footer: {
                Text("Alerts come from every Mac that has monitoring turned on, so a Mac mini can tell you when another one goes down.")
            }

            Section("macOS Notifications") {
                Toggle("Show notifications", isOn: $settings.notificationsEnabled)
                    .onChange(of: settings.notificationsEnabled) { _, on in
                        if on { model.alerter.requestNotificationPermission() }
                    }
            }

            if CloudAlerts.isSupported {
                Section {
                    Toggle("Send alerts through iCloud", isOn: $settings.cloudAlertsEnabled)
                    LabeledContent("Status") { Text(cloudStatus).foregroundStyle(.secondary) }
                } header: {
                    Text("iPhone and iPad")
                } footer: {
                    Text("Alerts reach Pilotlight on every iPhone and iPad signed in to the same iCloud account as this Mac.")
                }
                .task { await model.alerter.cloud.checkAccount() }
            }

            Section {
                TextField("URL", text: $settings.webhookURL, prompt: Text("https://ntfy.sh/your-private-topic"))
                Picker("Format", selection: $settings.webhookFormat) {
                    ForEach(WebhookFormat.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Webhook")
            } footer: {
                Text("Free option: install the ntfy app on your phone, subscribe to a hard-to-guess topic, and paste its URL here. Slack and Discord incoming webhooks also work.")
            }

            Section {
                HStack {
                    Button(testing ? "Sending…" : "Send Test Alert") {
                        testing = true
                        Task {
                            let error = await model.sendTestAlert()
                            testResult = error ?? "Sent."
                            testing = false
                        }
                    }
                    .disabled(testing)
                    if let testResult {
                        Text(testResult).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var cloudStatus: String {
        switch model.alerter.cloud.status {
        case .unsupported: "Not available in this build"
        case .unknown: "Checking…"
        case .ready: "Ready"
        case .problem(let message): message
        }
    }
}

/// Media apps and speed tests on *this* Mac. Each Mac reads its own apps, so
/// credentials never leave the Mac they belong to.
private struct MediaSettings: View {
    @Environment(AppModel.self) private var model
    @State private var editing: ServiceKind?

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Toggle("Watch media apps on this Mac", isOn: $settings.watchMedia)
                if settings.watchMedia {
                    ForEach(ServiceKind.allCases) { kind in
                        serviceRow(kind)
                    }
                    HStack {
                        Spacer()
                        if model.agent.media.isDiscovering { ProgressView().controlSize(.small) }
                        Button("Look Again") { model.agent.media.refreshNow() }
                    }
                }
            } header: {
                Text("Media Apps on This Mac")
            } footer: {
                Text("Pilotlight finds Plex, Sonarr, Radarr, Transmission and NZBGet on this Mac, including in Docker, and reads their API keys from their config files where it can. Set things up on the Mac that runs each app.")
            }

            Section {
                Toggle("Run internet speed tests from this Mac", isOn: $settings.speedTestsEnabled)
                Picker("Every", selection: $settings.speedTestHours) {
                    ForEach([1, 3, 6, 12, 24], id: \.self) { Text("\($0) \($0 == 1 ? "hour" : "hours")").tag($0) }
                }
                .disabled(!settings.speedTestsEnabled)
            } header: {
                Text("Internet")
            } footer: {
                Text("Each Mac tests its own connection. A test uses the whole connection for about 30 seconds, so they take turns. Scheduled tests are skipped on a phone's hotspot. Every Mac checks that the internet is reachable every 30 seconds.")
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { kind in
            ServiceEditor(kind: kind)
        }
    }

    private func serviceRow(_ kind: ServiceKind) -> some View {
        let endpoint = model.agent.media.endpoints.first { $0.kind == kind }
        let status = model.agent.media.snapshot?.services.first { $0.kind == kind }
        let disabled = model.settings.serviceOverrides[kind]?.disabled == true
        return HStack {
            Circle().fill(color(status: status, found: endpoint != nil, disabled: disabled)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(kind.displayName)
                Text(detail(endpoint: endpoint, status: status, disabled: disabled))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button("Edit…") { editing = kind }
        }
    }

    private func detail(endpoint: ServiceEndpoint?, status: ServiceStatus?, disabled: Bool) -> String {
        if disabled { return "Ignored" }
        guard let endpoint else { return "Not found on this Mac" }
        var parts = [endpoint.url.absoluteString]
        if let status {
            parts.append(status.state == .ok ? "Connected" + (status.version.map { " · \($0)" } ?? "") : status.message ?? "Problem")
        }
        if status?.state == .ok { parts.append("credentials from \(endpoint.source)") }
        return parts.joined(separator: " · ")
    }

    private func color(status: ServiceStatus?, found: Bool, disabled: Bool) -> Color {
        if disabled || !found { return .gray.opacity(0.5) }
        switch status?.state {
        case .ok?: return .green
        case .needsCredentials?: return .orange
        case .unreachable?, .error?: return .red
        case nil: return .gray
        }
    }
}

extension ServiceKind {
    var credentialLabel: String {
        switch credential {
        case .token: "Plex token"
        case .apiKey: "API key"
        case .password: "Password"
        }
    }

    var credentialHelp: String {
        switch self {
        case .plex: "Usually found automatically. Otherwise see Plex's support article “Finding an authentication token”."
        case .sonarr, .radarr: "In \(displayName): Settings › General › Security › API Key."
        case .transmission: "The username and password set for Transmission's remote access (web interface)."
        case .nzbget: "NZBGet: Settings › Security › ControlUsername and ControlPassword."
        }
    }
}

private struct ServiceEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let kind: ServiceKind
    @State private var url = ""
    @State private var username = ""
    @State private var secret = ""
    @State private var ignore = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kind.displayName).font(.title3.weight(.semibold))
            Form {
                TextField("Address", text: $url, prompt: Text("http://127.0.0.1:\(kind.defaultPort)"))
                if kind.credential == .password {
                    TextField("Username", text: $username)
                }
                SecureField(kind.credentialLabel, text: $secret, prompt: Text("Leave empty to find it automatically"))
                Toggle("Ignore this app", isOn: $ignore)
            }
            .formStyle(.grouped)
            Text(kind.credentialHelp).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            let o = model.settings.serviceOverrides[kind] ?? ServiceOverride()
            url = o.url
            username = o.username
            ignore = o.disabled
            secret = model.settings.secret(for: kind)
        }
    }

    private func save() {
        var overrides = model.settings.serviceOverrides
        overrides[kind] = ServiceOverride(url: url.trimmingCharacters(in: .whitespaces),
                                          username: username.trimmingCharacters(in: .whitespaces), disabled: ignore)
        model.settings.setSecret(secret.trimmingCharacters(in: .whitespacesAndNewlines), for: kind)
        model.settings.serviceOverrides = overrides
    }
}
